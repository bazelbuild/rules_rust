//! Convert annotated metadata into a renderable context

pub(crate) mod crate_context;
pub(crate) mod platforms;

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::Result;
use serde::{Deserialize, Serialize};

use crate::config::label_injection;
use crate::config::{
    merge_annotations, Config, CrateId, CrateNameAndVersionReq, LabelInjectionMapping,
    RenderConfig, ScopedAnnotations,
};
use crate::context::platforms::resolve_cfg_platforms;
use crate::lockfile::{Digest, Inputs};
use crate::metadata::{Annotations, Dependency};
use crate::select::Select;
use crate::utils::target_triple::TargetTriple;

pub(crate) use self::crate_context::*;

/// A struct containing information about a Cargo dependency graph in an easily to consume
/// format for rendering reproducible Bazel targets.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Context {
    /// The collective checksum of all inputs to the context
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) checksum: Option<Digest>,

    /// A fingerprint of each input to `checksum`, so a check which finds the
    /// checksum out of date can say which input changed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) inputs: Option<Inputs>,

    /// The collection of all crates that make up the dependency graph.
    // Always emitted; the rendering templates reference `context.crates` and
    // expect the key to be present.
    pub(crate) crates: BTreeMap<CrateId, CrateContext>,

    /// A subset of only crates with binary targets
    /// Derived from `crates` by [Self::for_rendering], so never written.
    #[serde(default, skip_serializing)]
    pub(crate) binary_crates: BTreeSet<CrateId>,

    /// A subset of workspace members mapping to their workspace
    /// path relative to the workspace root.
    // Always emitted; the rendering templates iterate `context.workspace_members`
    // and expect the key to be present even when empty.
    pub(crate) workspace_members: BTreeMap<CrateId, String>,

    /// A mapping of `cfg` flags to platform triples supporting the configuration.
    ///
    /// A triple which maps only to itself is implied by the platform set and is
    /// not written to the lockfile; [Self::for_rendering] restores those entries.
    /// Resolved from the crates' conditions and the platform set by
    /// [Self::for_rendering], so never written.
    #[serde(default, skip_serializing)]
    pub(crate) conditions: BTreeMap<String, BTreeSet<TargetTriple>>,

    /// A list of crates visible to any bazel module.
    // Always emitted; the rendering templates iterate `context.direct_deps`.
    pub(crate) direct_deps: BTreeSet<CrateId>,

    /// A list of crates visible to this bazel module.
    // Always emitted; the rendering templates iterate `context.direct_dev_deps`.
    pub(crate) direct_dev_deps: BTreeSet<CrateId>,

    /// A list of `[patch]` entries from the Cargo.lock file which were not used in the resolve.
    // TODO: Remove the serde(default) after this has been released for a few versions.
    // This prevents previous lockfiles (from before this field) from failing to parse with the current version of rules_rust.
    // After we've supported this (so serialised it in lockfiles) for a few versions,
    // we can remove the default fallback because existing lockfiles should have the key present.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub(crate) unused_patches: BTreeSet<cargo_lock::Dependency>,
}

impl Context {
    pub(crate) fn try_from_path<T: AsRef<Path>>(path: T) -> Result<Self> {
        let data = fs::read_to_string(path.as_ref())?;
        crate::lockfile::parse_lockfile(&data)
    }

    /// Drops what [Self::restore_derived] rebuilds, so a lockfile records only
    /// what cannot be recomputed from it: a crate's library target name
    /// follows from its targets and its SPDX identifiers from its license.
    /// `conditions` and `binary_crates` are never written at all, and
    /// [crate::lockfile::write_lockfile] leaves out each crate's name and
    /// version, which the key of its entry spells out.
    pub(crate) fn strip_derived(&mut self) {
        for krate in self.crates.values_mut() {
            krate.library_target_name = None;
            krate.license_ids.clear();
        }
    }

    /// Drops what the repositories of the crates find again when a crate is
    /// fetched, see [CrateContext::strip_fetched]. Unlike what
    /// [Self::strip_derived] drops this is not rebuilt on load: rendering
    /// refers to what the repository found.
    pub(crate) fn strip_fetched(&mut self) {
        for krate in self.crates.values_mut() {
            krate.strip_fetched();
        }
    }

