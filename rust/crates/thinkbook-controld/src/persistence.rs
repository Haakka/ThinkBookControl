use serde::{Serialize, de::DeserializeOwned};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
    time::{SystemTime, UNIX_EPOCH},
};
use tb_protocol::{MAX_FRAME_BYTES, pretty_json};

static SEQUENCE: AtomicU64 = AtomicU64::new(0);

fn denied(message: impl Into<String>) -> io::Error {
    io::Error::new(io::ErrorKind::PermissionDenied, message.into())
}

pub(crate) fn suffixed(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    name.into()
}

/// Directories with a privileged writer must be protected against ancestor replacement.
pub(crate) fn validate_directory(path: &Path, owner: u32, sticky: bool) -> io::Result<()> {
    if !path.is_absolute()
        || path
            .components()
            .any(|part| part == std::path::Component::ParentDir)
    {
        return Err(denied("Expected an absolute trusted directory"));
    }
    for ancestor in path.ancestors() {
        let info = fs::symlink_metadata(ancestor)?;
        let shared = info.mode() & 0o022 != 0;
        let protected = info.uid() == 0 && info.mode() & 0o1000 != 0;
        if !info.is_dir()
            || (info.uid() != 0 && info.uid() != owner)
            || (ancestor == path && info.uid() != owner)
            || (shared && !(protected && (ancestor != path || sticky)))
        {
            return Err(denied(format!(
                "Untrusted directory {}",
                ancestor.display()
            )));
        }
    }
    Ok(())
}

pub(crate) fn prepare_directory(path: &Path, owner: u32) -> io::Result<()> {
    if let Some(parent) = path.parent() {
        validate_directory(parent, owner_for_parent(parent, owner)?, true)?;
    }
    match fs::DirBuilder::new().mode(0o700).create(path) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error),
    }
    validate_directory(path, owner, false)
}

fn owner_for_parent(path: &Path, owner: u32) -> io::Result<u32> {
    let actual = fs::symlink_metadata(path)?.uid();
    Ok(if actual == 0 { 0 } else { owner })
}

fn decode_document<T: DeserializeOwned>(bytes: &[u8]) -> io::Result<T> {
    let parse = || -> Result<T, serde_json::Error> {
        let value: serde_json::Value = serde_json::from_slice(bytes)?;
        if !value.is_object() && !value.is_null() {
            return Err(serde::de::Error::custom(
                "Expected a JSON object or an empty journal",
            ));
        }
        serde_json::from_value(value)
    };
    parse().map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))
}

#[derive(Clone)]
pub struct AtomicJSONFile {
    path: PathBuf,
    owner: u32,
    mode: u32,
    legacy: bool,
}

pub struct Recovered<T> {
    pub value: T,
    pub warning: Option<String>,
    pub used_default: bool,
}

impl AtomicJSONFile {
    pub fn private(path: impl Into<PathBuf>, owner: u32) -> Self {
        Self {
            path: path.into(),
            owner,
            mode: 0o600,
            legacy: false,
        }
    }

    pub fn legacy(path: impl Into<PathBuf>, owner: u32) -> Self {
        Self {
            path: path.into(),
            owner,
            mode: 0o644,
            legacy: true,
        }
    }

    fn parent(&self) -> io::Result<&Path> {
        self.path
            .parent()
            .ok_or_else(|| denied("JSON file requires a parent directory"))
    }

    fn validate(&self) -> io::Result<()> {
        let parent = self.parent()?;
        if self.legacy {
            validate_directory(parent, owner_for_parent(parent, self.owner)?, true)
        } else {
            validate_directory(parent, self.owner, false)
        }
    }

