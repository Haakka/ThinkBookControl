use crate::{
    backend::{CancelToken, HelperBackend, HelperOutput, InstalledHelper},
    persistence::validate_directory,
};
use std::{
    fs,
    io::{self, Read},
    os::unix::fs::MetadataExt,
    path::PathBuf,
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant},
};

pub struct TrustedHelpers {
    directory: PathBuf,
}

impl TrustedHelpers {
    pub fn new(directory: PathBuf) -> Self {
        Self { directory }
    }
}

impl HelperBackend for TrustedHelpers {
    fn run(
        &self,
        helper: InstalledHelper,
        args: &[String],
        timeout: Duration,
        cancel: &CancelToken,
    ) -> io::Result<HelperOutput> {
        let name = match helper {
            InstalledHelper::RyzenAdj => "ryzenadj",
            InstalledHelper::GpuReadonly => "gpu-readonly",
        };
        validate_directory(&self.directory, 0, false)?;
        let path = self.directory.join(name);
        let info = fs::symlink_metadata(&path)?;
        if !info.is_file()
            || info.uid() != 0
            || info.mode() & 0o022 != 0
            || info.mode() & 0o111 == 0
        {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                format!("Untrusted {name} helper"),
            ));
        }
        if cancel.cancelled() {
            return Err(io::Error::new(
                io::ErrorKind::Interrupted,
                format!("{name} cancelled"),
            ));
        }
        let (reader, writer) = std::io::pipe()?;
        tb_sys::set_nonblocking(&reader)?;
        let mut reader = reader;
        let mut child = Command::new(path)
            .args(args)
            .env_clear()
            .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
            .env("LC_ALL", "C")
            .stdin(Stdio::null())
            .stdout(Stdio::from(writer.try_clone()?))
            .stderr(Stdio::from(writer))
            .spawn()?;
        let deadline = Instant::now() + timeout;
        let mut output = Vec::new();
        let result = (|| {
            loop {
                drain_output(&mut reader, &mut output)?;
                if cancel.cancelled() {
                    return Err(io::Error::new(
                        io::ErrorKind::Interrupted,
                        format!("{name} cancelled"),
                    ));
                }
                if let Some(status) = child.try_wait()? {
                    drain_output(&mut reader, &mut output)?;
                    return Ok(HelperOutput {
                        status: status.code().unwrap_or(-1),
                        text: String::from_utf8_lossy(&output).into_owned(),
                    });
                }
                if Instant::now() >= deadline {
                    return Err(io::Error::new(
                        io::ErrorKind::TimedOut,
                        format!("{name} timed out"),
                    ));
                }
                thread::sleep(Duration::from_millis(10));
            }
        })();
        if result.is_err() {
            let _ = child.kill();
            let _ = child.wait();
        }
        result
    }
}

fn drain_output(reader: &mut impl Read, output: &mut Vec<u8>) -> io::Result<()> {
    const OUTPUT_LIMIT: usize = 65_536;
    let mut buffer = [0_u8; 4096];
    for _ in 0..=OUTPUT_LIMIT / buffer.len() {
        match reader.read(&mut buffer) {
            Ok(0) => break,
            Ok(count) => {
                if output.len() + count > OUTPUT_LIMIT {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "Helper output exceeds size limit",
                    ));
                }
                output.extend_from_slice(&buffer[..count]);
            }
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        }
    }
    Ok(())
}
