#[test]
fn detects_invalid_destroy_aliasing() {
    let runfiles = runfiles::Runfiles::create().unwrap();
    let executable = runfiles.rlocation(env!("MIRI_BIN")).unwrap();
    let output = std::process::Command::new(executable)
        .env("RULES_RUST_MIRI_MANIFEST", env!("MIRI_MANIFEST"))
        .env_remove("TESTBRIDGE_TEST_ONLY")
        .output()
        .unwrap();
    assert!(!output.status.success(), "invalid aliasing was accepted");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("Undefined Behavior"), "{stderr}");
    assert!(stderr.contains("borrow"), "{stderr}");
}
