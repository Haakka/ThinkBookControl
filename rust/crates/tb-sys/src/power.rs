use std::{
    ffi::c_void,
    io,
    ptr::{NonNull, null_mut},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, SyncSender},
    },
    thread::{self, JoinHandle},
    time::Duration,
};

use crate::hardware::Connection;

type CfRef = *const c_void;

unsafe extern "C" {
    fn CFRelease(object: CfRef);
    fn CFStringGetCString(
        string: CfRef,
        buf: *mut libc::c_char,
        size: libc::c_long,
        encoding: u32,
    ) -> u8;
    static kCFRunLoopDefaultMode: CfRef;
    fn CFRunLoopGetCurrent() -> CfRef;
    fn CFRunLoopAddSource(run_loop: CfRef, source: CfRef, mode: CfRef);
    fn CFRunLoopRemoveSource(run_loop: CfRef, source: CfRef, mode: CfRef);
    fn CFRunLoopRunInMode(mode: CfRef, seconds: f64, return_after_source: u8) -> i32;

    fn IOPSCopyPowerSourcesInfo() -> CfRef;
    fn IOPSGetProvidingPowerSourceType(info: CfRef) -> CfRef;
    fn IORegisterForSystemPower(
        context: *mut c_void,
        port: *mut *mut c_void,
        callback: extern "C" fn(*mut c_void, u32, u32, *mut c_void),
        notifier: *mut u32,
    ) -> u32;
    fn IODeregisterForSystemPower(notifier: *mut u32) -> i32;
    fn IOAllowPowerChange(connection: u32, token: libc::c_long) -> i32;
    fn IONotificationPortGetRunLoopSource(port: *mut c_void) -> CfRef;
    fn IONotificationPortDestroy(port: *mut c_void);
}

struct CfOwned(NonNull<c_void>);

impl Drop for CfOwned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.0.as_ptr()) };
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum PowerSourceKind {
    Ac,
    Battery,
    #[default]
    Unknown,
}

#[derive(Default)]
pub struct PowerSourceReader;

impl PowerSourceReader {
    pub fn read(&self) -> PowerSourceKind {
        // The Copy result is retained. The type string is borrowed until info is released.
        unsafe {
            let Some(info) = NonNull::new(IOPSCopyPowerSourcesInfo().cast_mut()).map(CfOwned)
            else {
                return PowerSourceKind::Unknown;
            };
            let kind = IOPSGetProvidingPowerSourceType(info.0.as_ptr());
            let mut text = [0_u8; 32];
            const UTF8: u32 = 0x0800_0100;
            if kind.is_null()
                || CFStringGetCString(kind, text.as_mut_ptr().cast(), text.len() as _, UTF8) == 0
            {
                return PowerSourceKind::Unknown;
            }
            match std::ffi::CStr::from_ptr(text.as_ptr().cast()).to_bytes() {
                b"AC Power" => PowerSourceKind::Ac,
                b"Battery Power" => PowerSourceKind::Battery,
                _ => PowerSourceKind::Unknown,
            }
        }
    }
}

pub enum PowerEvent {
    /// Dropping the sender also acknowledges the notification.
    Sleep(SyncSender<()>),
    Wake,
}

struct PowerContext {
    events: SyncSender<PowerEvent>,
    connection: u32,
}

extern "C" fn power_changed(context: *mut c_void, _: u32, message: u32, token: *mut c_void) {
    // Only registered while the pinned context is live, on its owning run-loop thread.
    let context = unsafe { &*context.cast::<PowerContext>() };
    match message {
        0xe000_0270 => {}
        0xe000_0280 => {
            let (ack, wait) = mpsc::sync_channel(1);
            if context.events.try_send(PowerEvent::Sleep(ack)).is_ok() {
                let _ = wait.recv_timeout(Duration::from_secs(12));
            }
        }
        0xe000_0300 => {
            let _ = context.events.try_send(PowerEvent::Wake);
            return;
        }
        _ => return,
    }
    unsafe { IOAllowPowerChange(context.connection, token as libc::c_long) };
}

struct PowerRegistration {
    _connection: Connection,
    port: *mut c_void,
    notifier: u32,
}

impl Drop for PowerRegistration {
    fn drop(&mut self) {
        unsafe {
            if self.notifier != 0 {
                IODeregisterForSystemPower(&mut self.notifier);
            }
            if !self.port.is_null() {
                IONotificationPortDestroy(self.port);
            }
        }
    }
}

pub struct SystemPowerMonitor {
    events: Option<Receiver<PowerEvent>>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl SystemPowerMonitor {
    pub fn start() -> io::Result<Self> {
        let (sender, events) = mpsc::sync_channel(8);
        let (ready, result) = mpsc::sync_channel(1);
        let stop = Arc::new(AtomicBool::new(false));
        let thread_stop = Arc::clone(&stop);
        let thread = thread::Builder::new()
            .name("system-power".into())
            .spawn(move || {
                let mut context = Box::new(PowerContext {
                    events: sender,
                    connection: 0,
                });
                let mut registration = PowerRegistration {
                    _connection: Connection(0),
                    port: null_mut(),
                    notifier: 0,
                };
                // Registration, callback, and teardown all run on this thread.
                unsafe {
                    context.connection = IORegisterForSystemPower(
                        (&raw mut *context).cast(),
                        &mut registration.port,
                        power_changed,
                        &mut registration.notifier,
                    );
                    registration._connection.0 = context.connection;
                    let source = if registration.port.is_null() {
                        std::ptr::null()
                    } else {
                        IONotificationPortGetRunLoopSource(registration.port)
                    };
                    if context.connection == 0 || source.is_null() {
                        let _ = ready.send(false);
                        return;
                    }
                    let mode = kCFRunLoopDefaultMode;
                    let run_loop = CFRunLoopGetCurrent();
                    CFRunLoopAddSource(run_loop, source, mode);
                    if ready.send(true).is_ok() {
                        while !thread_stop.load(Ordering::Relaxed) {
                            CFRunLoopRunInMode(mode, 0.1, 1);
                        }
                    }
                    CFRunLoopRemoveSource(run_loop, source, mode);
                }
            })?;
        if result.recv() != Ok(true) {
            let _ = thread.join();
            return Err(io::Error::other(
                "Unable to register for system power notifications",
            ));
        }
        Ok(Self {
            events: Some(events),
            stop,
            thread: Some(thread),
        })
    }

    pub fn try_event(&self) -> Option<PowerEvent> {
        self.events.as_ref()?.try_recv().ok()
    }
}

impl Drop for SystemPowerMonitor {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        self.events.take();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
