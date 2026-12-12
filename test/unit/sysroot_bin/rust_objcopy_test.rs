//! Checks that the `rust-objcopy` rustc strips binaries with can run.

use std::process::Command;

#[test]
fn rust_objcopy_runs() {
    let runfiles = runfiles::Runfiles::create().unwrap();
    let path = std::env::var("RUST_OBJCOPY").unwrap();
    let rust_objcopy = runfiles::rlocation!(runfiles, &path).unwrap();

    // On macOS the tool loads `libLLVM.dylib` relative to its own location,
    // and dyld aborts the process when that library is not there.
    let output = Command::new(&rust_objcopy)
        .arg("--version")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{} failed with {}:\n{}",
        rust_objcopy.display(),
        output.status,
        String::from_utf8_lossy(&output.stderr),
    );
    assert!(String::from_utf8_lossy(&output.stdout).contains("objcopy"));
}
