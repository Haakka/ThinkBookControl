use std::{
    fs::File,
    io,
    os::{
        fd::{AsFd, AsRawFd},
        unix::net::UnixStream,
    },
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};

unsafe extern "C" {
    fn clock_gettime_nsec_np(clock: libc::clockid_t) -> u64;
    fn mbr_uid_to_uuid(uid: libc::uid_t, uuid: *mut u8) -> libc::c_int;
    fn mbr_gid_to_uuid(gid: libc::gid_t, uuid: *mut u8) -> libc::c_int;
    fn mbr_check_membership(
        user: *const u8,
        group: *const u8,
        is_member: *mut libc::c_int,
    ) -> libc::c_int;
}

pub fn current_boot_session_id() -> Option<String> {
    let mut bytes = [0_u8; 128];
    let mut len = bytes.len();
    // sysctlbyname writes at most the supplied length into this local buffer.
    let result = unsafe {
        libc::sysctlbyname(
            c"kern.bootsessionuuid".as_ptr(),
            bytes.as_mut_ptr().cast(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if result != 0 {
        return None;
    }
    let text = std::ffi::CStr::from_bytes_with_nul(bytes.get(..len)?)
        .ok()?
        .to_str()
        .ok()?;
    (!text.is_empty()).then(|| text.to_owned())
}

pub fn monotonic_now_sec() -> f64 {
    unsafe { clock_gettime_nsec_np(libc::CLOCK_UPTIME_RAW) as f64 / 1e9 }
}

pub fn effective_uid() -> u32 {
    unsafe { libc::geteuid() }
}

pub fn verify_peer_is_root_or_admin(stream: &UnixStream) -> bool {
    const ADMIN_GROUP: u32 = 80;
    let fd = stream.as_raw_fd();
    let (mut uid, mut gid) = (0, 0);
    // Both credentials come from the connected socket, not from the RPC request.
    if unsafe { libc::getpeereid(fd, &mut uid, &mut gid) } != 0 {
        return false;
    }
    if uid == 0 || gid == ADMIN_GROUP {
        return true;
    }
    let mut credentials = std::mem::MaybeUninit::<libc::xucred>::zeroed();
    let mut size = std::mem::size_of::<libc::xucred>() as libc::socklen_t;
    unsafe {
        if libc::getsockopt(
            fd,
            libc::SOL_LOCAL,
            libc::LOCAL_PEERCRED,
            credentials.as_mut_ptr().cast(),
            &mut size,
        ) == 0
            && size as usize == std::mem::size_of::<libc::xucred>()
        {
            let peer = credentials.assume_init();
            if peer.cr_uid == uid
                && peer.cr_version == 0
                && peer
                    .cr_groups
                    .get(..peer.cr_ngroups as usize)
                    .is_some_and(|groups| groups.contains(&ADMIN_GROUP))
            {
                return true;
            }
        }
        let (mut user, mut group) = ([0_u8; 16], [0_u8; 16]);
        let mut member = 0;
        mbr_uid_to_uuid(uid, user.as_mut_ptr()) == 0
            && mbr_gid_to_uuid(ADMIN_GROUP, group.as_mut_ptr()) == 0
            && mbr_check_membership(user.as_ptr(), group.as_ptr(), &mut member) == 0
            && member == 1
    }
}

pub fn lock_exclusive(file: &File) -> io::Result<()> {
    check_os(unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) })
}

pub fn set_nonblocking(fd: &impl AsFd) -> io::Result<()> {
    let fd = fd.as_fd().as_raw_fd();
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    check_os(flags)?;
    check_os(unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) })
}

fn check_os(result: i32) -> io::Result<()> {
    if result == -1 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

pub struct PollSet<'a> {
    fds: Vec<libc::pollfd>,
    lifetime: std::marker::PhantomData<std::os::fd::BorrowedFd<'a>>,
}

impl<'a> PollSet<'a> {
    pub fn new() -> Self {
        Self {
            fds: Vec::new(),
            lifetime: std::marker::PhantomData,
        }
    }

    pub fn add(&mut self, fd: &'a impl AsFd, read: bool, write: bool) {
        self.fds.push(libc::pollfd {
            fd: fd.as_fd().as_raw_fd(),
            events: (if read { libc::POLLIN } else { 0 }) | (if write { libc::POLLOUT } else { 0 }),
            revents: 0,
        });
    }

