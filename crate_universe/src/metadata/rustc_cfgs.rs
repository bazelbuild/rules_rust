//! Where the `rustc --print=cfg` values `cfg(...)` dependencies are evaluated
//! against come from.
//!
//! By default the tables of the `rustc-cfgs` crate, which records what each
//! stable release prints for each of its targets, so resolving needs no
//! compiler and every host sees the values of the toolchain's release. The
//! root module can name a rustc instead, which is then asked for every
//! platform; that is the way to a target outside the release's target list or
//! to a nightly's exact unstable cfgs. [digest] of the values resolved against
//! is an input to the lockfile's digest, so a toolchain update repins only
//! when they changed.

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;

use anyhow::{bail, Context, Result};
use hex::ToHex;
use sha2::{Digest as Sha2Digest, Sha256};

use crate::utils::target_triple::TargetTriple;

/// Where the cfg values of a platform come from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum RustcCfgSource {
    /// The `rustc-cfgs` tables of a stable release.
    Release(&'static str),
    /// A rustc to ask.
    Rustc(PathBuf),
}

impl RustcCfgSource {
    /// `rustc`, when given, else the tables for `version`, when given.
    pub(crate) fn new(rustc: Option<PathBuf>, version: Option<&str>) -> Result<Option<Self>> {
        if let Some(rustc) = rustc {
            return Ok(Some(Self::Rustc(rustc)));
        }
        version.map(Self::for_version).transpose()
    }

    /// The tables for the rustc of `version`, as `rustc --version` or
    /// `cargo -vV` report it. Which tables answer for a version without its
    /// own, such as a pre-release or a release newer than the crate, is up to
    /// [rustc_cfgs::release_for].
    pub(crate) fn for_version(version: &str) -> Result<Self> {
        match rustc_cfgs::release_for(version) {
            Some(release) => Ok(Self::Release(release)),
            None => {
                let mut releases = rustc_cfgs::releases();
                let (first, last) = (
                    releases.next().unwrap_or("?"),
                    releases.last().unwrap_or("?"),
                );
                bail!(
                    "No `rustc --print=cfg` tables for Rust `{version}`: `rustc-cfgs` {} covers {first} \
                     through {last}. Update `rules_rust`, or name a rustc in the root module with \
                     `crate.host_tools(cargo = ..., rustc = ...)`.",
                    env!("CARGO_PKG_VERSION")
                )
            }
        }
    }

    /// What the values came from, for the lockfile: the release, or the
    /// `rustc --version` line of the rustc asked.
    pub(crate) fn describe(&self) -> Result<String> {
        match self {
            Self::Release(release) => Ok((*release).to_owned()),
            Self::Rustc(rustc) => {
                let output = Command::new(rustc)
                    .arg("--version")
                    .output()
                    .with_context(|| format!("Error spawning `{} --version`", rustc.display()))?;
                if !output.status.success() {
                    bail!("Failed to query the version of {}", rustc.display());
                }
                Ok(String::from_utf8_lossy(&output.stdout).trim().to_owned())
            }
        }
    }

    /// The cfg text of one Cargo triple, as `rustc --print=cfg` prints it,
    /// lines sorted.
    pub(crate) fn text(&self, triple: &str) -> Result<String> {
        self.texts([triple])
            .map(|mut texts| texts.remove(triple).expect("asked for"))
    }

    /// The cfg texts of the Cargo triples of Bazel `triples`, keyed by Cargo
    /// triple; several Bazel triples can map onto one.
    pub(crate) fn texts_for(
        &self,
        triples: &BTreeSet<TargetTriple>,
    ) -> Result<BTreeMap<String, String>> {
        let cargo_triples: BTreeSet<String> = triples.iter().map(TargetTriple::to_cargo).collect();
        self.texts(cargo_triples.iter().map(String::as_str))
    }

    /// The cfg text of each of the Cargo `triples`, keyed by triple.
    pub(crate) fn texts<'a>(
        &self,
        triples: impl IntoIterator<Item = &'a str>,
    ) -> Result<BTreeMap<String, String>> {
        match self {
            Self::Rustc(rustc) => print_cfgs(rustc, triples),
            Self::Release(release) => triples
                .into_iter()
                .map(|triple| match rustc_cfgs::cfgs(release, triple) {
                    Some(cfgs) => Ok((triple.to_owned(), cfgs.to_string().trim_end().to_owned())),
                    None => bail!(
                        "Rust {release} has no target `{triple}` in its `rustc --print=target-list`, so \
                         `rustc-cfgs` records no cfg values for it. To resolve for it, name a rustc \
                         which knows it in the root module: `crate.host_tools(cargo = ..., rustc = ...)`."
                    ),
                })
                .collect(),
        }
    }
}