    /// Rebuilds what [Self::strip_derived] dropped.
    pub(crate) fn restore_derived(&mut self) {
        for krate in self.crates.values_mut() {
            krate.restore_derived();
        }
    }

    /// Builds the context Cargo's resolution implies, independent of how it will
    /// be rendered. This is what the lockfile records; [Self::for_rendering]
    /// applies the workspace's configuration on top.
    pub(crate) fn new(
        annotations: Annotations,
        supported_platform_triples: &BTreeSet<TargetTriple>,
    ) -> anyhow::Result<Self> {
        // Build a map of crate contexts
        let crates: BTreeMap<CrateId, CrateContext> = annotations
            .metadata
            .crates
            .values()
            .map(|annotation| {
                let context = CrateContext::new(
                    annotation,
                    &annotations.metadata.packages,
                    &annotations.lockfile.crates,
                    &annotations.metadata.workspace_metadata.tree_metadata,
                )?;
                let id = CrateId::new(context.name.clone(), context.version.clone());
                Ok::<_, anyhow::Error>((id, context))
            })
            .collect::<Result<_, _>>()?;

        let binary_crates = Self::binary_crates(&crates);

        // Given a list of all conditional dependencies, build a set of platform
        // triples which satisfy the conditions.
        let conditions =
            resolve_cfg_platforms(crates.values().collect(), supported_platform_triples)?;

        // Generate a list of all workspace members
        let workspace_members = annotations
            .metadata
            .workspace_members
            .iter()
            .filter_map(|id| {
                let pkg = &annotations.metadata.packages[id];
                let package_path_id = match Self::get_package_path_id(
                    pkg,
                    &annotations.metadata.workspace_root,
                    &annotations.metadata.workspace_metadata.workspace_prefix,
                    &annotations.metadata.workspace_metadata.package_prefixes,
                ) {
                    Ok(id) => id,
                    Err(e) => return Some(Err(e)),
                };
                let crate_id = CrateId::from(pkg);

                // Crates that have repository information are not considered workspace members.
                // The assumpion is that they are "extra workspace members".
                match crates[&crate_id].repository {
                    Some(_) => None,
                    None => Some(Ok((crate_id, package_path_id))),
                }
            })
            .collect::<Result<BTreeMap<CrateId, String>>>()?;

        let add_crate_ids = |crates: &mut BTreeSet<CrateId>,
                             deps: &Select<BTreeSet<Dependency>>| {
            for dep in deps.values() {
                crates.insert(CrateId::from(
                    &annotations.metadata.packages[&dep.package_id],
                ));
            }
        };

        let mut direct_deps: BTreeSet<CrateId> = BTreeSet::new();
        let mut direct_dev_deps: BTreeSet<CrateId> = BTreeSet::new();
        for id in &annotations.metadata.workspace_members {
            let deps = &annotations.metadata.crates[id].deps;
            add_crate_ids(&mut direct_deps, &deps.normal_deps);
            add_crate_ids(&mut direct_deps, &deps.proc_macro_deps);
            add_crate_ids(&mut direct_deps, &deps.build_deps);
            add_crate_ids(&mut direct_deps, &deps.build_link_deps);
            add_crate_ids(&mut direct_deps, &deps.build_proc_macro_deps);
            add_crate_ids(&mut direct_dev_deps, &deps.normal_dev_deps);
            add_crate_ids(&mut direct_dev_deps, &deps.proc_macro_dev_deps);
        }

        let unused_patches = annotations.lockfile.unused_patches;

        Ok(Self {
            checksum: None,
            inputs: None,
            crates,
            binary_crates,
            workspace_members,
            conditions,
            direct_dev_deps: direct_dev_deps.difference(&direct_deps).cloned().collect(),
            direct_deps,
            unused_patches,
        })
    }

