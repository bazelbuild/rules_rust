//! Completion of `cargo metadata` output with the packages Cargo drops for
//! having no library target.
//!
//! A dependency on a package which only ships binaries is in `Cargo.lock`, but
//! `cargo metadata` warns that it is "missing a lib target" and leaves it, and
//! everything only it depends on, out of `packages` and `resolve`. `cargo-bazel`
//! renders such a package like any other, with its binaries as `rust_binary`
//! targets, so this module puts the dropped packages back from the sources
//! `cargo fetch` downloads for every package of the lockfile.
//!
//! Nothing of Cargo's resolution is redone here. `Cargo.lock` says which
//! package each dependency resolved to, Cargo's own matching pairs a
//! declaration with it, and Cargo's feature resolver says which optional
//! dependencies and features are enabled.

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use anyhow::{anyhow, bail, Context, Result};
use cargo_lock::Lockfile;
use cargo_metadata::Metadata;
use cargo_resolver::{
    DepKind, Dependency, InternedString, PackageId, SourceId, VersionReqMatchMode,
};
use semver::Version;
use serde_json::{json, Value};

use crate::metadata::cargo_resolver::{declarations, package_id, UnifiedResolution};
use crate::metadata::Cargo;
use crate::splicing::cargo_config::CargoConfig;
use crate::splicing::registry_index_url;
use crate::utils::sanitize_module_name;

/// `cargo metadata --locked` for the workspace of `manifest_path`, completed
/// with the binary-only packages its `Cargo.lock` holds.
///
/// With `all_features`, every feature of every workspace member is enabled, as
/// `cargo metadata --all-features` does.
pub(crate) fn locked_metadata(
    cargo: &Cargo,
    manifest_path: &Path,
    all_features: bool,
) -> Result<Metadata> {
    let mut options = vec!["--locked".to_owned()];
    if all_features {
        options.push("--all-features".to_owned());
    }
    let output = cargo
        .metadata_command_with_options(manifest_path, options)?
        .cargo_command()
        .output()
        .with_context(|| {
            format!(
                "Error spawning cargo in child process to compute metadata for manifest '{}'",
                manifest_path.display()
            )
        })?;
    if !output.status.success() {
        tracing::error!("{}", String::from_utf8_lossy(&output.stderr));
        bail!("Failed to run cargo metadata: {}", output.status);
    }
    let mut metadata: Value = serde_json::from_slice(&output.stdout)
        .context("`cargo metadata` produced output which was not valid JSON")?;

    let manifest_dir = manifest_path
        .parent()
        .expect("manifest paths always have a parent directory");
    let lockfile_path = manifest_dir.join("Cargo.lock");
    let lockfile = Lockfile::load(&lockfile_path)
        .with_context(|| format!("Failed to load lockfile '{}'", lockfile_path.display()))?;

    Completion::new(cargo, manifest_path, &lockfile, all_features)?.complete(&mut metadata)?;

    serde_json::from_value(metadata).context("Failed to parse the completed cargo metadata")
}

/// A package as `Cargo.lock` identifies it.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
struct LockKey {
    name: String,
    version: Version,
    /// `None` for a path package, which the lockfile gives no source.
    source: Option<SourceId>,
}

impl LockKey {
    fn of_lock(pkg: &cargo_lock::Package) -> Result<Self> {
        Ok(Self {
            name: pkg.name.as_str().to_owned(),
            version: pkg.version.clone(),
            source: pkg
                .source
                .as_ref()
                .map(|source| SourceId::from_url(&source.to_string()))
                .transpose()?,
        })
    }

    fn of_package(pkg: &cargo_metadata::Package) -> Result<Self> {
        Ok(Self {
            name: pkg.name.to_string(),
            version: pkg.version.clone(),
            source: pkg
                .source
                .as_ref()
                .map(|source| SourceId::from_url(&source.repr))
                .transpose()?,
        })
    }