    fn read_bytes(&self, path: &Path) -> io::Result<Option<Vec<u8>>> {
        let file = match OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(path)
        {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error),
        };
        let info = file.metadata()?;
        let forbidden = if self.legacy { 0o022 } else { 0o077 };
        if !info.is_file()
            || info.uid() != self.owner
            || info.nlink() != 1
            || info.mode() & forbidden != 0
        {
            return Err(denied(format!("Untrusted file {}", path.display())));
        }
        let mut data = Vec::new();
        file.take(MAX_FRAME_BYTES as u64 + 1)
            .read_to_end(&mut data)?;
        if data.len() > MAX_FRAME_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "JSON file exceeds size limit",
            ));
        }
        Ok(Some(data))
    }

    fn read<T: DeserializeOwned>(&self, path: &Path) -> io::Result<Option<T>> {
        self.read_bytes(path)?
            .map(|bytes| decode_document(&bytes))
            .transpose()
    }

    fn sync_directory(&self) -> io::Result<()> {
        File::open(self.parent()?)?.sync_all()
    }

    fn write_bytes(&self, path: &Path, bytes: &[u8]) -> io::Result<()> {
        let temp = suffixed(
            path,
            &format!(
                ".tmp.{}.{}",
                std::process::id(),
                SEQUENCE.fetch_add(1, Ordering::Relaxed)
            ),
        );
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(self.mode)
            .custom_flags(libc::O_NOFOLLOW)
            .open(&temp)?;
        let result = (|| {
            file.set_permissions(fs::Permissions::from_mode(self.mode))?;
            file.write_all(bytes)?;
            file.sync_all()?;
            fs::rename(&temp, path)?;
            self.sync_directory()
        })();
        if result.is_err() {
            let _ = fs::remove_file(temp);
        }
        result
    }

    pub fn save<T: Serialize + DeserializeOwned>(&self, value: &T) -> io::Result<()> {
        self.validate()?;
        let data = pretty_json(value)?;
        if data.len() > MAX_FRAME_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "JSON file exceeds size limit",
            ));
        }
        match self.read_bytes(&self.path) {
            Ok(Some(previous)) if decode_document::<T>(&previous).is_ok() => {
                self.write_bytes(&suffixed(&self.path, ".bak"), &previous)?;
            }
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::InvalidData => {}
            // A shared directory can contain an untrusted old status file. Atomic
            // replacement is safe, but do not follow its symlink or back it up.
            Err(error)
                if self.legacy
                    && (error.kind() == io::ErrorKind::PermissionDenied
                        || error.raw_os_error() == Some(libc::ELOOP)) => {}
            Err(error) => return Err(error),
        }
        self.write_bytes(&self.path, &data)
    }

    pub fn load_read_only<T: DeserializeOwned + Default>(&self) -> io::Result<Recovered<T>> {
        match self.validate() {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(Recovered {
                    value: T::default(),
                    warning: None,
                    used_default: true,
                });
            }
            Err(error) => return Err(error),
        }
        let mut warning = None;
        for path in [self.path.clone(), suffixed(&self.path, ".bak")] {
            match self.read::<T>(&path) {
                Ok(Some(value)) => {
                    return Ok(Recovered {
                        value,
                        warning,
                        used_default: false,
                    });
                }
                Ok(None) => {}
                Err(error) if error.kind() == io::ErrorKind::InvalidData => {
                    warning = Some(format!("Corrupt JSON in {}", path.display()));
                }
                Err(error) => return Err(error),
            }
        }
        Ok(Recovered {
            value: T::default(),
            warning,
            used_default: true,
        })
    }

    pub fn load_with_recovery<T: DeserializeOwned + Serialize + Default>(
        &self,
    ) -> io::Result<Recovered<T>> {
        self.validate()?;
        let primary = self.read::<T>(&self.path);
        if let Ok(Some(value)) = primary {
            return Ok(Recovered {
                value,
                warning: None,
                used_default: false,
            });
        }
        let backup_path = suffixed(&self.path, ".bak");
        let backup = self.read::<T>(&backup_path);
        for result in [&primary, &backup] {
            if let Err(error) = result
                && error.kind() != io::ErrorKind::InvalidData
            {
                return Err(io::Error::new(error.kind(), error.to_string()));
            }
        }
        if primary.is_err() {
            self.quarantine(&self.path)?;
        }
        if let Ok(Some(value)) = backup {
            self.write_bytes(&self.path, &pretty_json(&value)?)?;
            return Ok(Recovered {
                value,
                warning: Some(format!("Recovered {} from backup", self.path.display())),
                used_default: false,
            });
        }
        if backup.is_err() {
            self.quarantine(&backup_path)?;
        }
        let warning = (primary.is_err() || backup.is_err())
            .then(|| format!("Quarantined corrupt JSON for {}", self.path.display()));
        Ok(Recovered {
            value: T::default(),
            warning,
            used_default: true,
        })
    }

    fn quarantine(&self, path: &Path) -> io::Result<()> {
        let since_epoch = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        let name = suffixed(
            path,
            &format!(
                ".corrupt.{}.{}",
                since_epoch.as_nanos(),
                SEQUENCE.fetch_add(1, Ordering::Relaxed)
            ),
        );
        fs::rename(path, name)?;
        self.sync_directory()
    }
}