    /// Rewrite apparent-label prefixes in every string under this Context to
    /// their canonical form using the freshly-resolved mapping passed from
    /// Starlark via [`crate::config::Config::try_from_path`]. Done by a JSON serde
    /// round-trip — the substitution surface is wide (deps, build_script_data,
    /// build_script_env, additive_build_file_content, etc.) and a typed walk
    /// would have to be re-derived whenever new string fields are added; the
    /// round-trip naturally tracks the schema.
    ///
    /// Called just before rendering BUILD files; the Context written to the
    /// lockfile is the pre-rewrite form, so the lockfile and digest stay
    /// stable across `single_version_override` / `multiple_version_override`
    /// changes the root module makes.
    pub(crate) fn apply_label_injection_mapping(
        self,
        mapping: &LabelInjectionMapping,
    ) -> Result<Self> {
        if mapping.is_empty() {
            return Ok(self);
        }
        // The round trip through JSON is the written form, which leaves out
        // what the lockfile derives; put it back, nothing in it is a label.
        let conditions = self.conditions.clone();
        let binary_crates = self.binary_crates.clone();
        let mut value = serde_json::to_value(&self)?;
        label_injection::apply_mapping_to_value(&mut value, mapping);
        let mut context: Self = serde_json::from_value(value)?;
        context.restore_derived();
        context.conditions = conditions;
        context.binary_crates = binary_crates;
        Ok(context)
    }

    /// The crates with a binary target, excluding workspace members.
    fn binary_crates(crates: &BTreeMap<CrateId, CrateContext>) -> BTreeSet<CrateId> {
        crates
            .iter()
            .filter(|(_, ctx)| ctx.targets.iter().any(|t| matches!(t, Rule::Binary(..))))
            // Only consider remote repositories (so non-workspace members).
            .filter(|(_, ctx)| ctx.repository.is_some())
            .map(|(id, _)| id.clone())
            .collect()
    }

    /// Applies the workspace's render-time configuration: its annotations and which
    /// targets to emit. The lockfile holds the context before this is applied, so
    /// none of it requires a repin and all of it may differ between consumers of
    /// the same lockfile.
    pub(crate) fn for_rendering(mut self, config: &Config) -> Result<Self> {
        let platforms = config.supported_platform_triples.clone();

        let sources_are_present = config.rendering.are_sources_present();
        let mut crates = BTreeMap::new();
        for (id, krate) in self.crates {
            let matching: Vec<&ScopedAnnotations> = config
                .annotations
                .iter()
                .filter(|annotation| annotation.id.matches_crate(&krate.name, &krate.version))
                .collect();
            let mut annotations = merge_annotations(&matching);
            if let Some(package_metadata) = &krate.package_metadata {
                annotations.apply_defaults_from_package_metadata(package_metadata);
            }

            let krate = krate.for_rendering(
                &annotations,
                config.generate_binaries,
                config.generate_build_scripts,
                sources_are_present,
            );
            crates.insert(id, krate);
        }
        self.crates = crates;

        self.conditions = resolve_cfg_platforms(self.crates.values().collect(), &platforms)?;
        self.binary_crates = Self::binary_crates(&self.crates);

        // A crate whose binaries the hub aliases is reached from the hub even
        // when nothing depends on its library, and a binary-only package has no
        // library to depend on, so its repository must be visible to the module.
        // Which binaries are rendered is decided here, so this is too.
        self.direct_deps.extend(self.binary_crates.iter().cloned());
        self.direct_dev_deps
            .retain(|id| !self.direct_deps.contains(id));

        Ok(self)
    }

    /// The annotations which match no crate of this repository. An annotation
    /// applies to every repository of its scope without knowing what each
    /// resolves, so this is dead code only when it holds for all of them: the
    /// extension fails for an annotation matching no crate of any repository
    /// it applies to, `crates_vendor` and `crates_repository` for their one.
    pub(crate) fn unused_annotations(&self, config: &Config) -> BTreeSet<CrateNameAndVersionReq> {
        config
            .annotations
            .iter()
            .filter(|annotation| {
                !self
                    .crates
                    .values()
                    .any(|krate| annotation.id.matches_crate(&krate.name, &krate.version))
            })
            .map(|annotation| annotation.id.clone())
            .collect()
    }

