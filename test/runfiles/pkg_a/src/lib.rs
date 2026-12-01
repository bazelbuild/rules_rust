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

/// Whether the runfiles library will resolve paths through a manifest, in
/// which case directories cannot be looked up, only files.
///
/// This mirrors how `runfiles::Runfiles::create` discovers its mode: a
/// non-empty `RUNFILES_MANIFEST_FILE` wins, then a `MANIFEST` inside the
/// runfiles directory, and without a runfiles directory only a manifest is
/// left. `bazel run` writes that `MANIFEST` next to the tree, so directory
/// lookups work under `bazel test` but not under `bazel run`.
pub fn runfiles_are_manifest_based() -> bool {
    if std::env::var_os("RUNFILES_MANIFEST_FILE").is_some_and(|v| !v.is_empty()) {
        return true;
    }
    match runfiles::find_runfiles_dir() {
        Ok(dir) => dir.join("MANIFEST").exists(),
        Err(_) => true,
    }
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
    if runfiles_are_manifest_based() {
        println!("Skipping late join: runfiles are manifest based");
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
