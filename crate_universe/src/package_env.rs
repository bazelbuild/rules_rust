//! The `CARGO_PKG_*` environment variables Cargo derives from a package's
//! manifest.
//!
//! `rules_rust` sets `CARGO_PKG_NAME` and the `CARGO_PKG_VERSION*` family from
//! a target's own attributes. The rest come from the `[package]` table:
//! authors, description, homepage, repository, license, license file, Rust
//! version and readme. They are the same on every platform and in every
//! configuration, so nothing about them needs an action. A crate downloaded
//! from a registry has them read from its manifest when it is fetched (with
//! `crate_archive(read_manifest = True)`), see [env_file]; a crate from git
//! or a path may inherit them from a workspace its checkout does not hold, so
//! the lockfile records them, see [PackageEnv::from_package].
//!
//! The same split holds for where a crate's license text is, see
//! [license_file_bzl]: a registry crate's repository looks when it is
//! fetched (with `crate_archive(read_manifest = True)`), and the lockfile
//! says it for the others.

use std::path::Path;

use anyhow::{anyhow, bail, Context, Result};
use cargo_util_schemas::manifest::{InheritableField, StringOrBool, TomlPackage};
use serde::{Deserialize, Serialize};

use crate::context::crate_context::locate_license_file_in;

/// The manifest values behind the variables, apart from the license, which a
/// crate's context carries already.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct PackageEnv {
    /// `package.authors`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) authors: Vec<String>,

    /// `package.description`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) description: Option<String>,

    /// `package.homepage`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) homepage: Option<String>,

    /// `package.license-file`, as the manifest writes it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) license_file: Option<String>,

    /// `package.readme`, as a path; a manifest's `true` is `README.md`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) readme: Option<String>,

    /// `package.repository`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) repository: Option<String>,

    /// `package.rust-version`, as the manifest writes it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) rust_version: Option<String>,
}

impl PackageEnv {
    /// The values `cargo metadata` reports for a package, with whatever the
    /// manifest inherits from its workspace already resolved.
    pub(crate) fn from_package(package: &cargo_metadata::Package) -> Self {
        Self {
            authors: package.authors.clone(),
            description: package.description.clone(),
            homepage: package.homepage.clone(),
            license_file: package.license_file.as_ref().map(ToString::to_string),
            readme: package.readme.as_ref().map(ToString::to_string),
            repository: package.repository.clone(),
            rust_version: package.rust_version.as_ref().map(|version| {
                // `cargo metadata` prints the version as the manifest has it,
                // `1.63` say, and `cargo_metadata` reads that as `1.63.0`.
                // What the manifest wrote is not kept, so the form nearly
                // every manifest uses is assumed.
                if version.patch == 0 && version.pre.is_empty() {
                    format!("{}.{}", version.major, version.minor)
                } else {
                    version.to_string()
                }
            }),
        }
    }

    /// The values of a manifest which defines all of them itself.
    fn from_manifest(package: &TomlPackage) -> Result<Self> {
        Ok(Self {
            authors: own("authors", package.authors.as_ref())?
                .cloned()
                .unwrap_or_default(),
            description: own("description", package.description.as_ref())?.cloned(),
            homepage: own("homepage", package.homepage.as_ref())?.cloned(),
            license_file: own("license-file", package.license_file.as_ref())?.cloned(),
            readme: match own("readme", package.readme.as_ref())? {
                Some(StringOrBool::String(path)) => Some(path.clone()),
                Some(StringOrBool::Bool(true)) => Some("README.md".to_owned()),
                Some(StringOrBool::Bool(false)) | None => None,
            },
            repository: own("repository", package.repository.as_ref())?.cloned(),
            rust_version: own("rust-version", package.rust_version.as_ref())?
                .map(ToString::to_string),
        })
    }

    /// The variables and their values, in the order `cargo_toml_env_vars`
    /// writes them. Every variable is set, to the empty string when the
    /// manifest has no value for it, as Cargo does.
    pub(crate) fn variables(&self, license: Option<&str>) -> [(&'static str, String); 8] {
        let text = |value: &Option<String>| value.clone().unwrap_or_default();
        [
            ("CARGO_PKG_AUTHORS", self.authors.join(":")),
            ("CARGO_PKG_DESCRIPTION", text(&self.description)),
            ("CARGO_PKG_HOMEPAGE", text(&self.homepage)),
            ("CARGO_PKG_REPOSITORY", text(&self.repository)),
            ("CARGO_PKG_LICENSE", license.unwrap_or_default().to_owned()),
            ("CARGO_PKG_LICENSE_FILE", text(&self.license_file)),
            ("CARGO_PKG_RUST_VERSION", text(&self.rust_version)),
            ("CARGO_PKG_README", text(&self.readme)),
        ]
    }
}

/// The value of a field the manifest defines itself. One inherited from a
/// workspace is an error: the workspace's manifest is not at hand.
fn own<'a, T>(key: &str, field: Option<&'a InheritableField<T>>) -> Result<Option<&'a T>> {
    match field {
        None => Ok(None),
        Some(InheritableField::Value(value)) => Ok(Some(value)),
        Some(InheritableField::Inherit(_)) => bail!(
            "`package.{key}` is inherited from a workspace, whose manifest is not part of the \
             crate. Manifests published to a registry define every value themselves."
        ),
    }
}