    // A helper function for locating the unique path in a workspace to a workspace member
    fn get_package_path_id(
        package: &cargo_metadata::Package,
        workspace_root: &Path,
        workspace_prefix: &Option<String>,
        package_prefixes: &BTreeMap<String, String>,
    ) -> Result<String> {
        // Locate the package's manifest directory
        let manifest_dir = package
            .manifest_path
            .parent()
            .expect("Every manifest should have a parent")
            .as_std_path();

        // Compare it with the root of the workspace
        let package_path_diff = pathdiff::diff_paths(manifest_dir, workspace_root)
            .expect("Every workspace member's manifest is a child of the workspace root");

        // Ensure the package paths are adjusted in the macros according to the splicing results
        let package_path = match package_prefixes.get(package.name.as_str()) {
            // Any package prefix should be absolute and therefore always applied
            Some(prefix) => PathBuf::from(prefix).join(package_path_diff),
            // If no package prefix is present, attempt to apply the workspace prefix
            // since workspace members would not have shown up with their own label
            None => match workspace_prefix {
                Some(prefix) => PathBuf::from(prefix).join(package_path_diff),
                None => package_path_diff,
            },
        };

        // Sanitize the path for increased consistency
        let package_path_id = package_path
            .display()
            .to_string()
            .replace('\\', "/")
            .trim_matches('/')
            .to_owned();

        Ok(package_path_id)
    }

    /// Create a set of all direct dependencies of workspace member crates.
    pub(crate) fn workspace_member_deps(&self) -> BTreeSet<CrateDependency> {
        self.workspace_members
            .keys()
            .map(move |id| &self.crates[id])
            .flat_map(|ctx| {
                IntoIterator::into_iter([
                    &ctx.common_attrs.deps,
                    &ctx.common_attrs.deps_dev,
                    &ctx.common_attrs.proc_macro_deps,
                    &ctx.common_attrs.proc_macro_deps_dev,
                ])
                .flat_map(|deps| deps.values())
                .chain(
                    ctx.build_script_attrs
                        .iter()
                        .flat_map(|attrs| attrs.deps.values()),
                )
            })
            .collect()
    }

    /// Returns if there are any dependencies that have the same crate name and crate version.
    ///
    /// For example, this would return true if you have the following in your workspace:
    ///
    /// ```ignore
    /// itertools = "0.11.24"
    /// itertools_alias = { version = "0.11.24", package = "itertools" }
    /// ```
    pub(crate) fn has_duplicate_workspace_member_dep_by_version(
        &self,
        dep: &CrateDependency,
    ) -> bool {
        1 < self
            .workspace_member_deps()
            .into_iter()
            .filter(|check| check.id.name == dep.id.name && check.id.version == dep.id.version)
            .count()
    }

    /// Returns if there are any dependencies that have the same crate name and alias.
    ///
    /// For example, this would return true if you have the following in your workspace:
    ///
    /// ```ignore
    /// itertools = "0.11.24"
    /// itertools = "0.12.1"
    /// ```
    pub(crate) fn has_duplicate_workspace_member_dep_by_alias(
        &self,
        dep: &CrateDependency,
    ) -> bool {
        1 < self
            .workspace_member_deps()
            .into_iter()
            .filter(|check| check.id.name == dep.id.name && check.alias == dep.alias)
            .count()
    }

    pub(crate) fn has_duplicate_binary_crate(&self, bin: &CrateId) -> bool {
        1 < self
            .binary_crates
            .iter()
            .filter(|check| check.name == bin.name)
            .count()
    }
}

/// All information needed to render a BUILD file for a single crate.
#[derive(Debug, Serialize, Deserialize)]
pub struct SingleBuildFileRenderContext {
    /// The RenderConfig.
    pub(crate) config: Arc<RenderConfig>,

    /// See crate::config::Config.supported_platform_triples.
    pub(crate) supported_platform_triples: Arc<BTreeSet<TargetTriple>>,

    /// See Context::conditions. Resolved from the crate when left out.
    #[serde(default)]
    pub(crate) platform_conditions: Arc<BTreeMap<String, BTreeSet<TargetTriple>>>,

    /// The CrateContext for the crate being rendered.
    pub(crate) crate_context: Arc<CrateContext>,

    /// The shared repository holding each crate when crates are pooled, see
    /// [crate::pool]. Empty otherwise.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub(crate) pool_repositories: Arc<BTreeMap<CrateId, String>>,
}

#[cfg(test)]
mod test {
    use super::*;

    use camino::Utf8Path;
    use semver::Version;

    use crate::config::{
        AliasRule, AnnotationScope, Config, CrateAnnotations, CrateNameAndVersionReq,
    };
    use crate::context::crate_context::CrateContext;

