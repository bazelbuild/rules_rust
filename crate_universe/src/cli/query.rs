//! The cli entrypoint for the `query` subcommand

use std::fs;
use std::path::PathBuf;

use anyhow::{anyhow, bail, Result};
use clap::Parser;

use crate::config::Config;
use crate::context::Context;
use crate::lockfile::{parse_lockfile, Digest, Inputs, Provenance};
use crate::metadata::rustc_cfgs::RustcCfgSource;
use crate::splicing::SplicingManifest;

/// Command line options for the `query` subcommand
#[derive(Parser, Debug)]
#[clap(about = "Command line options for the `query` subcommand", version)]
pub struct QueryOptions {
    /// The lockfile path for reproducible Cargo->Bazel renderings
    #[clap(long)]
    pub lockfile: PathBuf,

    /// The config file with information about the Bazel and Cargo workspace
    #[clap(long)]
    pub config: PathBuf,

    /// A generated manifest of splicing inputs
    #[clap(long)]
    pub splicing_manifest: PathBuf,

    /// Only check that this version of `cargo-bazel` can read the lockfile;
    /// its digest is not compared.
    #[clap(long)]
    pub load_only: bool,

    /// A rustc to ask for the `rustc --print=cfg` values of the platforms, in
    /// place of the `rustc-cfgs` tables. Checking a digest reads them.
    #[clap(long)]
    pub rustc: Option<PathBuf>,

    /// The Rust release whose `rustc --print=cfg` tables `cfg(...)` dependencies
    /// are evaluated against, as `rustc --version` reports it; the lockfile
    /// records it and the digest of the values. Required unless
    /// `--rustc` is given.
    #[clap(long, conflicts_with = "rustc")]
    pub rustc_version: Option<String>,
}

/// Printed for a lockfile which is out of date for a reason its recorded
/// inputs account for, or which is empty. Such a lockfile is safe to
/// regenerate without being asked.
const EXPLAINED: &str = "explained";

/// Printed for a lockfile which is out of date for any other reason: one that
/// cannot be read, one which predates recorded inputs, one edited by hand, or
/// one whose digest moved with every recorded input in place.
const UNEXPLAINED: &str = "unexplained";

/// Determine if the current lockfile needs to be re-pinned
///
/// A lockfile which does is reported as an error, after one line on stdout
/// saying whether the reason is [EXPLAINED] or [UNEXPLAINED].
pub fn query(opt: QueryOptions) -> Result<()> {
    let (explained, error) = match check(opt) {
        Ok(Ok(())) => return Ok(()),
        Ok(Err(Stale { explained, error })) => (explained, error),
        Err(error) => (false, error),
    };
    println!("{}", if explained { EXPLAINED } else { UNEXPLAINED });
    Err(error)
}

/// A lockfile which is out of date.
struct Stale {
    /// Whether its recorded inputs account for that.
    explained: bool,
    error: anyhow::Error,
}

/// Compares the lockfile with its inputs. The outer error is one in reading
/// either.
fn check(opt: QueryOptions) -> Result<std::result::Result<(), Stale>> {
    // Read the lockfile
    let content = match fs::read_to_string(&opt.lockfile) {
        Ok(c) => c,
        Err(e) => bail!(
            "Unable to read lockfile `{}`\n{:?}",
            opt.lockfile.display(),
            e
        ),
    };

    // An empty lockfile is one yet to be generated.
    if content.trim().is_empty() {
        return Ok(Err(Stale {
            explained: true,
            error: anyhow!("The lockfile is empty"),
        }));
    }

    // Deserialize it so we can easily compare it with
    let lockfile: Context = match parse_lockfile(&content) {
        Ok(ctx) => ctx,
        Err(e) => bail!(
            "Could not load lockfile `{}`: {}",
            opt.lockfile.display(),
            e
        ),
    };

    if opt.load_only {
        return Ok(Ok(()));
    }

    // Check to see if a digest has been set
    let digest = match &lockfile.checksum {
        Some(d) => d.clone(),
        None => bail!("No digest provided in lockfile"),
    };

    // Load the config file. `config.label_injection_mapping` is populated
    // but unused for the digest check — `Digest::new` sanitizes it out
    // before hashing so this comparison stays stable across consumer-side
    // overrides (e.g., `single_version_override` on an injected dep);
    // otherwise every override would force a producer-side repin.
    let config = Config::try_from_path(&opt.config)?;

    let splicing_manifest = SplicingManifest::try_from_path(&opt.splicing_manifest)?;

    // Generate a new digest so we can compare it with the one in the lockfile
    let rustc_cfgs = RustcCfgSource::new(opt.rustc.clone(), opt.rustc_version.as_deref())?
        .ok_or_else(|| {
            anyhow::anyhow!("Checking a lockfile needs `--rustc-version` or `--rustc`")
        })?;
    let provenance = Provenance::current(
        &config.supported_platform_triples,
        rustc_cfgs.describe()?,
        &rustc_cfgs.texts_for(&config.supported_platform_triples)?,
    );
    let expected = Digest::new(&lockfile, &provenance, &splicing_manifest, None)?;

    if digest != expected {
        // Say which input changed, so a repin is never a mystery.
        let current = Inputs::new(&lockfile, &provenance, &splicing_manifest, None)?;
        let explained = lockfile
            .inputs
            .as_ref()
            .is_some_and(|recorded| recorded.explains(&current));
        let reason = match &lockfile.inputs {
            Some(recorded) => {
                let changed = recorded.changed_since(&current);
                if changed.is_empty() {
                    "None of the inputs the lockfile records changed; what the digest covers did."
                        .to_owned()
                } else {
                    format!(
                        "Changed since the lockfile was written: {}",
                        changed.join(", ")
                    )
                }
            }
            None => {
                "The lockfile does not record its inputs, so what changed is not known.".to_owned()
            }
        };
        return Ok(Err(Stale {
            explained,
            error: anyhow!(
                "Digests do not match: Current {digest:?} != Expected {expected:?}\n{reason}"
            ),
        }));
    }

    // There is no need to repin
    Ok(Ok(()))
}
