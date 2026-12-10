use std::io::{self, Write};
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let args: Vec<_> = args.iter().map(|arg| arg.to_string_lossy()).collect();
    let args: Vec<_> = args.iter().map(|arg| arg.as_ref()).collect();
    let result = thinkbook_cli::run(&args, &thinkbook_cli::Client::default());
    if io::stdout().write_all(result.stdout.as_bytes()).is_err() {
        return ExitCode::FAILURE;
    }
    let _ = io::stderr().write_all(result.stderr.as_bytes());
    ExitCode::from(result.exit_code as u8)
}
