use std::{
    io::{self, Write},
    process::ExitCode,
};
use thinkbook_controld::{
    daemon::{Backends, ControlDaemon, DaemonOptions},
    socket::SocketServer,
};

const USAGE: &str = "Usage: thinkbook-controld [--observe] [--once | --status-only]";

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if args.iter().any(|arg| arg == "--help" || arg == "-h") {
        println!("{USAGE}");
        return ExitCode::SUCCESS;
    }
    let once = args.iter().any(|arg| arg == "--once");
    let status_only = args.iter().any(|arg| arg == "--status-only");
    if once && status_only
        || args
            .iter()
            .any(|arg| arg != "--observe" && arg != "--once" && arg != "--status-only")
    {
        eprintln!("{USAGE}");
        return ExitCode::from(2);
    }
    let options = DaemonOptions {
        observe: status_only || args.iter().any(|arg| arg == "--observe"),
        read_only: once || status_only,
        write_legacy: !status_only,
        ..DaemonOptions::default()
    };
    match run(options, status_only) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("thinkbook-controld: {error}");
            ExitCode::FAILURE
        }
    }
}

fn run(options: DaemonOptions, status_only: bool) -> io::Result<()> {
    if !status_only && tb_sys::effective_uid() != 0 {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "The daemon must run as root",
        ));
    }
    if options.read_only {
        let mut daemon = ControlDaemon::new(options.clone(), Backends::live(&options))?;
        let mut stdout = io::stdout().lock();
        stdout.write_all(&daemon.run_once()?)?;
        return stdout.write_all(b"\n");
    }
    tb_sys::install_shutdown_signals()?;
    let mut socket =
        SocketServer::bind(&options.socket_path, tb_sys::verify_peer_is_root_or_admin)?;
    let mut daemon = ControlDaemon::new(options.clone(), Backends::live(&options))?;
    daemon.run(&mut socket, tb_sys::shutdown_requested)
}
