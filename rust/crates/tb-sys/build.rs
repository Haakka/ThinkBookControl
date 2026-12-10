use std::{env, path::PathBuf, process::Command};

fn run(command: &mut Command) {
    let status = command.status().expect("execute xcrun");
    assert!(status.success(), "{command:?} returned {status}");
}

fn main() {
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR"));
    let object = out.join("thinkbook_nvrm_rusd.o");
    let source = "../../../Sources/CNvrmTelemetry/thinkbook_nvrm_rusd.c";
    println!("cargo:rerun-if-changed={source}");
    println!("cargo:rerun-if-changed=abi_checks.h");
    println!(
        "cargo:rerun-if-changed=../../../Sources/CNvrmTelemetry/include/thinkbook_nvrm_rusd.h"
    );
    println!("cargo:rerun-if-changed=../../../Sources/CThinkBookABI/include/thinkbook_fan_abi.h");
    println!("cargo:rerun-if-changed=../../../Sources/CThinkBookABI/include/thinkbook_smu_abi.h");
    run(Command::new("xcrun")
        .args([
            "--sdk",
            "macosx",
            "clang",
            "-arch",
            "x86_64",
            "-mmacosx-version-min=15.0",
            "-O2",
            "-I../../../Sources/CNvrmTelemetry/include",
            "-include",
            "abi_checks.h",
            "-c",
            source,
            "-o",
        ])
        .arg(&object));
    run(Command::new("xcrun")
        .args(["--sdk", "macosx", "ar", "rcs"])
        .arg(out.join("libthinkbook_nvrm_rusd.a"))
        .arg(object));
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=thinkbook_nvrm_rusd");
    println!("cargo:rustc-link-lib=framework=IOKit");
    println!("cargo:rustc-link-lib=framework=CoreFoundation");
}
