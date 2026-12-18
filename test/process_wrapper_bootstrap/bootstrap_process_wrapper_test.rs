//! Tests for the bootstrap process wrapper

use std::path::PathBuf;
use std::process::Command;

use runfiles::Runfiles;

fn bootstrap_process_wrapper() -> PathBuf {
    let rfiles = Runfiles::current().unwrap();
    runfiles::rlocation!(rfiles, std::env::var("BOOTSTRAP_PROCESS_WRAPPER").unwrap()).unwrap()
}

/// Run a command through the bootstrap process wrapper and return the lines
/// it printed.
fn run(args: &[&str]) -> Vec<String> {
    let output = Command::new(bootstrap_process_wrapper())
        .args(["--subst", "pwd=${pwd}", "--"])
        .args(args)
        .env("RULES_RUST_TEST_EXPANDED", "${pwd}/env")
        .env("RULES_RUST_TEST_UNCHANGED", "no placeholder")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "the bootstrap process wrapper failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout)
        .unwrap()
        .lines()
        .map(|line| line.trim_end().to_owned())
        .collect()
}

/// Test that the bootstrap process wrapper replaces `${pwd}` in environment
/// variables and in arguments. The real process wrapper does both.
#[cfg(unix)]
#[test]
fn test_expands_pwd() {
    let pwd = std::env::current_dir().unwrap();
    let pwd = pwd.to_str().unwrap();

    assert_eq!(
        run(&[
            "/bin/sh",
            "-c",
            r#"printf '%s\n%s\n%s\n' "$RULES_RUST_TEST_EXPANDED" "$RULES_RUST_TEST_UNCHANGED" "$1""#,
            "sh",
            "${pwd}/arg",
        ]),
        vec![
            format!("{pwd}/env"),
            "no placeholder".to_owned(),
            format!("{pwd}/arg"),
        ]
    );
}

/// Test that the bootstrap process wrapper replaces `${pwd}` in environment
/// variables and in arguments. The real process wrapper does both.
///
/// The child command is `cmd /C set <prefix>`, which prints every variable
/// with that prefix from the child's own environment. This avoids `%VAR%`
/// expansions in the arguments, which cmd would expand too early.
#[cfg(windows)]
#[test]
fn test_expands_pwd() {
    let pwd = std::env::current_dir().unwrap();
    let pwd = pwd.to_str().unwrap();

    assert_eq!(
        run(&["cmd", "/C", "set", "RULES_RUST_TEST_"]),
        vec![
            format!("RULES_RUST_TEST_EXPANDED={pwd}/env"),
            "RULES_RUST_TEST_UNCHANGED=no placeholder".to_owned(),
        ]
    );
    assert_eq!(
        run(&["cmd", "/C", "echo", "${pwd}/arg"]),
        vec![format!("{pwd}/arg")]
    );
}