/// The digest of cfg values, as [RustcCfgSource::texts] returns them, written
/// `sha256:<hex>`.
pub(crate) fn digest(texts: &BTreeMap<String, String>) -> String {
    let mut hasher = Sha256::new();
    for (triple, text) in texts {
        hasher.update(triple.as_bytes());
        hasher.update(b"\0");
        hasher.update(text.as_bytes());
        hasher.update(b"\0");
    }
    format!("sha256:{}", hasher.finalize().encode_hex::<String>())
}

/// `rustc --print=cfg` of each triple as one text, the lines sorted.
///
/// Each triple is one rustc process and the processes run at the same time,
/// which matters where spawning one is slow.
fn print_cfgs<'a>(
    rustc: &Path,
    triples: impl IntoIterator<Item = &'a str>,
) -> Result<BTreeMap<String, String>> {
    thread::scope(|scope| {
        let handles: Vec<_> = triples
            .into_iter()
            .map(|triple| (triple, scope.spawn(move || print_cfg(rustc, triple))))
            .collect();
        handles
            .into_iter()
            .map(|(triple, handle)| {
                let lines = handle
                    .join()
                    .unwrap_or_else(|_| bail!("`rustc --print=cfg --target={triple}` panicked"))?;
                Ok((triple.to_owned(), lines.join("\n")))
            })
            .collect()
    })
}

/// Runs `rustc --print=cfg --target={triple}` and returns its lines, sorted.
fn print_cfg(rustc: &Path, triple: &str) -> Result<Vec<String>> {
    let output = Command::new(rustc)
        .arg("--print=cfg")
        .arg(format!("--target={triple}"))
        .output()
        .with_context(|| {
            format!(
                "Error spawning `{} --print=cfg --target={}`",
                rustc.display(),
                triple
            )
        })?;

    if !output.status.success() {
        tracing::error!("{}", String::from_utf8_lossy(&output.stderr));
        bail!(
            "Failed to query rustc for the cfg values of the target triple '{}': {}",
            triple,
            output.status
        );
    }

    let text = String::from_utf8(output.stdout)
        .with_context(|| format!("`rustc --print=cfg --target={triple}` emitted invalid UTF-8"))?;
    let mut cfgs: Vec<String> = text
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(str::to_owned)
        .collect();
    cfgs.sort();
    cfgs.dedup();
    Ok(cfgs)
}

#[cfg(test)]
mod test {
    use super::*;

    #[test]
    fn tables_answer_without_a_rustc() {
        let source = RustcCfgSource::for_version("rustc 1.100.1 (20ddd0171 2026-11-25)").unwrap();
        assert_eq!(source, RustcCfgSource::Release("1.100.1"));
        let text = source.text("x86_64-unknown-linux-gnu").unwrap();
        assert!(text.lines().any(|l| l == r#"target_os="linux""#), "{text}");
        assert!(!text.ends_with('\n'));
        // A nightly reads the newest stable release below it.
        assert_eq!(
            RustcCfgSource::for_version("1.101.0-nightly").unwrap(),
            RustcCfgSource::Release("1.100.1")
        );
        let err = RustcCfgSource::for_version("1.29.0").unwrap_err();
        assert!(err.to_string().contains("host_tools"), "{err}");
        let err = source.text("mips-unknown-nowhere").unwrap_err();
        assert!(err.to_string().contains("mips-unknown-nowhere"), "{err}");
    }

    #[test]
    fn tables_match_the_print_cfg_parser() {
        // The text is in the form the resolver parses, see `parse_cfgs`.
        let source = RustcCfgSource::Release("1.100.1");
        for triple in [
            "aarch64-apple-darwin",
            "wasm32-unknown-unknown",
            "thumbv6m-none-eabi",
        ] {
            for line in source.text(triple).unwrap().lines() {
                line.parse::<cargo_platform::Cfg>()
                    .unwrap_or_else(|e| panic!("{triple}: {line}: {e}"));
            }
        }
    }

    #[test]
    fn digest_covers_triples_and_values() {
        let source = RustcCfgSource::Release("1.100.1");
        let texts = source.texts(["x86_64-unknown-linux-gnu"]).unwrap();
        let base = digest(&texts);
        assert_eq!(base, digest(&texts.clone()));
        let mut renamed = BTreeMap::new();
        renamed.insert(
            "aarch64-unknown-linux-gnu".to_owned(),
            texts["x86_64-unknown-linux-gnu"].clone(),
        );
        assert_ne!(base, digest(&renamed));
        let mut changed = texts.clone();
        changed
            .get_mut("x86_64-unknown-linux-gnu")
            .unwrap()
            .push_str("\nwindows");
        assert_ne!(base, digest(&changed));
        assert_ne!(base, digest(&BTreeMap::new()));
    }
}
