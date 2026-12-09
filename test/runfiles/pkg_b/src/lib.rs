//! Runfiles lookups two packages deep: this library resolves binaries that
//! `pkg_a` declared, and a binary of `pkg_a` that itself needs runfiles.

use std::env::consts::EXE_SUFFIX;

use pkg_a_library::{invoke_binary, runfiles_are_manifest_based, say_hello_rlocationpath};
use runfiles::{rlocation, Runfiles};

/// The rlocation path of the `pkg_a_binary` binary, with the host's executable suffix.
pub fn pkg_a_binary_rlocationpath() -> String {
    format!("_main/test/runfiles/pkg_a/pkg_a_binary{EXE_SUFFIX}")
}

pub fn invoke_say_hello_binary_with_path() {
    let r = Runfiles::create().unwrap();
    let bin = rlocation!(r, say_hello_rlocationpath()).unwrap();
    println!("Invoking say_hello binary with path: {}", bin.display());

    invoke_binary(bin);
}

pub fn invoke_say_hello_binary_with_env_var() {
    let r = Runfiles::create().unwrap();
    let bin = rlocation!(r, env!("SAY_HELLO_BIN")).unwrap();
    println!("Invoking say_hello binary with env var: {}", bin.display());

    invoke_binary(bin);
}

pub fn invoke_pkg_a_binary_with_path() {
    let r = Runfiles::create().unwrap();
    let bin = rlocation!(r, pkg_a_binary_rlocationpath()).unwrap();
    println!("Invoking pkg_a binary with path: {}", bin.display());

    invoke_binary(bin);
}

pub fn invoke_pkg_a_binary_with_env_var() {
    let r = Runfiles::create().unwrap();
    let bin = rlocation!(r, env!("PKG_A_BINARY_BIN")).unwrap();
    println!("Invoking pkg_a binary with env var: {}", bin.display());

    invoke_binary(bin);
}

pub fn invoke_pkg_a_binary_with_late_join() {
    if runfiles_are_manifest_based() {
        println!("Skipping late join: runfiles are manifest based");
        return;
    }
    let r = Runfiles::create().unwrap();
    let bin_folder = rlocation!(r, "_main/test/runfiles/pkg_a").unwrap();

    let bin = bin_folder.join(format!("pkg_a_binary{EXE_SUFFIX}"));
    println!("Invoking pkg_a binary with late join: {}", bin.display());

    invoke_binary(bin);
}

pub fn invoke_pkg_a_binary_with_late_join_parent() {
    let r = Runfiles::create().unwrap();
    let bin_folder = rlocation!(r, pkg_a_binary_rlocationpath()).unwrap();

    let bin = bin_folder
        .parent()
        .unwrap()
        .join(format!("pkg_a_binary{EXE_SUFFIX}"));
    println!(
        "Invoking pkg_a binary with late join parent: {}",
        bin.display()
    );

    invoke_binary(bin);
}
