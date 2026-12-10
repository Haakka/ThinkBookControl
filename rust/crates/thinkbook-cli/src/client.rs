use std::fs::{File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

use tb_protocol::{
    DaemonConfig, FrameReader, IPCMethod, IpcAcknowledgement, IpcError, IpcId, IpcParameters,
    IpcRequest, IpcResponse, MAX_FRAME_BYTES, SOCKET_PATH, WireError, encode_frame,
};

#[derive(Debug)]
pub(crate) enum Error {
    Socket(io::Error),
    Rpc(IpcError),
    Json(serde_json::Error),
    Legacy(String),
}

impl From<IpcError> for Error {
    fn from(error: IpcError) -> Self {
        Self::Rpc(error)
    }
}

impl From<serde_json::Error> for Error {
    fn from(error: serde_json::Error) -> Self {
        Self::Json(error)
    }
}

impl Error {
    pub(crate) fn message(&self) -> String {
        match self {
            Self::Socket(error) => posix_message(error),
            Self::Rpc(error) => error.message.clone(),
            Self::Json(error)
                if error.is_data() && error.to_string().starts_with("missing field") =>
            {
                "The data couldn’t be read because it is missing.".into()
            }
            Self::Json(_) => {
                "The data couldn’t be read because it isn’t in the correct format.".into()
            }
            Self::Legacy(message) => message.clone(),
        }
    }

    pub(crate) fn exit_code(&self) -> i32 {
        match self {
            Self::Rpc(error) if error.code == IpcError::INVALID_PARAMETERS => 2,
            _ => 1,
        }
    }
}

fn posix_message(error: &io::Error) -> String {
    if error.raw_os_error().is_some() {
        let text = error.to_string();
        let description = text.split(" (os error ").next().unwrap_or(&text);
        format!("The operation couldn’t be completed. {description}")
    } else {
        error.to_string()
    }
}

pub struct Client {
    socket_path: PathBuf,
    legacy_path: PathBuf,
    peer_uid: fn(&UnixStream) -> io::Result<u32>,
    legacy_owner: u32,
}

impl Default for Client {
    fn default() -> Self {
        Self {
            socket_path: SOCKET_PATH.into(),
            legacy_path: DaemonConfig::LEGACY_STATUS_PATH.into(),
            peer_uid: socket_peer_uid,
            legacy_owner: 0,
        }
    }
}

impl Client {
    /// Inject an isolated endpoint and trust policy for embedders and mock servers.
    /// The executable always constructs the default root-only client.
    pub fn with_endpoints(
        socket_path: impl Into<PathBuf>,
        legacy_path: impl Into<PathBuf>,
        peer_uid: fn(&UnixStream) -> io::Result<u32>,
        legacy_owner: u32,
    ) -> Self {
        Self {
            socket_path: socket_path.into(),
            legacy_path: legacy_path.into(),
            peer_uid,
            legacy_owner,
        }
    }

    pub(crate) fn call(
        &self,
        method: IPCMethod,
        params: Option<IpcParameters>,
    ) -> Result<IpcAcknowledgement, Error> {
        let mut stream = UnixStream::connect(&self.socket_path).map_err(Error::Socket)?;
        let timeout = Some(Duration::from_secs(10));
        stream.set_read_timeout(timeout).map_err(Error::Socket)?;
        stream.set_write_timeout(timeout).map_err(Error::Socket)?;
        if (self.peer_uid)(&stream).map_err(Error::Socket)? != 0 {
            return Err(IpcError::unavailable("The control socket peer is not root").into());
        }

        let id = IpcId::Number(1);
        let request = encode_frame(&IpcRequest::new(id.clone(), method, params)).map_err(
            |error| match error {
                WireError::FrameTooLarge => IpcError::invalid_parameters(error.to_string()).into(),
                other => map_frame_error(other),
            },
        )?;
        stream.write_all(&request).map_err(Error::Socket)?;
        let payload = FrameReader::new(stream)
            .read_frame()
            .map_err(map_frame_error)?
            .ok_or_else(connection_reset)?;
        let response: IpcResponse = serde_json::from_slice(&payload)?;
        if response.jsonrpc != "2.0"
            || response
                .id
                .as_ref()
                .is_some_and(|response_id| *response_id != id)
            || response.result.is_some() == response.error.is_some()
        {
            return Err(IpcError::unavailable("Invalid response from thinkbook-controld").into());
        }
        if let Some(error) = response.error {
            return Err(error.into());
        }
        response
            .result
            .filter(|_| response.id == Some(id))
            .ok_or_else(|| IpcError::unavailable("Missing result from thinkbook-controld").into())
    }

    pub(crate) fn read_legacy(&self) -> Result<serde_json::Value, Error> {
        let file = open_legacy(&self.legacy_path, self.legacy_owner)?;
        let mut data = Vec::new();
        file.take(MAX_FRAME_BYTES as u64 + 1)
            .read_to_end(&mut data)
            .map_err(|error| Error::Legacy(posix_message(&error)))?;
        if data.len() > MAX_FRAME_BYTES {
            return Err(legacy_size_error(&self.legacy_path));
        }
        Ok(serde_json::from_slice(&data)?)
    }
}

fn map_frame_error(error: WireError) -> Error {
    match error {
        WireError::FrameTooLarge => {
            IpcError::unavailable("Response exceeded the IPC frame limit").into()
        }
        WireError::IncompleteFrame => connection_reset(),
        WireError::Io(error) => Error::Socket(error),
        WireError::Json(error) => Error::Json(error),
    }
}

fn connection_reset() -> Error {
    Error::Socket(io::Error::from_raw_os_error(libc::ECONNRESET))
}

fn socket_peer_uid(stream: &UnixStream) -> io::Result<u32> {
    let mut uid = 0;
    let mut gid = 0;
    // Both pointers are valid writable uid_t/gid_t values and the socket remains open.
    if unsafe { libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(uid)
}

fn open_legacy(path: &Path, owner: u32) -> Result<File, Error> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)
        .map_err(|error| {
            Error::Legacy(if error.kind() == io::ErrorKind::NotFound {
                "The file couldn’t be opened because it doesn’t exist.".into()
            } else {
                posix_message(&error)
            })
        })?;
    // File::metadata uses fstat on the already-open descriptor.
    let trusted = file
        .metadata()
        .ok()
        .filter(|info| info.is_file() && info.uid() == owner && info.mode() & 0o022 == 0);
    let Some(info) = trusted else {
        return Err(Error::Legacy(format!(
            "Expected a root-owned state file writable only by root at {}",
            path.display()
        )));
    };
    if info.len() > MAX_FRAME_BYTES as u64 {
        return Err(legacy_size_error(path));
    }
    Ok(file)
}

fn legacy_size_error(path: &Path) -> Error {
    Error::Legacy(format!(
        "State file exceeds the size limit at {}",
        path.display()
    ))
}
