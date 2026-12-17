//! `RunfilesBuilder::install` shares the process-wide instance with every
//! other test in a process, so it has a test binary of its own.

use std::path::PathBuf;

use runfiles::{rlocation, Runfiles, RunfilesError};

#[test]
fn test_install_seeds_current() {
    let installed = Runfiles::builder()
        .directory("/installed")
        .repo_mapping("")
        .install()
        .unwrap();

    // `current` returns the installed instance and never runs discovery.
    let current = Runfiles::current().unwrap();
    assert!(std::ptr::eq(installed, current));
    assert_eq!(
        rlocation!(current, "rules_rust/rust/runfiles/data/sample.txt"),
        Some(PathBuf::from(
            "/installed/rules_rust/rust/runfiles/data/sample.txt"
        )),
    );

    // The instance can only be set once.
    let again = Runfiles::builder().directory("/other").install();
    assert!(matches!(
        again,
        Err(RunfilesError::RunfilesAlreadyInstalled)
    ));
    assert!(std::ptr::eq(installed, Runfiles::current().unwrap()));
}
