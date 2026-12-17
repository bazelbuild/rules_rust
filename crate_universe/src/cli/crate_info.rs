//! The cli entrypoint for the `crate-info` subcommand

use std::fs;
use std::path::PathBuf;

use anyhow::{Context, Result};
use clap::Parser;

use crate::package_env::{env_file, license_file_bzl};

/// Command line options for the `crate-info` subcommand
#[derive(Parser, Debug)]
#[clap(
    about = "Write what Bazel needs from the manifest of a fetched crate",
    version
)]
pub struct CrateInfoOptions {
    /// The `Cargo.toml` of the crate.
    #[clap(long)]
    pub manifest_path: PathBuf,

    /// Where to write the env file with the crate's `CARGO_PKG_*` variables.
    #[clap(long)]
    pub env_path: PathBuf,

    /// Where to write the `.bzl` file naming the crate's license file.
    #[clap(long)]
    pub license_path: PathBuf,
}

/// Derive from a crate's own sources what a lockfile would otherwise record:
/// the variables Cargo sets from the manifest and where the license text is.
/// A crate's repository runs this once when it is fetched.
pub fn crate_info(opt: CrateInfoOptions) -> Result<()> {
    let content = fs::read_to_string(&opt.manifest_path)
        .with_context(|| format!("Failed to read {}", opt.manifest_path.display()))?;
    let package_root = opt
        .manifest_path
        .parent()
        .context("The manifest has no parent directory")?;

    let env = env_file(&content).with_context(|| {
        format!(
            "Failed to derive Cargo's package variables from {}",
            opt.manifest_path.display()
        )
    })?;
    fs::write(&opt.env_path, env)
        .with_context(|| format!("Failed to write {}", opt.env_path.display()))?;

    let license = license_file_bzl(&content, package_root).with_context(|| {
        format!(
            "Failed to locate the license file of {}",
            opt.manifest_path.display()
        )
    })?;
    fs::write(&opt.license_path, license)
        .with_context(|| format!("Failed to write {}", opt.license_path.display()))
}