    fn mock_context_common() -> Context {
        let annotations = Annotations::new(
            crate::test::metadata::common(),
            &None,
            crate::test::lockfile::common(),
            Utf8Path::new("/tmp/bazelworkspace"),
        )
        .unwrap();

        Context::new(annotations, &BTreeSet::new()).unwrap()
    }

    fn mock_context_aliases() -> Context {
        let annotations = Annotations::new(
            crate::test::metadata::alias(),
            &None,
            crate::test::lockfile::alias(),
            Utf8Path::new("/tmp/bazelworkspace"),
        )
        .unwrap();

        Context::new(annotations, &BTreeSet::new()).unwrap()
    }

    fn mock_context_workspace_build_scripts_deps() -> Context {
        let annotations = Annotations::new(
            crate::test::metadata::workspace_build_scripts_deps(),
            &None,
            crate::test::lockfile::workspace_build_scripts_deps(),
            Utf8Path::new("/tmp/bazelworkspace"),
        )
        .unwrap();

        Context::new(annotations, &BTreeSet::new())
            .unwrap()
            .for_rendering(&Config {
                generate_build_scripts: true,
                ..Config::default()
            })
            .unwrap()
    }

    #[test]
    fn workspace_member_deps_collection() {
        let context = mock_context_common();
        let workspace_member_deps = context.workspace_member_deps();

        assert_eq! {
            workspace_member_deps
                .iter()
                .map(|dep| (&dep.id, context.has_duplicate_workspace_member_dep_by_alias(dep)))
                .collect::<Vec<_>>(),
            [
                (&CrateId::new("bitflags".to_owned(), Version::new(1, 3, 2)), false),
                (&CrateId::new("cfg-if".to_owned(), Version::new(1, 0, 0)), false),
            ],
        }
    }

    #[test]
    fn workspace_member_deps_with_aliases() {
        let context = mock_context_aliases();
        let workspace_member_deps = context.workspace_member_deps();

        assert_eq! {
            workspace_member_deps
                .iter()
                .map(|dep| (&dep.id, context.has_duplicate_workspace_member_dep_by_alias(dep)))
                .collect::<Vec<_>>(),
            [
                (&CrateId::new("log".to_owned(), Version::new(0, 3, 9)), false),
                (&CrateId::new("log".to_owned(), Version::new(0, 4, 21)), false),
                (&CrateId::new("names".to_owned(), Version::parse("0.12.1-dev").unwrap()), false),
                (&CrateId::new("names".to_owned(), Version::new(0, 13, 0)), false),
                (&CrateId::new("surrealdb".to_owned(), Version::new(1, 3, 1)), false),
                (&CrateId::new("value-bag".to_owned(), Version::parse("1.0.0-alpha.7").unwrap()), false),
            ],
        }
    }

    #[test]
    fn workspace_member_deps_contains_build_script_deps() {
        let context = mock_context_workspace_build_scripts_deps();
        let workspace_member_deps = context.workspace_member_deps();

        assert_eq! {
            workspace_member_deps
                .iter()
                .map(|dep| (&dep.id, context.has_duplicate_workspace_member_dep_by_alias(dep)))
                .collect::<Vec<_>>(),
            [
                (&CrateId::new("tonic".to_owned(), Version::new(0, 4, 3)), false),
                (&CrateId::new("tonic-build".to_owned(), Version::new(0, 4, 2)), false),
            ],
        }
    }

    #[test]
    fn detect_unused_annotation() {
        let annotations = Annotations::new(
            crate::test::metadata::no_deps(),
            &None,
            crate::test::lockfile::no_deps(),
            Utf8Path::new("/tmp/bazelworkspace"),
        )
        .unwrap();
        let context = Context::new(annotations, &BTreeSet::new()).unwrap();

        // Create a config with some random annotation
        let mut config = Config::default();
        let mock_crate =
            CrateNameAndVersionReq::new("mock-crate".to_owned(), "0.1.0".parse().unwrap());
        config.annotations.push(ScopedAnnotations::module(
            mock_crate.clone(),
            CrateAnnotations::default(),
        ));

        // Rendering reports it; whether that is an error is the caller's to decide.
        let context = context.for_rendering(&config).unwrap();
        assert_eq!(
            context.unused_annotations(&config),
            BTreeSet::from([mock_crate])
        );
    }

