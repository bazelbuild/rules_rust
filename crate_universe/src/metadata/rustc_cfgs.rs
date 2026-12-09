//! `rustc --print=cfg`, which `cfg(...)` dependencies are evaluated
//! against. For a given target the output is a function of the rustc
//! version alone, so every host resolves the same lockfile.

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::thread;

use anyhow::{bail, Context, Result};

/// `rustc --print=cfg` of each triple as one text, the lines sorted.
///
/// Each triple is one rustc process and the processes run at the same time,
/// which matters where spawning one is slow.
pub(crate) fn print_cfgs<'a>(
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