/// The text of an env file with every `CARGO_PKG_*` variable Cargo derives
/// from the manifest `content`: the same lines, in the same order, as the
/// `cargo_toml_env_vars` rule extracts in an action.
///
/// Only the `[package]` table is read, so a manifest whose other tables a
/// newer Cargo would reject still yields its variables.
pub(crate) fn env_file(content: &str) -> Result<String> {
    let package = package_table(content)?;

    let (name, version, license, env) = match &package {
        Some(package) => (
            package.name.as_ref().map(|name| name.to_string()),
            own("version", package.version.as_ref())?.cloned(),
            own("license", package.license.as_ref())?.cloned(),
            PackageEnv::from_manifest(package)?,
        ),
        None => (None, None, None, PackageEnv::default()),
    };
    let version = match version {
        Some(version) => version,
        None => semver::Version::parse("0.0.0").map_err(|e| anyhow!(e))?,
    };

    let mut out = String::new();
    let mut line = |key: &str, value: &str| {
        out.push_str(&env_line(key, value));
        out.push('\n');
    };
    line("CARGO_PKG_VERSION", &version.to_string());
    line("CARGO_PKG_VERSION_MAJOR", &version.major.to_string());
    line("CARGO_PKG_VERSION_MINOR", &version.minor.to_string());
    line("CARGO_PKG_VERSION_PATCH", &version.patch.to_string());
    line("CARGO_PKG_VERSION_PRE", version.pre.as_str());
    line("CARGO_PKG_NAME", name.as_deref().unwrap_or_default());
    for (key, value) in env.variables(license.as_deref()) {
        line(key, &value);
    }
    Ok(out)
}

/// The `[package]` table of a manifest, or `None` for a manifest without one.
fn package_table(content: &str) -> Result<Option<TomlPackage>> {
    let manifest: toml::Table = toml::from_str(content).context("The manifest is not TOML")?;
    // `[project]` is the name Cargo first gave the table.
    ["package", "project"]
        .into_iter()
        .find_map(|table| manifest.get(table))
        .map(|table| {
            table
                .clone()
                .try_into::<TomlPackage>()
                .context("The `[package]` table is not one Cargo reads")
        })
        .transpose()
}

/// The text of a `.bzl` file whose `LICENSE_FILE` is the label, within the
/// crate's own package, of the crate's license text: the file the manifest
/// `content` names, else the first license file found in `package_root`. It is
/// `None` for a crate with neither, or whose file lies outside the crate.
///
/// A generated BUILD file loads it for the `text` of the crate's `license`
/// target, in place of a name the lockfile would have to record.
pub(crate) fn license_file_bzl(content: &str, package_root: &Path) -> Result<String> {
    let named = match package_table(content)? {
        Some(package) => own("license-file", package.license_file.as_ref())?.cloned(),
        None => None,
    };
    let label = locate_license_file_in(named.as_deref(), package_root)
        .and_then(|file| license_text_label(Some(&file)));
    let value = match label {
        Some(label) => serde_starlark::to_string(&label)
            .context("The license file's name is not a Starlark string")?
            .trim_end()
            .to_owned(),
        None => "None".to_owned(),
    };
    Ok(format!(
        "\"\"\"The license text of this crate, located when the crate was fetched.\"\"\"\n\nLICENSE_FILE = {value}\n"
    ))
}

/// The label of a crate's license text within its own package, when the file
/// lies inside the package. Anything else cannot be a label there and is
/// left out.
pub(crate) fn license_text_label(license_file: Option<&str>) -> Option<String> {
    let file = license_file?;
    let path = Path::new(file);
    let inside = !path.is_absolute()
        && path
            .components()
            .all(|component| matches!(component, std::path::Component::Normal(_)));
    inside.then(|| file.to_owned())
}

/// One `KEY=VALUE` entry of an env file as `process_wrapper` reads it.
///
/// A line break in the value is written as a backslash before the newline.
/// The reader takes an odd number of trailing backslashes for that, so the
/// backslashes a line of the value really ends with are doubled.
fn env_line(key: &str, value: &str) -> String {
    let mut out = format!("{key}=");
    let mut lines = value.split('\n').peekable();
    while let Some(line) = lines.next() {
        let trailing = line.chars().rev().take_while(|c| *c == '\\').count();
        out.push_str(line);
        out.push_str(&"\\".repeat(trailing));
        if lines.peek().is_some() {
            out.push_str("\\\n");
        }
    }
    out
}

#[cfg(test)]
mod test {
    use super::*;