    fn bitflags_annotation(
        scope: AnnotationScope,
        annotations: CrateAnnotations,
    ) -> ScopedAnnotations {
        ScopedAnnotations {
            id: CrateNameAndVersionReq::new("bitflags".to_owned(), "*".parse().unwrap()),
            scope,
            annotations,
        }
    }

    fn alias_rule(rule: AliasRule) -> CrateAnnotations {
        CrateAnnotations {
            alias_rule: Some(rule),
            ..CrateAnnotations::default()
        }
    }

    fn rustc_env(key: &str, value: &str) -> CrateAnnotations {
        CrateAnnotations {
            rustc_env: Some(Select::from_value(BTreeMap::from([(
                key.to_owned(),
                value.to_owned(),
            )]))),
            ..CrateAnnotations::default()
        }
    }

    fn rendered_bitflags(annotations: Vec<ScopedAnnotations>) -> Result<CrateContext> {
        let config = Config {
            annotations,
            ..Config::default()
        };
        let context = mock_context_common().for_rendering(&config)?;
        Ok(context.crates[&CrateId::new("bitflags".to_owned(), Version::new(1, 3, 2))].clone())
    }

    /// In a dependency's repository the root's annotation wins a field over
    /// the dependency's own, whose annotation naming the repository wins over
    /// its unscoped one; in the root's own repository the annotation naming it
    /// wins over the root's unscoped one. Order of arrival does not matter and
    /// lists union across scopes.
    #[test]
    fn scopes_rank_by_precedence() {
        let bitflags = rendered_bitflags(vec![
            bitflags_annotation(AnnotationScope::Module, alias_rule(AliasRule::Fastbuild)),
            bitflags_annotation(AnnotationScope::Override, alias_rule(AliasRule::Dbg)),
            bitflags_annotation(AnnotationScope::Repository, alias_rule(AliasRule::Opt)),
            bitflags_annotation(AnnotationScope::Module, rustc_env("KEY", "module")),
            bitflags_annotation(AnnotationScope::Override, rustc_env("KEY", "root")),
            bitflags_annotation(AnnotationScope::Module, rustc_env("MODULE", "module")),
        ])
        .unwrap();
        assert_eq!(bitflags.alias_rule, Some(AliasRule::Dbg));
        assert_eq!(
            bitflags.common_attrs.rustc_env,
            Select::from_value(BTreeMap::from([
                ("KEY".to_owned(), "root".to_owned()),
                ("MODULE".to_owned(), "module".to_owned()),
            ]))
        );

        let bitflags = rendered_bitflags(vec![
            bitflags_annotation(AnnotationScope::Root, alias_rule(AliasRule::Fastbuild)),
            bitflags_annotation(AnnotationScope::Repository, alias_rule(AliasRule::Opt)),
        ])
        .unwrap();
        assert_eq!(bitflags.alias_rule, Some(AliasRule::Opt));
    }

    /// An annotation matching nothing in one repository is reported for every
    /// scope, since any scope may span repositories, and never fails rendering.
    #[test]
    fn unused_annotations_are_reported_not_fatal() {
        let unmatched = |scope| ScopedAnnotations {
            id: CrateNameAndVersionReq::new("mock-crate".to_owned(), "*".parse().unwrap()),
            scope,
            annotations: alias_rule(AliasRule::Opt),
        };
        let config = Config {
            annotations: vec![
                unmatched(AnnotationScope::Override),
                unmatched(AnnotationScope::Module),
                bitflags_annotation(AnnotationScope::Root, alias_rule(AliasRule::Opt)),
            ],
            ..Config::default()
        };
        let context = mock_context_common().for_rendering(&config).unwrap();
        assert_eq!(
            context.unused_annotations(&config),
            BTreeSet::from([CrateNameAndVersionReq::new(
                "mock-crate".to_owned(),
                "*".parse().unwrap()
            )])
        );
    }

