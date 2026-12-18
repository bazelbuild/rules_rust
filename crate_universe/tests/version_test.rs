//! A small test binary for ensuring the version of the rules matches the binary version
//! and that the `rustc-cfgs` tables cover the Rust releases the rules support.

use std::collections::BTreeSet;
use std::fs::File;
use std::io::{BufRead, BufReader};
use std::path::PathBuf;

fn cargo_toml_path() -> PathBuf {
    let r = runfiles::Runfiles::current().unwrap();
    runfiles::rlocation!(r, env!("CARGO_TOML")).unwrap()
}

fn version_bzl_path() -> PathBuf {
    let r = runfiles::Runfiles::current().unwrap();
    runfiles::rlocation!(r, env!("VERSION_BZL")).unwrap()
}

fn known_shas_bzl_path() -> PathBuf {
    let r = runfiles::Runfiles::current().unwrap();
    runfiles::rlocation!(r, env!("KNOWN_SHAS_BZL")).unwrap()
}

/// The stable releases `known_shas.bzl` pins a `rustc` for, as
/// `major.minor.patch`: the version of each `"rustc-<version>-<triple>..."`
/// key. Beta and nightly artifacts are keyed by date and carry no version.
fn supported_rust_releases() -> BTreeSet<String> {
    let file = File::open(known_shas_bzl_path()).expect("Failed to load known_shas.bzl file");
    BufReader::new(file)
        .lines()
        .map_while(Result::ok)
        .filter_map(|line| {
            let version = line.trim().strip_prefix("\"rustc-")?.split('-').next()?;
            let is_release = version.split('.').count() == 3
                && version.split('.').all(|part| part.parse::<u32>().is_ok());
            is_release.then(|| version.to_owned())
        })
        .collect()
}

#[test]
fn test_rustc_cfgs_covers_supported_rust_releases() {
    let supported = supported_rust_releases();
    assert!(
        !supported.is_empty(),
        "Found no stable `rustc` in `//rust/private:known_shas.bzl`"
    );

    let covered: BTreeSet<&str> = rustc_cfgs::releases().collect();
    let missing: Vec<&str> = supported
        .iter()
        .map(String::as_str)
        .filter(|release| !covered.contains(release))
        .collect();

    assert!(
        missing.is_empty(),
        "The `rustc-cfgs` crate has no `rustc --print=cfg` tables for Rust {}, which \
         `//rust/private:known_shas.bzl` supports. Bump `rustc-cfgs` in \
         `//crate_universe:Cargo.toml` to a version which covers them and run \
         `bazel run //crate_universe/3rdparty:crates_vendor`.",
        missing.join(", "),
    );
}

#[test]
fn test_cargo_and_bazel_versions() {
    // Parse the version field from the `cargo-bazel` Cargo.toml file
    let cargo_version = {
        let cargo_path = cargo_toml_path();
        let file = File::open(cargo_path).expect("Failed to load Cargo.toml file");
        BufReader::new(file)
            .lines()
            .map_while(Result::ok)
            .find(|line| line.contains("version = "))
            .map(|line| {
                line.trim()
                    .replace("version = ", "")
                    .trim_matches('\"')
                    .to_owned()
            })
            .expect("The version.bzl file should have a line with `version = `")
    };

    // Parse the version global from the Bazel module
    let bazel_version = {
        let bazel_path = version_bzl_path();
        let file = File::open(bazel_path).expect("Failed to load versions.bzl file");
        BufReader::new(file)
            .lines()
            .map_while(Result::ok)
            .find(|line| line.contains("VERSION = "))
            .map(|line| {
                line.trim()
                    .replace("VERSION = ", "")
                    .trim_matches('\"')
                    .to_owned()
            })
            .expect("The version.bzl file should have a line with `VERSION = `")
    };

    assert_eq!(cargo_version, bazel_version, "make sure `//crate_universe:version.bzl` and `//crate_universe:Cargo.toml` have matching versions.");
}
