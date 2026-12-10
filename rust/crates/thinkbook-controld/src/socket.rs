use crate::persistence::{suffixed, validate_directory};
use std::{
    collections::BTreeMap,
    fs::{self, File, Metadata, OpenOptions},
    io::{self, Read, Write},
    os::unix::{
        fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt},
        net::{UnixListener, UnixStream},
    },
    path::{Path, PathBuf},
    sync::{
        Arc,
        mpsc::{self, Receiver, SyncSender},
    },
    thread,
    time::{Duration, Instant},
};
use tb_protocol::{
    IpcError, IpcEvent, IpcId, IpcRequest, IpcResponse, MAX_FRAME_BYTES, TelemetrySnapshot,
    encode_frame,
};
use tb_sys::{PollEvent, PollSet};

const MAX_PEERS: usize = 32;
const MAX_PENDING_AUTH: usize = 8;
const IO_BUDGET: usize = 64 * 1024;
const IDLE_TIMEOUT: Duration = Duration::from_secs(30);
const WRITE_STALL: Duration = Duration::from_secs(10);
type PeerId = u64;
pub type PeerVerifier = fn(&UnixStream) -> bool;

pub struct ClientRequest {
    pub peer: PeerId,
    pub request: IpcRequest,
}

struct UnixPath {
    path: PathBuf,
    identity: (u64, u64),
}

impl UnixPath {
    fn identity(info: &Metadata) -> (u64, u64) {
        (info.dev(), info.ino())
    }

    fn unlink(&self) -> io::Result<()> {
        let info = fs::symlink_metadata(&self.path)?;
        if !info.file_type().is_socket() || Self::identity(&info) != self.identity {
            return Err(io::Error::other("Control socket identity changed"));
        }
        fs::remove_file(&self.path)
    }
}

struct Outgoing {
    data: Arc<[u8]>,
    offset: usize,
    telemetry: bool,
}

struct Peer {
    stream: UnixStream,
    input: Vec<u8>,
    scanned: usize,
    output: Option<Outgoing>,
    reply: Option<Arc<[u8]>>,
    telemetry: Option<Arc<[u8]>>,
    subscribed: bool,
    in_flight: bool,
    eof: bool,
    last_activity: Instant,
    last_write: Instant,
}

impl Peer {
    fn new(stream: UnixStream) -> Self {
        Self {
            stream,
            input: Vec::new(),
            scanned: 0,
            output: None,
            reply: None,
            telemetry: None,
            subscribed: false,
            in_flight: false,
            eof: false,
            last_activity: Instant::now(),
            last_write: Instant::now(),
        }
    }

    fn has_output(&self) -> bool {
        self.output.is_some() || self.reply.is_some() || self.telemetry.is_some()
    }

    fn can_read(&self) -> bool {
        !self.in_flight
            && self.reply.is_none()
            && self.output.as_ref().is_none_or(|frame| frame.telemetry)
    }

    fn drop_unsent_telemetry(&mut self) {
        self.telemetry = None;
        if self
            .output
            .as_ref()
            .is_some_and(|frame| frame.telemetry && frame.offset == 0)
        {
            self.output = None;
        }
    }

    fn queue_telemetry(&mut self, data: Arc<[u8]>) {
        let empty = !self.has_output();
        self.drop_unsent_telemetry();
        self.telemetry = Some(data);
        if empty {
            self.last_write = Instant::now();
        }
    }

    fn queue_reply(&mut self, data: Arc<[u8]>) {
        if !self.has_output() {
            self.last_write = Instant::now();
        }
        self.drop_unsent_telemetry();
        self.reply = Some(data);
    }