    /// Whether `declaration` is one this package satisfies, as Cargo matches
    /// a dependency to a package.
    fn satisfies(&self, declaration: &Dependency) -> bool {
        let id = PackageId::new(
            InternedString::new(&self.name),
            self.version.clone(),
            self.source.unwrap_or_else(|| declaration.source_id()),
        );
        declaration.matches_id(id, VersionReqMatchMode::Default)
    }
}

/// A dependency of a package on a lockfile package, with the declarations it
/// resolves, which `cargo metadata` left out.
#[derive(Clone)]
struct Edge {
    /// The `id` of the package depending.
    from: String,
    to: LockKey,
    declarations: Vec<Dependency>,
}

impl Edge {
    /// The edge with only the declarations Cargo builds, if any.
    fn built(self, resolution: &UnifiedResolution, from: PackageId) -> Option<Self> {
        let declarations: Vec<Dependency> = self
            .declarations
            .into_iter()
            .filter(|declaration| resolution.builds(from, declaration))
            .collect();
        (!declarations.is_empty()).then_some(Self {
            declarations,
            ..self
        })
    }

    /// The name the dependency is used under, when renamed.
    fn rename(&self) -> Option<String> {
        self.declarations
            .iter()
            .find_map(|declaration| declaration.explicit_name_in_toml())
            .map(|rename| rename.to_string())
    }

    /// `resolve.nodes[].deps[].dep_kinds[]`, one per declaration.
    fn dep_kinds(&self) -> Vec<Value> {
        self.declarations
            .iter()
            .map(|declaration| {
                json!({
                    "kind": match declaration.kind() {
                        DepKind::Normal => Value::Null,
                        DepKind::Build => json!("build"),
                        DepKind::Development => json!("dev"),
                    },
                    "target": declaration.platform().map(ToString::to_string),
                })
            })
            .collect()
    }
}

/// Add `edges` to the resolve graph of `metadata`, and the packages they lead
/// to which it does not hold, as `package` gives them. Returns whether
/// anything was added.
fn add_edges(
    metadata: &mut Value,
    edges: &[Edge],
    package: &mut dyn FnMut(&LockKey) -> Result<Value>,
) -> Result<bool> {
    let mut ids: BTreeMap<LockKey, String> = BTreeMap::new();
    for package in &packages_of(metadata)?.packages {
        ids.insert(LockKey::of_package(package)?, package.id.repr.clone());
    }

    let mut changed = false;
    for edge in edges {
        let to_id = match ids.get(&edge.to) {
            Some(id) => id.clone(),
            None => {
                let pkg = package(&edge.to)?;
                let id = text(&pkg["id"]).to_owned();
                array_mut(metadata, "/packages")?.push(pkg);
                array_mut(metadata, "/resolve/nodes")?.push(json!({
                    "id": id,
                    "dependencies": [],
                    "deps": [],
                    "features": [],
                }));
                ids.insert(edge.to.clone(), id.clone());
                id
            }
        };
        let name = array_mut(metadata, "/packages")?
            .iter()
            .find(|pkg| pkg["id"] == to_id.as_str())
            .map(|pkg| extern_name(pkg, edge.rename().as_deref()))
            .unwrap_or_default();
        let node = array_mut(metadata, "/resolve/nodes")?
            .iter_mut()
            .find(|node| node["id"] == edge.from.as_str())
            .with_context(|| format!("No resolve node for `{}`", edge.from))?;
        let dependencies = array_mut(node, "/dependencies")?;
        if !dependencies.contains(&json!(to_id)) {
            dependencies.push(json!(to_id));
        }
        let deps = array_mut(node, "/deps")?;
        let position = match deps.iter().position(|dep| dep["pkg"] == to_id.as_str()) {
            Some(position) => position,
            None => {
                deps.push(json!({"name": name, "pkg": to_id, "dep_kinds": []}));
                deps.len() - 1
            }
        };
        let dep_kinds = array_mut(&mut deps[position], "/dep_kinds")?;
        for dep_kind in edge.dep_kinds() {
            if !dep_kinds.contains(&dep_kind) {
                dep_kinds.push(dep_kind);
                changed = true;
            }
        }
    }
    Ok(changed)
}