    pub fn wait(mut self, timeout: Duration) -> io::Result<Vec<PollEvent>> {
        let timeout = timeout.as_millis().min(i32::MAX as u128) as i32;
        let result = unsafe {
            libc::poll(
                self.fds.as_mut_ptr(),
                self.fds.len() as libc::nfds_t,
                timeout,
            )
        };
        if result == -1 {
            let error = io::Error::last_os_error();
            if error.kind() == io::ErrorKind::Interrupted {
                return Ok(self.fds.iter().map(|_| PollEvent::default()).collect());
            }
            return Err(error);
        }
        Ok(self
            .fds
            .iter()
            .map(|fd| {
                let revents = fd.revents;
                PollEvent {
                    read: revents & (libc::POLLIN | libc::POLLHUP) != 0,
                    write: revents & libc::POLLOUT != 0,
                    error: revents & (libc::POLLERR | libc::POLLNVAL) != 0,
                }
            })
            .collect())
    }
}

impl Default for PollSet<'_> {
    fn default() -> Self {
        Self::new()
    }
}

#[derive(Clone, Copy, Default)]
pub struct PollEvent {
    pub read: bool,
    pub write: bool,
    pub error: bool,
}

static STOP: AtomicBool = AtomicBool::new(false);

extern "C" fn request_stop(_: i32) {
    STOP.store(true, Ordering::Relaxed);
}

pub fn install_shutdown_signals() -> io::Result<()> {
    STOP.store(false, Ordering::Relaxed);
    for signal in [libc::SIGTERM, libc::SIGINT] {
        if unsafe { libc::signal(signal, request_stop as *const () as libc::sighandler_t) }
            == libc::SIG_ERR
        {
            return Err(io::Error::last_os_error());
        }
    }
    Ok(())
}

pub fn shutdown_requested() -> bool {
    STOP.load(Ordering::Relaxed)
}

pub fn local_timestamp(unix_seconds: i64) -> Option<String> {
    let timestamp: libc::time_t = unix_seconds;
    let mut date = std::mem::MaybeUninit::<libc::tm>::uninit();
    unsafe {
        let date = libc::localtime_r(&timestamp, date.as_mut_ptr());
        if date.is_null() {
            return None;
        }
        let mut text = [0_u8; 32];
        let count = libc::strftime(
            text.as_mut_ptr().cast(),
            text.len(),
            c"%Y-%m-%dT%H:%M:%S".as_ptr(),
            date,
        );
        (count != 0).then(|| String::from_utf8_lossy(&text[..count]).into_owned())
    }
}

pub fn suppress_sigpipe(stream: &UnixStream) -> io::Result<()> {
    let value: libc::c_int = 1;
    check_os(unsafe {
        libc::setsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_NOSIGPIPE,
            (&raw const value).cast(),
            std::mem::size_of_val(&value) as libc::socklen_t,
        )
    })
}

pub fn probe_unix_socket(path: &std::path::Path) -> io::Result<()> {
    use std::os::{
        fd::{FromRawFd, OwnedFd},
        unix::ffi::OsStrExt,
    };
    let bytes = path.as_os_str().as_bytes();
    // Darwin sockaddr_un is entirely integer fields and permits zero initialization.
    let mut address: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    if bytes.len() >= address.sun_path.len() || bytes.contains(&0) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Invalid Unix socket path",
        ));
    }
    address.sun_family = libc::AF_UNIX as libc::sa_family_t;
    address.sun_len = (std::mem::offset_of!(libc::sockaddr_un, sun_path) + bytes.len() + 1) as u8;
    for (slot, &byte) in address.sun_path.iter_mut().zip(bytes) {
        *slot = byte as libc::c_char;
    }
    let fd = unsafe { libc::socket(libc::AF_UNIX, libc::SOCK_STREAM, 0) };
    check_os(fd)?;
    let socket = unsafe { OwnedFd::from_raw_fd(fd) };
    check_os(unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) })?;
    set_nonblocking(&socket)?;
    check_os(unsafe { libc::connect(fd, (&raw const address).cast(), address.sun_len.into()) })
}
