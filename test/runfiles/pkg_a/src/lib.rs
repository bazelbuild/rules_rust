//! Runfiles lookups of a binary from a library, one package deep.
//!
//! Every lookup is done four ways: by a spelled out rlocation path, by the
//! `$(rlocationpath ...)` the BUILD file placed in the environment, and by
//! resolving a parent directory and joining the file name afterwards.

use std::env::consts::EXE_SUFFIX;
use std::path::PathBuf;
use std::process;

use runfiles::{rlocation, Runfiles};

/// The rlocation path of the `say_hello` binary, with the host's executable suffix.
pub fn say_hello_rlocationpath() -> String {
    format!("_main/test/runfiles/pkg_a/say_hello{EXE_SUFFIX}")
}

/// Runfiles are manifest based, so directories cannot be resolved.
///
/// Bazel sets this variable when `--noenable_runfiles` is in effect.
pub fn runfiles_are_manifest_only() -> bool {
    std::env::var("RUNFILES_MANIFEST_ONLY").as_deref() == Ok("1")
}

pub fn invoke_binary(bin: PathBuf) {
    let child = process::Command::new(&bin)
        .stdin(process::Stdio::piped())
        .stdout(process::Stdio::piped())
        .spawn()
        .unwrap_or_else(|e| panic!("Failed to spawn {}: {e}", bin.display()));
    let output = child.wait_with_output().expect("Failed to read stdout");
    assert!(
        output.status.success(),
        "{} failed: {output:?}",
        bin.display()
    );
    let stdout = String::from_utf8(output.stdout).unwrap();
    println!("binary output: {}", stdout.trim());
}

pub fn invoke_say_hello_binary_with_path() {
    let r = Runfiles::create().unwrap();
    let bin = rlocation!(r, say_hello_rlocationpath()).unwrap();
    println!("Invoking say_hello binary with path:    {}", bin.display());

    invoke_binary(bin);
}

pub fn invoke_say_hello_binary_with_env_var() {
    let r = Runfiles::create().unwrap();
    let bin = rlocation!(r, env!("SAY_HELLO_BIN")).unwrap();
    println!("Invoking say_hello binary with env var: {}", bin.display());

    invoke_binary(bin);
}

pub fn invoke_say_hello_with_late_join() {
    if runfiles_are_manifest_only() {
        println!("Skipping late join: runfiles are manifest only");
        return;
    }
    let r = Runfiles::create().unwrap();
    let bin_folder = rlocation!(r, "_main/test/runfiles/pkg_a").unwrap();

    let bin = bin_folder.join(format!("say_hello{EXE_SUFFIX}"));
    println!(
        "Invoking say_hello binary with late join: {}",
        bin.display()
    );

    invoke_binary(bin);
}

pub fn invoke_say_hello_with_late_join_parent() {
    let r = Runfiles::create().unwrap();
    let bin_folder = rlocation!(r, say_hello_rlocationpath()).unwrap();

    let bin = bin_folder
        .parent()
        .unwrap()
        .join(format!("say_hello{EXE_SUFFIX}"));
    println!(
        "Invoking say_hello binary with late join parent: {}",
        bin.display()
    );

    invoke_binary(bin);
}