    /// The crate author's `[package.metadata.bazel]` fills in what the workspace's
    /// annotation leaves unset, and nothing more.
    #[test]
    fn defaults_from_package_metadata() {
        let crate_id = CrateId::new(
            "has_package_metadata".to_owned(),
            semver::Version::new(0, 0, 0),
        );
        let rustc_env = Select::from_value(BTreeMap::from([(
            "BAR".to_owned(),
            "bar is set".to_owned(),
        )]));

        let mut config = Config::default();
        config.annotations.push(ScopedAnnotations::module(
            CrateNameAndVersionReq::new(
                "has_package_metadata".to_owned(),
                "0.0.0".parse().unwrap(),
            ),
            CrateAnnotations {
                rustc_env: Some(rustc_env.clone()),
                ..CrateAnnotations::default()
            },
        ));

        let annotations = Annotations::new(
            crate::test::metadata::has_package_metadata(),
            &None,
            crate::test::lockfile::has_package_metadata(),
            Utf8Path::new("/tmp/bazelworkspace"),
        )
        .unwrap();
        let context = Context::new(annotations, &BTreeSet::new()).unwrap();

        // The lockfile context carries the crate's metadata, not its effects.
        assert!(context.crates[&crate_id].package_metadata.is_some());
        assert!(context.crates[&crate_id]
            .additive_build_file_content
            .is_none());

        let rendered = context.for_rendering(&config).unwrap();
        let krate = &rendered.crates[&crate_id];

        // This comes from has_package_metadata's [package.metadata.bazel].
        assert_eq!(
            krate.additive_build_file_content.as_deref(),
            Some("genrule(**kwargs)\n")
        );
        // The package metadata defines a default rustc_env containing FOO, but it
        // is superseded by the rustc_env annotation containing only BAR. These
        // dictionaries are intentionally not merged together.
        assert_eq!(krate.common_attrs.rustc_env, rustc_env);
    }

    #[test]
    fn serialization() {
        let context = mock_context_aliases();

        // A lockfile holds the context without what follows from it; loading
        // it rebuilds that, and `for_rendering` the conditions and binary crates.
        let mut written = context.clone();
        written.strip_derived();
        let json_text = serde_json::to_string(&written).unwrap();
        let mut reloaded: Context = serde_json::from_str(&json_text).unwrap();
        reloaded.restore_derived();
        let expected = Context {
            conditions: BTreeMap::new(),
            binary_crates: BTreeSet::new(),
            ..context
        };
        assert_eq!(expected, reloaded);
    }

    #[test]
    fn lockfiles_omit_derived_data() {
        let mut context = mock_context_aliases();
        context.strip_derived();
        let written = serde_json::to_value(&context).unwrap();
        assert!(!written.as_object().unwrap().contains_key("conditions"));
        assert!(!written.as_object().unwrap().contains_key("binary_crates"));
        for krate in written["crates"].as_object().unwrap().values() {
            let krate = krate.as_object().unwrap();
            assert!(!krate.contains_key("library_target_name"));
            assert!(!krate.contains_key("license_ids"));
        }
    }

    /// A registry crate's repository finds its license file and project URL
    /// again when the crate is fetched, so `strip_fetched` drops them; a crate
    /// from elsewhere keeps its license file, and its URL when its package
    /// values are not recorded.
    #[test]
    fn strip_fetched_drops_what_a_repository_finds() {
        use crate::metadata::SourceAnnotation;
        use crate::package_env::PackageEnv;

        let mut context = mock_context_aliases();
        let ids: Vec<_> = context.crates.keys().cloned().collect();
        assert!(ids.len() >= 3, "{ids:?}");
        let git = || SourceAnnotation::Git {
            remote: "https://example.com/repo.git".to_owned(),
            commitish: crate::config::Commitish::Rev("abc".to_owned()),
            shallow_since: None,
            strip_prefix: None,
            patch_args: None,
            patch_tool: None,
            patches: None,
        };
        for (index, id) in ids.iter().enumerate() {
            let krate = context.crates.get_mut(id).unwrap();
            krate.license_file = Some("LICENSE".to_owned());
            krate.package_url = Some("https://example.com".to_owned());
            match index {
                0 => {
                    krate.repository = Some(SourceAnnotation::Http {
                        url: "https://example.com/crate".to_owned(),
                        sha256: None,
                        patch_args: None,
                        patch_tool: None,
                        patches: None,
                    });
                }
                1 => {
                    krate.repository = Some(git());
                    krate.package_env = Some(PackageEnv::default());
                }
                _ => {
                    krate.repository = Some(git());
                    krate.package_env = None;
                }
            }
        }

        context.strip_fetched();
        let fields = |index: usize| {
            let krate = &context.crates[&ids[index]];
            (krate.license_file.is_some(), krate.package_url.is_some())
        };
        assert_eq!(fields(0), (false, false), "a registry crate");
        assert_eq!(fields(1), (true, false), "a git crate with recorded values");
        assert_eq!(fields(2), (true, true), "a git crate without");
    }