    #[test]
    fn env_file_of_a_published_manifest() {
        let content = indoc::indoc! {r#"
            [package]
            edition = "2021"
            rust-version = "1.63"
            name = "example"
            version = "1.2.3-rc.1+build.7"
            authors = ["A <a@example.com>", "B"]
            description = """
            Two
            lines \\"""
            homepage = "https://example.com"
            readme = "README.md"
            license = "MIT OR Apache-2.0"
            repository = "https://example.com/repo"

            [dependencies.serde]
            version = "1"
        "#};
        assert_eq!(
            env_file(content).unwrap(),
            indoc::indoc! {r#"
                CARGO_PKG_VERSION=1.2.3-rc.1+build.7
                CARGO_PKG_VERSION_MAJOR=1
                CARGO_PKG_VERSION_MINOR=2
                CARGO_PKG_VERSION_PATCH=3
                CARGO_PKG_VERSION_PRE=rc.1
                CARGO_PKG_NAME=example
                CARGO_PKG_AUTHORS=A <a@example.com>:B
                CARGO_PKG_DESCRIPTION=Two\
                lines \\
                CARGO_PKG_HOMEPAGE=https://example.com
                CARGO_PKG_REPOSITORY=https://example.com/repo
                CARGO_PKG_LICENSE=MIT OR Apache-2.0
                CARGO_PKG_LICENSE_FILE=
                CARGO_PKG_RUST_VERSION=1.63
                CARGO_PKG_README=README.md
            "#}
        );
    }

    #[test]
    fn env_file_readme_forms() {
        let readme = |manifest: &str| {
            env_file(manifest)
                .unwrap()
                .lines()
                .find_map(|line| line.strip_prefix("CARGO_PKG_README=").map(str::to_owned))
                .unwrap()
        };
        let package = "[package]\nname = \"a\"\nversion = \"0.1.0\"\n";
        assert_eq!(readme(package), "");
        assert_eq!(readme(&format!("{package}readme = true\n")), "README.md");
        assert_eq!(readme(&format!("{package}readme = false\n")), "");
        assert_eq!(
            readme(&format!("{package}readme = \"docs/R.md\"\n")),
            "docs/R.md"
        );
    }

    #[test]
    fn env_file_without_a_package() {
        let env = env_file("[workspace]\nmembers = []\n").unwrap();
        assert!(env.starts_with("CARGO_PKG_VERSION=0.0.0\n"), "{env}");
        assert!(env.contains("CARGO_PKG_NAME=\n"), "{env}");
        assert_eq!(env.lines().count(), 14);
    }

    #[test]
    fn env_file_reads_only_the_package_table() {
        // A dependency table Cargo's schema rejects does not matter here.
        let env =
            env_file("[project]\nname = \"old\"\nversion = \"0.1.0\"\n[dependencies]\nfoo = 7\n")
                .unwrap();
        assert!(env.contains("CARGO_PKG_NAME=old\n"), "{env}");
    }

    #[test]
    fn inherited_values_are_an_error() {
        let err = env_file(
            "[package]\nname = \"a\"\nversion = \"0.1.0\"\ndescription.workspace = true\n",
        )
        .unwrap_err();
        assert!(
            format!("{err:#}").contains("package.description"),
            "{err:#}"
        );
    }

    #[test]
    fn license_file_named_by_the_manifest_or_found_beside_it() {
        let (_, dir) = crate::test::test_tempdir("license_file_bzl");
        let package = "[package]\nname = \"a\"\nversion = \"0.1.0\"\n";
        let value = |manifest: &str| {
            license_file_bzl(manifest, &dir)
                .unwrap()
                .lines()
                .find_map(|line| line.strip_prefix("LICENSE_FILE = ").map(str::to_owned))
                .unwrap()
        };

        // Nothing named and nothing to find.
        assert_eq!(value(package), "None");

        // The first `LICENSE*` file, the one a lockfile would record.
        std::fs::write(dir.join("LICENSE-MIT"), "").unwrap();
        std::fs::write(dir.join("LICENSE-APACHE"), "").unwrap();
        assert_eq!(value(package), "\"LICENSE-APACHE\"");

        // The manifest's own choice wins, and one outside the crate is no label.
        assert_eq!(
            value(&format!("{package}license-file = \"docs/COPYING\"\n")),
            "\"docs/COPYING\""
        );
        assert_eq!(
            value(&format!("{package}license-file = \"../LICENSE\"\n")),
            "None"
        );

        let bzl = license_file_bzl(package, &dir).unwrap();
        assert!(bzl.starts_with("\"\"\""), "{bzl}");
    }

    #[test]
    fn variables_default_to_empty() {
        let variables = PackageEnv::default().variables(None);
        assert_eq!(variables.len(), 8);
        assert!(variables.iter().all(|(_, value)| value.is_empty()));
        assert_eq!(variables[0].0, "CARGO_PKG_AUTHORS");
    }
}