/// A stand-in for a lockfile package whose manifest has not been read: its
/// identity and nothing else, which is all Cargo needs to say whether a
/// dependency on it is built.
fn placeholder(key: &LockKey, locked: &cargo_lock::Package) -> Value {
    let source = locked.source.as_ref().map(ToString::to_string);
    let id = match &source {
        Some(source) => format!("{source}#{}@{}", key.name, key.version),
        None => format!("path+file:///{}#{}", key.name, key.version),
    };
    json!({
        "name": key.name,
        "version": key.version.to_string(),
        "id": id,
        "source": source,
        "dependencies": [],
        "targets": [],
        "features": {},
        "manifest_path": format!("/{}-{}/Cargo.toml", key.name, key.version),
    })
}

/// `metadata` as `cargo_metadata` reads it.
fn packages_of(metadata: &Value) -> Result<Metadata> {
    serde_json::from_value(metadata.clone()).context("Failed to parse cargo metadata")
}

/// The array at `pointer` in `value`.
fn array_mut<'v>(value: &'v mut Value, pointer: &str) -> Result<&'v mut Vec<Value>> {
    value
        .pointer_mut(pointer)
        .and_then(Value::as_array_mut)
        .with_context(|| format!("`cargo metadata` output has no `{pointer}` list"))
}

fn text(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

/// The name a dependency on `pkg` is used under in the resolve graph: its
/// library target as a module name, or the rename. A package without a
/// library target has nothing to use, so Cargo leaves the name empty, as it
/// does for artifact dependencies.
fn extern_name(pkg: &Value, rename: Option<&str>) -> String {
    let lib_target = pkg["targets"].as_array().and_then(|targets| {
        targets.iter().find(|target| {
            target["kind"].as_array().is_some_and(|kinds| {
                kinds.iter().any(|kind| {
                    matches!(
                        text(kind),
                        "lib" | "rlib" | "dylib" | "cdylib" | "staticlib" | "proc-macro"
                    )
                })
            })
        })
    });
    match (lib_target, rename) {
        (None, _) => String::new(),
        (Some(_), Some(rename)) => sanitize_module_name(rename),
        (Some(target), None) => sanitize_module_name(text(&target["name"])),
    }
}

/// Add the dropped packages, and the edges to them, to `metadata`. `recover`
/// gives the `packages[]` entry of a dropped package.
///
/// `Cargo.lock` holds every package and what each resolved its
/// dependencies to. Which of those dependencies Cargo builds is asked of
/// Cargo's feature resolver, run as `cargo metadata` runs it over the graph
/// with every candidate edge in it: an optional dependency is only reported
/// enabled along an edge of the graph. A candidate may lead to a package not
/// read yet, which a placeholder stands in for. What the resolver builds is
/// added for real, which can reach further dropped packages, so the two
/// alternate until nothing is added.
fn complete(
    locked: &BTreeMap<LockKey, &cargo_lock::Package>,
    manifest_dir: &Path,
    all_features: bool,
    metadata: &mut Value,
    recover: &mut dyn FnMut(&LockKey) -> Result<Value>,
) -> Result<()> {
    let kept: BTreeSet<LockKey> = packages_of(metadata)?
        .packages
        .iter()
        .map(LockKey::of_package)
        .collect::<Result<_>>()?;
    if locked.keys().all(|key| kept.contains(key)) {
        return Ok(());
    }

    loop {
        let known = packages_of(metadata)?;
        let mut candidates = Vec::new();
        for package in &known.packages {
            let key = LockKey::of_package(package)?;
            let Some(lock_pkg) = locked.get(&key) else {
                continue;
            };
            let is_member = known.workspace_members.contains(&package.id);
            let declared = declarations(package)?;
            for lock_dep in &lock_pkg.dependencies {
                let to = locked_dependency(locked, lock_dep)?;
                // Cargo reports the edges among the packages it kept.
                if kept.contains(&key) && kept.contains(&to) {
                    continue;
                }
                let declarations: Vec<Dependency> = declared
                    .iter()
                    .filter(|declaration| to.satisfies(declaration))
                    // Dev-dependencies count for workspace members only.
                    .filter(|declaration| is_member || declaration.kind() != DepKind::Development)
                    .cloned()
                    .collect();
                if !declarations.is_empty() {
                    candidates.push((
                        package_id(package)?,
                        Edge {
                            from: package.id.repr.clone(),
                            to,
                            declarations,
                        },
                    ));
                }
            }
        }

        let mut considered = metadata.clone();
        let edges: Vec<Edge> = candidates.iter().map(|(_, edge)| edge.clone()).collect();
        add_edges(&mut considered, &edges, &mut |key| {
            Ok(placeholder(key, locked[key]))
        })?;
        let resolution =
            UnifiedResolution::new(&packages_of(&considered)?, manifest_dir, all_features)?;

        let built: Vec<Edge> = candidates
            .into_iter()
            .filter_map(|(from, edge)| edge.built(&resolution, from))
            .collect();
        if !add_edges(metadata, &built, recover)? {
            // Nothing was added, so `resolution` is of the whole graph.
            for package in &known.packages {
                if kept.contains(&LockKey::of_package(package)?) {
                    continue;
                }
                let features = resolution.features(package_id(package)?);
                let node = array_mut(metadata, "/resolve/nodes")?
                    .iter_mut()
                    .find(|node| node["id"] == package.id.repr.as_str())
                    .with_context(|| format!("No resolve node for `{}`", package.id))?;
                node["features"] = json!(features);
            }
            return Ok(());
        }
    }
}

/// The lockfile package a dependency entry of the lockfile names.
fn locked_dependency(
    locked: &BTreeMap<LockKey, &cargo_lock::Package>,
    dep: &cargo_lock::Dependency,
) -> Result<LockKey> {
    let source = dep
        .source
        .as_ref()
        .map(|source| SourceId::from_url(&source.to_string()))
        .transpose()?;
    locked
        .keys()
        .find(|key| {
            key.name == dep.name.as_str()
                && key.version == dep.version
                && (source.is_none() || key.source == source)
        })
        .cloned()
        .with_context(|| format!("`Cargo.lock` has no package for the dependency `{dep}`"))
}

struct Completion<'a> {
    cargo: &'a Cargo,
    manifest_path: &'a Path,
    cargo_home: PathBuf,
    cargo_config: Option<CargoConfig>,
    locked: BTreeMap<LockKey, &'a cargo_lock::Package>,
    all_features: bool,
    /// Whether `cargo fetch` has been run to download missing sources.
    fetched: bool,
}