    fn write(&mut self) -> io::Result<()> {
        let mut remaining = IO_BUDGET;
        while remaining > 0 {
            if self.output.is_none() {
                let next = self
                    .reply
                    .take()
                    .map(|data| (data, false))
                    .or_else(|| self.telemetry.take().map(|data| (data, true)));
                self.output = next.map(|(data, telemetry)| Outgoing {
                    data,
                    offset: 0,
                    telemetry,
                });
            }
            let Some(frame) = &mut self.output else {
                break;
            };
            let end = (frame.offset + remaining).min(frame.data.len());
            match self.stream.write(&frame.data[frame.offset..end]) {
                Ok(0) => return Err(io::ErrorKind::WriteZero.into()),
                Ok(count) => {
                    frame.offset += count;
                    remaining -= count;
                    self.last_write = Instant::now();
                    self.last_activity = self.last_write;
                    if frame.offset == frame.data.len() {
                        self.output = None;
                    }
                }
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
                Err(error) if error.kind() == io::ErrorKind::Interrupted => break,
                Err(error) => return Err(error),
            }
        }
        Ok(())
    }

    fn receive(&mut self, readable: bool) -> io::Result<Option<Vec<u8>>> {
        if !self.can_read() {
            return Ok(None);
        }
        let mut buffer = [0_u8; 8192];
        for step in 0..=IO_BUDGET / buffer.len() {
            if let Some(index) = self.input[self.scanned..]
                .iter()
                .position(|&byte| byte == b'\n')
            {
                let end = self.scanned + index;
                let frame: Vec<_> = self.input.drain(..=end).collect();
                self.scanned = 0;
                return Ok(Some(frame));
            }
            self.scanned = self.input.len();
            if self.input.len() == MAX_FRAME_BYTES {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "IPC frame too large",
                ));
            }
            if !readable || self.eof || step == IO_BUDGET / buffer.len() {
                break;
            }
            let cap = buffer.len().min(MAX_FRAME_BYTES - self.input.len());
            match self.stream.read(&mut buffer[..cap]) {
                Ok(0) => self.eof = true,
                Ok(count) => {
                    self.input.extend_from_slice(&buffer[..count]);
                    self.last_activity = Instant::now();
                }
                Err(error)
                    if matches!(
                        error.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                    ) =>
                {
                    break;
                }
                Err(error) => return Err(error),
            }
        }
        Ok(None)
    }
}

struct AuthResult(PeerId, UnixStream, bool);

pub struct SocketServer {
    listener: UnixListener,
    socket: UnixPath,
    _lock: File,
    peers: BTreeMap<PeerId, Peer>,
    auth: SyncSender<(PeerId, UnixStream)>,
    authorized: Receiver<AuthResult>,
    pending: usize,
    next_peer: PeerId,
    dropped_telemetry: u64,
}