    /// A written lockfile names a crate once, in the key of its entry, and
    /// reads back as the context it was written from.
    #[test]
    fn lockfiles_name_crates_by_key_alone() {
        let context = mock_context_aliases();
        let (_, dir) = crate::test::test_tempdir("lockfiles_name_crates_by_key_alone");
        let path = dir.join("cargo-bazel-lock.json");
        crate::lockfile::write_lockfile(context.clone(), &path, false).unwrap();

        let written: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        let crates = written["crates"].as_object().unwrap();
        assert!(!crates.is_empty());
        for (id, krate) in crates {
            let krate = krate.as_object().unwrap();
            assert!(!krate.contains_key("name"), "{id}");
            assert!(!krate.contains_key("version"), "{id}");
        }

        // `conditions` and `binary_crates` are rebuilt when rendering.
        assert_eq!(
            Context::try_from_path(&path).unwrap().crates,
            context.crates
        );
    }

    #[test]
    fn label_injection_keeps_derived_data() {
        let context = mock_context_aliases();
        let mapping = LabelInjectionMapping::from([(
            "@@does_not_matter+".to_owned(),
            "@does_not_matter".to_owned(),
        )]);
        let rewritten = context
            .clone()
            .apply_label_injection_mapping(&mapping)
            .unwrap();
        assert_eq!(rewritten, context);
    }

    // Older cargo-bazel versions wrote every crate with the fully expanded
    // form: `Select` as `{"common": [...], "selects": {}}`, `srcs` as a full
    // `{"allow_empty": ..., "include": [...]}` object, explicit default
    // `compile_data_glob: ["**"]`, `null` license/package_url, and a
    // `common_attrs.version` copy of the parent version. New cargo-bazel
    // versions must still read those verbose lockfiles losslessly (the extra
    // fields that no longer exist in the schema are silently dropped by
    // serde's default field handling).
    #[test]
    fn deserializes_legacy_verbose_lockfile() {
        let legacy = r#"{
            "checksum": "d94d3a74aa0e73ed1c9b8bd803bb6ecaaeaf258f7c3a937d4783aaf5891b31b0",
            "crates": {
                "anyhow 1.0.69": {
                    "name": "anyhow",
                    "version": "1.0.69",
                    "package_url": null,
                    "repository": null,
                    "targets": [
                        {
                            "Library": {
                                "crate_name": "anyhow",
                                "crate_root": "src/lib.rs",
                                "srcs": {
                                    "allow_empty": false,
                                    "include": ["**/*.rs"]
                                }
                            }
                        }
                    ],
                    "library_target_name": "anyhow",
                    "common_attrs": {
                        "compile_data_glob": ["**"],
                        "crate_features": {
                            "common": ["default", "std"],
                            "selects": {}
                        },
                        "deps": {
                            "common": [],
                            "selects": {}
                        },
                        "edition": "2018",
                        "version": "1.0.69"
                    },
                    "license": null,
                    "license_ids": [],
                    "license_file": null
                }
            },
            "binary_crates": [],
            "workspace_members": {},
            "conditions": {},
            "direct_deps": [],
            "direct_dev_deps": []
        }"#;

        let ctx: Context = serde_json::from_str(legacy).expect("legacy lockfile must parse");
        let krate = ctx
            .crates
            .get(&CrateId::new("anyhow".to_owned(), Version::new(1, 0, 69)))
            .expect("anyhow crate should be present");

        assert_eq!(krate.name, "anyhow");
        assert_eq!(krate.version, Version::new(1, 0, 69));
        assert_eq!(krate.library_target_name.as_deref(), Some("anyhow"));
        assert_eq!(krate.common_attrs.edition, "2018");
        assert!(krate.common_attrs.compile_data_glob.contains("**"));
        assert_eq!(
            krate
                .common_attrs
                .crate_features
                .values()
                .into_iter()
                .collect::<BTreeSet<_>>(),
            BTreeSet::from(["default".to_owned(), "std".to_owned()]),
        );
    }
}