impl<'a> Completion<'a> {
    fn new(
        cargo: &'a Cargo,
        manifest_path: &'a Path,
        lockfile: &'a Lockfile,
        all_features: bool,
    ) -> Result<Self> {
        let manifest_dir = manifest_path
            .parent()
            .expect("manifest paths always have a parent directory");
        // Note that this path must match the one defined in `splicing::setup_cargo_config`
        let config_path = manifest_dir.join(".cargo").join("config.toml");
        let cargo_config = if config_path.exists() {
            Some(CargoConfig::try_from_path(&config_path)?)
        } else {
            None
        };
        Ok(Self {
            cargo,
            manifest_path,
            cargo_home: cargo.cargo_home()?,
            cargo_config,
            locked: lockfile
                .packages
                .iter()
                .map(|pkg| Ok((LockKey::of_lock(pkg)?, pkg)))
                .collect::<Result<_>>()?,
            all_features,
            fetched: false,
        })
    }

    /// Add the dropped packages, and the edges to them, to `metadata`.
    fn complete(mut self, metadata: &mut Value) -> Result<()> {
        let locked = self.locked.clone();
        let manifest_dir = self
            .manifest_path
            .parent()
            .expect("manifest paths always have a parent directory");
        complete(
            &locked,
            manifest_dir,
            self.all_features,
            metadata,
            &mut |key| self.recover(key),
        )
    }