impl SocketServer {
    pub fn bind(path: impl AsRef<Path>, verifier: PeerVerifier) -> io::Result<Self> {
        let path = path.as_ref();
        let owner = tb_sys::effective_uid();
        let parent = path
            .parent()
            .ok_or(io::ErrorKind::InvalidInput)?
            .canonicalize()?;
        let parent_owner = fs::symlink_metadata(&parent)?.uid();
        if parent_owner != owner && parent_owner != 0 {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        // Darwin owns /var/run through root:daemon and grants the system daemon
        // group write access. All custom endpoints use ordinary directory validation.
        if parent == Path::new("/private/var/run") && owner == 0 {
            let info = fs::symlink_metadata(&parent)?;
            if info.uid() != 0 || info.gid() != 1 || info.mode() & 0o002 != 0 {
                return Err(io::ErrorKind::PermissionDenied.into());
            }
            validate_directory(parent.parent().expect("system runtime parent"), 0, false)?;
        } else {
            validate_directory(&parent, parent_owner, true)?;
        }
        let path = parent.join(path.file_name().ok_or(io::ErrorKind::InvalidInput)?);
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(suffixed(&path, ".lock"))?;
        let meta = lock.metadata()?;
        if !meta.is_file() || meta.uid() != owner || meta.mode() & 0o077 != 0 || meta.nlink() != 1 {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "Invalid control socket lock file",
            ));
        }
        tb_sys::lock_exclusive(&lock)?;
        let listener = match UnixListener::bind(&path) {
            Ok(listener) => listener,
            Err(error) if error.kind() == io::ErrorKind::AddrInUse => {
                Self::clear_stale(&path, owner)?;
                UnixListener::bind(&path)?
            }
            Err(error) => return Err(error),
        };
        let socket = UnixPath {
            identity: UnixPath::identity(&fs::symlink_metadata(&path)?),
            path,
        };
        let result = (|| -> io::Result<_> {
            listener.set_nonblocking(true)?;
            fs::set_permissions(&socket.path, fs::Permissions::from_mode(0o666))?;
            let (auth, requests) = mpsc::sync_channel::<(PeerId, UnixStream)>(MAX_PENDING_AUTH);
            let (results, authorized) = mpsc::sync_channel(MAX_PENDING_AUTH);
            // Directory Service can block. A fixed queue bounds the streams it can hold.
            thread::Builder::new()
                .name("socket-peer-auth".into())
                .spawn(move || {
                    while let Ok((id, stream)) = requests.recv() {
                        let allowed = verifier(&stream);
                        if results.send(AuthResult(id, stream, allowed)).is_err() {
                            break;
                        }
                    }
                })?;
            Ok((auth, authorized))
        })();
        match result {
            Ok((auth, authorized)) => Ok(Self {
                listener,
                socket,
                _lock: lock,
                peers: BTreeMap::new(),
                auth,
                authorized,
                pending: 0,
                next_peer: 0,
                dropped_telemetry: 0,
            }),
            Err(error) => {
                let _ = socket.unlink();
                Err(error)
            }
        }
    }

    fn clear_stale(path: &Path, owner: u32) -> io::Result<()> {
        let meta = fs::symlink_metadata(path)?;
        if !meta.file_type().is_socket()
            || meta.uid() != owner
            || !matches!(tb_sys::probe_unix_socket(path), Err(error) if error.kind() == io::ErrorKind::ConnectionRefused)
        {
            return Err(io::Error::new(
                io::ErrorKind::AddrInUse,
                "Control socket path is in use",
            ));
        }
        UnixPath {
            path: path.into(),
            identity: UnixPath::identity(&meta),
        }
        .unlink()
    }

    fn accept(&mut self) {
        for _ in 0..MAX_PEERS {
            let Ok((stream, _)) = self.listener.accept() else {
                break;
            };
            if self.pending >= MAX_PENDING_AUTH
                || self.pending + self.peers.len() >= MAX_PEERS
                || stream.set_nonblocking(true).is_err()
                || tb_sys::suppress_sigpipe(&stream).is_err()
            {
                continue;
            }
            self.next_peer = self.next_peer.wrapping_add(1);
            if self.auth.try_send((self.next_peer, stream)).is_ok() {
                self.pending += 1;
            }
        }
    }

    pub fn poll(&mut self, timeout: Duration) -> io::Result<Vec<ClientRequest>> {
        while let Ok(AuthResult(id, stream, allowed)) = self.authorized.try_recv() {
            self.pending -= 1;
            if allowed {
                self.peers.insert(id, Peer::new(stream));
            }
        }
        let mut poll = PollSet::new();
        poll.add(&self.listener, true, false);
        for peer in self.peers.values() {
            poll.add(
                &peer.stream,
                peer.can_read() && !peer.eof,
                peer.has_output(),
            );
        }
        let mut ready = poll.wait(timeout)?.into_iter();
        let accept = ready.next().is_some_and(|event| event.read);
        let mut requests = Vec::new();
        self.peers.retain(|&id, peer| {
            let event = ready.next().unwrap_or_default();
            match Self::service(peer, event) {
                Ok(Some(request)) => {
                    requests.push(ClientRequest { peer: id, request });
                    true
                }
                Ok(None) => {
                    !(peer.eof && !peer.in_flight && !peer.has_output() && !peer.subscribed
                        || (!peer.subscribed && peer.last_activity.elapsed() >= IDLE_TIMEOUT)
                        || (peer.has_output() && peer.last_write.elapsed() >= WRITE_STALL))
                }
                Err(_) => false,
            }
        });
        if accept {
            self.accept();
        }
        Ok(requests)
    }

    fn service(peer: &mut Peer, event: PollEvent) -> io::Result<Option<IpcRequest>> {
        if event.error {
            return Err(io::ErrorKind::ConnectionReset.into());
        }
        if event.write {
            peer.write()?;
        }
        let Some(frame) = peer.receive(event.read)? else {
            return Ok(None);
        };
        match decode_request(&frame) {
            Ok(request) => {
                peer.in_flight = true;
                peer.drop_unsent_telemetry();
                Ok(Some(request))
            }
            Err(response) => {
                if let Ok(frame) = encode_frame(&response) {
                    peer.queue_reply(frame.into());
                }
                Ok(None)
            }
        }
    }

    pub fn reply(&mut self, id: PeerId, response: IpcResponse) {
        let Some(peer) = self.peers.get_mut(&id).filter(|peer| peer.in_flight) else {
            return;
        };
        peer.in_flight = false;
        match encode_frame(&response) {
            Ok(frame) => {
                if response.result.as_ref().and_then(|ack| ack.subscribed) == Some(true) {
                    peer.subscribed = true;
                }
                peer.queue_reply(frame.into());
            }
            Err(_) => {
                let fallback =
                    error_response(response.id, -32603, "IPC response exceeds the frame limit");
                if let Ok(frame) = encode_frame(&fallback) {
                    peer.queue_reply(frame.into());
                } else {
                    self.peers.remove(&id);
                }
            }
        }
    }

    pub fn publish(&mut self, status: &TelemetrySnapshot) {
        let Ok(frame) = encode_frame(&IpcEvent::new(status.clone())) else {
            return;
        };
        let frame = Arc::<[u8]>::from(frame);
        for peer in self.peers.values_mut().filter(|peer| peer.subscribed) {
            if peer.in_flight
                || peer.telemetry.is_some()
                || peer
                    .output
                    .as_ref()
                    .is_some_and(|output| output.telemetry && output.offset == 0)
            {
                self.dropped_telemetry += 1;
            }
            if !peer.in_flight {
                peer.queue_telemetry(frame.clone());
            }
        }
    }

    pub(crate) fn close_endpoint(&mut self) {
        let _ = self.socket.unlink();
        self.peers.clear();
    }

    pub fn dropped_telemetry(&self) -> u64 {
        self.dropped_telemetry
    }
}

impl Drop for SocketServer {
    fn drop(&mut self) {
        let _ = self.socket.unlink();
    }
}

pub(crate) fn error_response(
    id: Option<IpcId>,
    code: i64,
    message: impl Into<String>,
) -> IpcResponse {
    IpcResponse {
        jsonrpc: "2.0".into(),
        id,
        result: None,
        error: Some(IpcError {
            code,
            message: message.into(),
            data: None,
        }),
    }
}

fn decode_request(frame: &[u8]) -> Result<IpcRequest, Box<IpcResponse>> {
    let value: serde_json::Value = serde_json::from_slice(frame)
        .map_err(|_| Box::new(error_response(None, -32700, "Parse error")))?;
    let id = value
        .get("id")
        .and_then(|id| serde_json::from_value::<IpcId>(id.clone()).ok());
    if value.get("jsonrpc").and_then(|v| v.as_str()) != Some("2.0")
        || value.get("method").and_then(|v| v.as_str()).is_none()
        || id.is_none()
    {
        return Err(Box::new(error_response(id, -32600, "Invalid Request")));
    }
    serde_json::from_value(value)
        .map_err(|_| Box::new(error_response(id, -32602, "Invalid params")))
}