    /// The `packages[]` entry of a dropped package, from its downloaded source.
    fn recover(&mut self, key: &LockKey) -> Result<Value> {
        let lock_pkg = self.locked[key];
        let source = lock_pkg.source.as_ref().ok_or_else(|| {
            anyhow!(
                "`cargo metadata` did not resolve the path package {} {} and it cannot be recovered",
                key.name,
                key.version
            )
        })?;
        if !source.is_registry() {
            bail!(
                "The dependency {} {} has no library target and comes from {}. Only binary-only \
                 packages from registries are supported.",
                key.name,
                key.version,
                source
            );
        }

        let index_url = registry_index_url(
            self.cargo,
            self.cargo_config.as_ref(),
            source.kind(),
            source.url().as_str(),
        )?;
        let hash_kind = if self.cargo.uses_stable_registry_hash()? {
            crates_index::HashKind::Stable
        } else {
            crates_index::HashKind::Legacy
        };
        let (index_dir, _) = crates_index::local_path_and_canonical_url_with_hash_kind(
            &index_url,
            Some(&self.cargo_home),
            &hash_kind,
        )?;
        let source_dir = self
            .cargo_home
            .join("registry")
            .join("src")
            .join(
                index_dir
                    .file_name()
                    .context("registry index directories have names")?,
            )
            .join(format!("{}-{}", key.name, key.version));

        if !source_dir.exists() && !self.fetched {
            self.fetch()?;
        }
        if !source_dir.exists() {
            bail!(
                "The source of {} {} is not at {} after `cargo fetch`",
                key.name,
                key.version,
                source_dir.display()
            );
        }

        let manifest_path = source_dir.join("Cargo.toml");
        let output = self
            .cargo
            .metadata_command_with_options(
                &manifest_path,
                vec!["--no-deps".to_owned(), "--offline".to_owned()],
            )?
            .cargo_command()
            .output()
            .with_context(|| {
                format!(
                    "Error running cargo metadata for '{}'",
                    manifest_path.display()
                )
            })?;
        if !output.status.success() {
            tracing::error!("{}", String::from_utf8_lossy(&output.stderr));
            bail!(
                "Failed to run cargo metadata for '{}': {}",
                manifest_path.display(),
                output.status
            );
        }
        let metadata: Value = serde_json::from_slice(&output.stdout)
            .context("`cargo metadata` produced output which was not valid JSON")?;
        let mut pkg = metadata["packages"]
            .as_array()
            .and_then(|packages| packages.first())
            .cloned()
            .with_context(|| {
                format!(
                    "No package in the metadata of '{}'",
                    manifest_path.display()
                )
            })?;

        // Cargo identifies the package by its registry source, so the path it
        // was read from is replaced.
        pkg["source"] = json!(source.to_string());
        pkg["id"] = json!(format!("{}#{}@{}", source, key.name, key.version));
        Ok(pkg)
    }

    /// Download the sources of every package in the lockfile.
    fn fetch(&mut self) -> Result<()> {
        self.fetched = true;
        let manifest_dir = self
            .manifest_path
            .parent()
            .expect("manifest paths always have a parent directory");
        let output = self
            .cargo
            .command()?
            .current_dir(manifest_dir)
            .arg("fetch")
            .arg("--locked")
            .arg("--manifest-path")
            .arg(self.manifest_path)
            .output()
            .context("Error running cargo to fetch crates")?;
        if !output.status.success() {
            eprintln!("{}", String::from_utf8_lossy(&output.stderr));
            bail!("Failed to fetch crates: {}", output.status);
        }
        Ok(())
    }
}

#[cfg(test)]
mod test {
    use super::*;

    #[test]
    fn extern_names_prefer_library_targets() {
        let pkg = json!({
            "name": "my-crate",
            "targets": [
                {"name": "my-crate", "kind": ["bin"]},
                {"name": "my_lib", "kind": ["lib"]},
            ],
        });
        assert_eq!(extern_name(&pkg, None), "my_lib");
        assert_eq!(extern_name(&pkg, Some("renamed-dep")), "renamed_dep");

        // Nothing links against a package without a library target.
        let bin_only = json!({
            "name": "bin-only",
            "targets": [{"name": "bin-only", "kind": ["bin"]}],
        });
        assert_eq!(extern_name(&bin_only, None), "");
        assert_eq!(extern_name(&bin_only, Some("tool")), "");
    }

    fn package(name: &str, source: Option<&str>, extra: Value) -> Value {
        let id = match source {
            Some(source) => format!("{source}#{name}@1.0.0"),
            None => format!("path+file:///ws/{name}#1.0.0"),
        };
        let mut pkg = json!({
            "name": name,
            "version": "1.0.0",
            "id": id,
            "source": source,
            "dependencies": [],
            "targets": [{
                "name": name,
                "kind": ["bin"],
                "crate_types": ["bin"],
                "src_path": format!("/ws/{name}/src/main.rs"),
            }],
            "features": {},
            "manifest_path": format!("/ws/{name}/Cargo.toml"),
        });
        for (field, value) in extra.as_object().unwrap() {
            pkg[field] = value.clone();
        }
        pkg
    }

    fn dependency(name: &str, optional: bool, features: &[&str]) -> Value {
        json!({
            "name": name,
            "source": CRATES_IO,
            "req": "^1.0.0",
            "kind": null,
            "rename": null,
            "optional": optional,
            "uses_default_features": true,
            "features": features,
            "target": null,
            "registry": null,
        })
    }

    const CRATES_IO: &str = "registry+https://github.com/rust-lang/crates.io-index";

    /// A workspace member depending on `tool`, which ships only a binary, with
    /// `features` enabled on it. `tool` always depends on `always` and on
    /// `extra` behind its `more` feature.
    fn completed(features: &[&str]) -> Value {
        let lockfile: Lockfile = format!(
            r#"
version = 4

[[package]]
name = "always"
version = "1.0.0"
source = "{CRATES_IO}"

[[package]]
name = "extra"
version = "1.0.0"
source = "{CRATES_IO}"

[[package]]
name = "root"
version = "1.0.0"
dependencies = ["tool"]

[[package]]
name = "tool"
version = "1.0.0"
source = "{CRATES_IO}"
dependencies = ["always", "extra"]
"#
        )
        .parse()
        .unwrap();
        let locked: BTreeMap<LockKey, &cargo_lock::Package> = lockfile
            .packages
            .iter()
            .map(|pkg| (LockKey::of_lock(pkg).unwrap(), pkg))
            .collect();

        let root = package(
            "root",
            None,
            json!({"dependencies": [dependency("tool", false, features)]}),
        );
        let mut metadata = json!({
            "packages": [root],
            "workspace_members": [root["id"]],
            "workspace_default_members": [root["id"]],
            "resolve": {
                "nodes": [{"id": root["id"], "dependencies": [], "deps": [], "features": []}],
                "root": root["id"],
            },
            "target_directory": "/ws/target",
            "version": 1,
            "workspace_root": "/ws",
            "metadata": null,
        });

        let mut recover = |key: &LockKey| -> Result<Value> {
            Ok(match key.name.as_str() {
                "tool" => package(
                    "tool",
                    Some(CRATES_IO),
                    json!({
                        "dependencies": [
                            dependency("always", false, &[]),
                            dependency("extra", true, &[]),
                        ],
                        "features": {
                            "more": ["dep:extra"],
                            "through": ["extra/on"],
                            "weak": ["extra?/on"],
                        },
                    }),
                ),
                name => package(name, Some(CRATES_IO), json!({"features": {"on": []}})),
            })
        };
        complete(
            &locked,
            Path::new("/ws"),
            false,
            &mut metadata,
            &mut recover,
        )
        .unwrap();
        metadata
    }

    fn node<'m>(metadata: &'m Value, name: &str) -> Option<&'m Value> {
        metadata["resolve"]["nodes"]
            .as_array()
            .unwrap()
            .iter()
            .find(|node| text(&node["id"]).contains(&format!("#{name}@")))
    }

    #[test]
    fn dropped_packages_follow_the_features_cargo_enables() {
        // Without the feature the optional dependency is not built, so its
        // package stays out although `Cargo.lock` holds it.
        let metadata = completed(&[]);
        let tool = node(&metadata, "tool").expect("`tool` is put back");
        assert_eq!(tool["features"], json!([]));
        assert_eq!(
            tool["dependencies"],
            json!([format!("{CRATES_IO}#always@1.0.0")])
        );
        assert!(node(&metadata, "always").is_some());
        assert!(node(&metadata, "extra").is_none());

        // The member enabling the feature brings the dependency in.
        let metadata = completed(&["more"]);
        let tool = node(&metadata, "tool").unwrap();
        assert_eq!(tool["features"], json!(["more"]));
        assert_eq!(
            tool["dependencies"],
            json!([
                format!("{CRATES_IO}#always@1.0.0"),
                format!("{CRATES_IO}#extra@1.0.0"),
            ])
        );
        assert!(node(&metadata, "extra").is_some());

        // So does a feature of the dependency, which enables the dependency
        // with it, unless it is asked for weakly.
        let metadata = completed(&["through"]);
        assert_eq!(
            node(&metadata, "tool").unwrap()["features"],
            json!(["through"])
        );
        assert_eq!(node(&metadata, "extra").unwrap()["features"], json!(["on"]));
        let metadata = completed(&["weak"]);
        assert_eq!(
            node(&metadata, "tool").unwrap()["features"],
            json!(["weak"])
        );
        assert!(node(&metadata, "extra").is_none());
    }

    /// A member depending on two versions of a binary-only package, one of
    /// them renamed, enables on each only the features it asks of it.
    #[test]
    fn dropped_versions_keep_their_own_features() {
        let lockfile: Lockfile = format!(
            r#"
version = 4

[[package]]
name = "root"
version = "1.0.0"
dependencies = ["tool 0.9.0", "tool 1.0.0"]

[[package]]
name = "tool"
version = "0.9.0"
source = "{CRATES_IO}"

[[package]]
name = "tool"
version = "1.0.0"
source = "{CRATES_IO}"
"#
        )
        .parse()
        .unwrap();
        let locked: BTreeMap<LockKey, &cargo_lock::Package> = lockfile
            .packages
            .iter()
            .map(|pkg| (LockKey::of_lock(pkg).unwrap(), pkg))
            .collect();

        let mut old = dependency("tool", false, &["old"]);
        old["req"] = json!("=0.9.0");
        old["rename"] = json!("old-tool");
        let mut new = dependency("tool", false, &["new"]);
        new["req"] = json!("=1.0.0");
        let root = package("root", None, json!({"dependencies": [old, new]}));
        let mut metadata = json!({
            "packages": [root],
            "workspace_members": [root["id"]],
            "workspace_default_members": [root["id"]],
            "resolve": {
                "nodes": [{"id": root["id"], "dependencies": [], "deps": [], "features": []}],
                "root": root["id"],
            },
            "target_directory": "/ws/target",
            "version": 1,
            "workspace_root": "/ws",
            "metadata": null,
        });

        let mut recover = |key: &LockKey| -> Result<Value> {
            Ok(package(
                "tool",
                Some(CRATES_IO),
                json!({
                    "version": key.version.to_string(),
                    "id": format!("{CRATES_IO}#tool@{}", key.version),
                    "features": {"old": [], "new": []},
                }),
            ))
        };
        complete(
            &locked,
            Path::new("/ws"),
            false,
            &mut metadata,
            &mut recover,
        )
        .unwrap();

        let features = |version: &str| {
            metadata["resolve"]["nodes"]
                .as_array()
                .unwrap()
                .iter()
                .find(|node| text(&node["id"]).ends_with(&format!("#tool@{version}")))
                .unwrap()["features"]
                .clone()
        };
        assert_eq!(features("0.9.0"), json!(["old"]));
        assert_eq!(features("1.0.0"), json!(["new"]));
    }
}
