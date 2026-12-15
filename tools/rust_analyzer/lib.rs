mod aquery;
pub mod bep;
mod rust_project;
pub mod user_config;

use std::{collections::BTreeMap, convert::TryFrom, fs, process::Command};

use anyhow::{bail, Context};
use camino::{Utf8Path, Utf8PathBuf};
use rust_project::RustProject;
pub use rust_project::{
    assemble_rust_project, diagnose, format_diagnostics, AssemblyDiagnostics, DiscoverProject,
    RustAnalyzerArg,
};
use serde::{de::DeserializeOwned, Deserialize, Serialize};

pub use aquery::{consolidate_crate_specs, CrateSpec};
use user_config::UserConfig;

/// Env var carrying the editor-specific install dir. Published by
/// `discover_rust_project::self_locate_config` from `current_exe()`'s
/// dirname; consumed by `rust_project::flycheck_launcher_path` (path
/// embedded in the assembled JSON) and the sidecar writer.
pub const LAUNCHER_DIR_ENV_VAR: &str = "RULES_RUST_RA_LAUNCHER_DIR";

/// Written by discover, read by `bin/flycheck.rs`.
pub const TOOLCHAIN_INFO_SIDECAR: &str = "toolchain_info.json";

/// The directory of the analyzer server's `--output_base` inside the
/// user's own `output_base`. Kept as a shared constant so the derivation
/// and `setup.rs`'s `--clean` target can never drift out of sync.
pub const ANALYZER_OUTPUT_BASE_DIR: &str = "rules_rust_analyzer";

/// Suffix of the analyzer server's former `--output_base`, a sibling of
/// the user's. `setup --clean` still removes one left behind.
pub const LEGACY_OUTPUT_BASE_SUFFIX: &str = "_rra";

/// The `--output_base` of the analyzer server given the user's own
/// `output_base`: a directory inside it, so that the user's
/// `bazel clean --expunge` takes the analyzer's state with it and nothing
/// of the IDE's lives anywhere a user would not expect Bazel state. Both
/// servers share the `install/` extraction of the `output_user_root`.
///
/// Discovery and flycheck both run against this server, with the same
/// build settings (see [`analyzer_build_settings`]), so the user's server
/// is never locked or its analysis cache discarded by the IDE, and the
/// two share one analysis cache between them.
pub fn flycheck_output_base(outer: &Utf8Path) -> Utf8PathBuf {
    outer.join(ANALYZER_OUTPUT_BASE_DIR)
}

/// The analyzer server's former `--output_base` beside the user's.
pub fn legacy_output_base(outer: &Utf8Path) -> Utf8PathBuf {
    let mut sibling = outer.as_str().to_owned();
    sibling.push_str(LEGACY_OUTPUT_BASE_SUFFIX);
    Utf8PathBuf::from(sibling)
}

/// The build settings every command run against the analyzer server
/// carries. Discovery and flycheck pass the same set, so the server keeps
/// one analysis cache instead of discarding it whenever the two alternate.
///
/// `error_format=json` makes rustc emit machine-readable diagnostics and
/// `rustc_output_diagnostics` has the rules write them to a file flycheck
/// reads. The clippy settings join when the user enabled clippy on save.
///
/// `color_diagnostics` is each command's `--color-diagnostics` flag: the
/// editor renders ANSI, so rustc colors the `rendered` text. `setup`
/// gives the flag to both commands or to neither.
pub fn analyzer_build_settings(user: &UserConfig, color_diagnostics: bool) -> Vec<String> {
    // The apparent `@rules_rust` name, not the compile-time
    // `ASPECT_REPOSITORY`: that resolves to empty when built inside
    // rules_rust, which produces bare `--//rust/settings:...` and only
    // works when the outer bazel invocation is IN rules_rust.
    let mut settings = vec![
        "--@rules_rust//rust/settings:error_format=json".to_owned(),
        "--@rules_rust//rust/settings:rustc_output_diagnostics=true".to_owned(),
    ];
    if color_diagnostics {
        settings.push(
            "--@rules_rust//rust/settings:extra_rustc_flag=--json=diagnostic-rendered-ansi"
                .to_owned(),
        );
    }
    // The clippy aspect also reads `extra_rustc_flag`, and rustc rejects
    // `--json` with the `--color` rules_rust adds for human output.
    if user.clippy || color_diagnostics {
        settings.push("--@rules_rust//rust/settings:clippy_error_format=json".to_owned());
    }
    if user.clippy {
        settings.push("--@rules_rust//rust/settings:clippy_output_diagnostics=true".to_owned());
    }
    settings
}

/// Every field is `Option` / `default` so a newer flycheck reading
/// an older sidecar falls back to slow paths instead of failing.
#[derive(Debug, Serialize, Deserialize)]
pub struct ToolchainInfoSidecar {
    pub sysroot_src: Utf8PathBuf,
    #[serde(default)]
    pub workspace: Option<Utf8PathBuf>,
    /// The user's own Bazel `output_base`, as sidecars written before the
    /// analyzer server was shared recorded it. [`analyzer_server`] derives
    /// the analyzer's from it when `analyzer_output_base` is unset.
    #[serde(default)]
    pub output_base: Option<Utf8PathBuf>,
    /// The analyzer server's `output_base` discovery last ran against.
    #[serde(default)]
    pub analyzer_output_base: Option<Utf8PathBuf>,
    /// Saved-file → label map for flycheck's `--saved-file` mode.
    /// Missing entries fall back to `bazel query`.
    #[serde(default)]
    pub file_labels: BTreeMap<Utf8PathBuf, String>,
}

/// Passed to every `bazel build` against the analyzer server. A build
/// points the `bazel-*` symlinks of the workspace at the output base it ran
/// in; those belong to the user's own server, whose outputs they are
/// expected to show.
pub const KEEP_CONVENIENCE_SYMLINKS: &str = "--experimental_convenience_symlinks=ignore";

/// Cached `bazel info` snapshot of the analyzer server. Setup
/// pre-populates on install (one `bazel info` per setup run); discovery
/// and flycheck read it and refresh only when the cache key
/// (`output_base`) no longer matches the server they resolved — so on
/// the steady-state path, saves cost zero bazel invocations.
///
/// Shape mirrors `tools/vscode/src/lib.rs::BazelInfo` (intentionally
/// duplicated so the two tools stay decoupled), plus `execution_root`
/// which resolves the exec-root-relative paths of crate entries and of
/// BEP clippy outputs (rules_rust#4130).
pub const BAZEL_INFO_FILENAME: &str = "bazel_info.json";

#[derive(Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct BazelInfo {
    pub output_base: Utf8PathBuf,
    pub workspace: Utf8PathBuf,
    pub execution_root: Utf8PathBuf,
}

impl BazelInfo {
    /// Populate by invoking `bazel info` once against the server at
    /// `output_base` (typically the analyzer server's). Fails if
    /// `bazel info` doesn't return all three expected fields — that
    /// would leave `execution_root` unresolvable and the clippy path
    /// silently broken.
    pub fn try_new(
        bazel: &Utf8Path,
        workspace: &Utf8Path,
        output_base: &Utf8Path,
        bazel_startup_options: &[String],
        bazel_args: &[String],
    ) -> anyhow::Result<Self> {
        let mut info = bazel_info(
            bazel,
            Some(workspace),
            Some(output_base),
            bazel_startup_options,
            bazel_args,
        )
        .context("bazel info for the analyzer server cache")?;
        Ok(Self {
            output_base: info
                .remove("output_base")
                .context("`bazel info` returned no `output_base` line")?
                .into(),
            workspace: info
                .remove("workspace")
                .context("`bazel info` returned no `workspace` line")?
                .into(),
            execution_root: info
                .remove("execution_root")
                .context("`bazel info` returned no `execution_root` line")?
                .into(),
        })
    }

    /// Read the cache; missing / malformed → `None`, and so is one whose
    /// `output_base` is gone (deleted by hand, or left by an earlier
    /// release), since its `execution_root` went with it.
    pub fn load(launcher_dir: &Utf8Path) -> Option<Self> {
        let path = launcher_dir.join(BAZEL_INFO_FILENAME);
        let bytes = fs::read(&path).ok()?;
        let info: Self = serde_json::from_slice(&bytes).ok()?;
        info.output_base.is_dir().then_some(info)
    }

    /// Best-effort persist; a write failure just means the next
    /// consumer refreshes from `bazel info` again.
    pub fn save(&self, launcher_dir: &Utf8Path) {
        let path = launcher_dir.join(BAZEL_INFO_FILENAME);
        if let Ok(bytes) = serde_json::to_vec(self) {
            let _ = fs::write(&path, &bytes);
        }
    }
}

/// Read the sidecar discover wrote; missing / malformed → `None`.
pub fn load_sidecar(launcher_dir: &Utf8Path) -> Option<ToolchainInfoSidecar> {
    let bytes = fs::read(launcher_dir.join(TOOLCHAIN_INFO_SIDECAR)).ok()?;
    serde_json::from_slice(&bytes).ok()
}

/// Resolve the analyzer server discovery and flycheck run against, and
/// cache its `bazel info` in `launcher_dir`.
///
/// The `output_base` comes from the first of: `override` (a command line
/// flag), `user_config.json`, the cached `bazel_info.json`, the sidecar's
/// `analyzer_output_base`, the directory inside the sidecar's recorded user
/// `output_base`, and finally the one inside `bazel info output_base` of
/// the user's own server. Each step before the last avoids
/// touching the user's server; setup pre-populates the cache so the last
/// step runs on a fresh checkout at most once.
///
/// The server's `execution_root` is read from the cache when it was
/// recorded for the same `output_base`, else from one `bazel info` against
/// the analyzer server, which starts it. `bazel_startup_options` and
/// `bazel_args` are the caller's, passed along to every `bazel info` since
/// flags such as `--override_module` or a `--config` take part in module
/// resolution.
#[allow(clippy::too_many_arguments)]
pub fn analyzer_server(
    bazel: &Utf8Path,
    workspace: &Utf8Path,
    launcher_dir: &Utf8Path,
    user: &UserConfig,
    r#override: Option<Utf8PathBuf>,
    bazel_startup_options: &[String],
    bazel_args: &[String],
) -> anyhow::Result<BazelInfo> {
    let cached = BazelInfo::load(launcher_dir);
    let sidecar = load_sidecar(launcher_dir);
    let output_base = match r#override.or_else(|| user.output_base.clone()) {
        Some(output_base) => output_base,
        None => {
            if let Some(cached) = cached.as_ref() {
                cached.output_base.clone()
            } else if let Some(analyzer) = sidecar
                .as_ref()
                .and_then(|s| s.analyzer_output_base.clone())
            {
                analyzer
            } else if let Some(outer) = sidecar.as_ref().and_then(|s| s.output_base.as_deref()) {
                flycheck_output_base(outer)
            } else {
                let outer = bazel_info(
                    bazel,
                    Some(workspace),
                    None,
                    bazel_startup_options,
                    bazel_args,
                )
                .context("`bazel info` against the user's server, to derive the analyzer server's output base")?
                    .remove("output_base")
                    .context("`bazel info` returned no `output_base` line")?;
                flycheck_output_base(Utf8Path::new(&outer))
            }
        }
    };
    if let Some(cached) = cached {
        if cached.output_base == output_base {
            return Ok(cached);
        }
    }
    fs::create_dir_all(&output_base)
        .with_context(|| format!("creating the analyzer output_base {output_base}"))?;
    let info = BazelInfo::try_new(
        bazel,
        workspace,
        &output_base,
        bazel_startup_options,
        bazel_args,
    )?;
    info.save(launcher_dir);
    Ok(info)
}

/// The workspace root: the nearest ancestor of `start` holding a workspace
/// root file when one is given, else `$BUILD_WORKSPACE_DIRECTORY` under
/// `bazel run`, else the same search from the current directory, which is
/// the workspace folder when rust-analyzer spawns the tools.
pub fn find_workspace(start: Option<&Utf8Path>) -> anyhow::Result<Utf8PathBuf> {
    let start = match start {
        Some(start) => start.to_path_buf(),
        None => {
            if let Ok(dir) = std::env::var("BUILD_WORKSPACE_DIRECTORY") {
                return Ok(Utf8PathBuf::from(dir));
            }
            Utf8PathBuf::try_from(std::env::current_dir().context("current_dir")?)
                .context("current_dir was not valid UTF-8")?
        }
    };
    start
        .ancestors()
        .find(|dir| {
            WORKSPACE_ROOT_FILE_NAMES
                .iter()
                .any(|name| dir.join(name).exists())
        })
        .map(Utf8Path::to_path_buf)
        .with_context(|| format!("no Bazel workspace root above {start}"))
}

pub const WORKSPACE_ROOT_FILE_NAMES: &[&str] =
    &["MODULE.bazel", "REPO.bazel", "WORKSPACE.bazel", "WORKSPACE"];

pub const BUILD_FILE_NAMES: &[&str] = &["BUILD.bazel", "BUILD"];

/// Target pattern discover uses when it covers the whole workspace.
pub const ROOT_TARGET_PATTERN: &str = "//...";

/// `.exe` on every platform: Node spawn (the RA VS Code extension)
/// can't execute extensionless files on Windows without `shell: true`;
/// POSIX `execve` ignores extensions.
pub const FLYCHECK_BINARY_FILENAME: &str = "flycheck.exe";

pub const DISCOVER_BINARY_FILENAME: &str = "discover_bazel_rust_project.exe";

/// The target describing the resolved `rust_analyzer_toolchain`'s sysroot.
/// Its `RustAnalyzerToolchainInfo` comes out of the query with the crates,
/// and its output group lays the sysroot out in the output base the query
/// ran against, so the paths in the description are valid there, whatever
/// happened to the output base the tools were set up from since.
const TOOLCHAIN_TARGET: &str = "//rust/private:rust_analyzer_detect_sysroot";

/// The output groups of `rust_analyzer_aspect` and [`TOOLCHAIN_TARGET`]
/// holding what rust-analyzer loads at runtime: proc-macro dylibs, build
/// script output directories, generated sources and the sysroot. Only
/// these are built; the crate graph itself needs no build.
const ARTIFACT_OUTPUT_GROUPS: &str =
    "rust_analyzer_proc_macro_dylib,rust_analyzer_src,rust_generated_srcs,rust_analyzer_toolchain";

/// The `--starlark:file` of the discovery query: one JSON line per
/// configured target carrying a `RustAnalyzerInfo` (its `spec`, the
/// crate's `rust-project.json` entry) or a `RustAnalyzerToolchainInfo`,
/// an empty line for anything else. Provider keys are matched by suffix
/// since their prefix is the canonical repository name of `rules_rust`.
const CQUERY_FORMAT: &str = r#"
def format(target):
    ps = providers(target)
    if not ps:
        return ""
    lines = []
    for key, value in ps.items():
        if key.endswith("%RustAnalyzerInfo"):
            lines.append(json.encode({"crate": value.spec}))
        elif key.endswith("%RustAnalyzerGroupInfo"):
            # Crates an aspect compiled have no target for a query to
            # list, so the rule collecting them returns their entries. The
            # infos of a rules_rust predating the entry have none.
            specs = [getattr(info, "spec", None) for info in value.deps]
            lines.extend([json.encode({"crate": spec}) for spec in specs if spec])
        elif key.endswith("%RustAnalyzerToolchainInfo"):
            lines.append(json.encode({"toolchain": {
                "sysroot": value.sysroot,
                "sysroot_src": value.sysroot_src,
                "version": value.version,
                "target": getattr(value, "target", ""),
            }}))
    if target.label.name == "rust_analyzer_detect_sysroot" and not lines:
        # The toolchain target of a rules_rust predating this query.
        lines.append(json.encode({"outdated_rules": True}))
    return "\n".join(lines)
"#;

/// A line of the discovery query.
#[derive(Debug, Deserialize)]
enum DiscoveryEntry {
    #[serde(rename = "crate")]
    Crate(Box<CrateSpec>),
    #[serde(rename = "toolchain")]
    Toolchain(ToolchainInfo),
    /// The toolchain target described nothing: the `rules_rust` of the
    /// checkout predates the query.
    #[serde(rename = "outdated_rules")]
    OutdatedRules(bool),
}

/// `dirname(current_exe())`. Uses `current_exe` not `argv[0]` because
/// the install is a real `fs::copy` — the runfiles crate's
/// argv[0]-first policy doesn't apply post-install.
pub fn install_dir() -> anyhow::Result<Utf8PathBuf> {
    let exe = std::env::current_exe().context("locating current_exe")?;
    let parent = exe
        .parent()
        .with_context(|| format!("current_exe has no parent: {}", exe.display()))?;
    Utf8PathBuf::from_path_buf(parent.to_path_buf())
        .map_err(|p| anyhow::anyhow!("install dir is not valid UTF-8: {}", p.display()))
}

/// Generate the project for `targets`.
///
/// A loading-phase `bazel query` first picks the targets compiling Rust among
/// `targets`, so that nothing else in the patterns is ever analyzed. The
/// crate graph is then read out of the analysis phase with `bazel cquery`:
/// every crate those targets reach, in every configuration it is reached
/// in, including crates which do not compile. A `bazel build` then fetches
/// only the artifacts rust-analyzer loads at runtime, and a failure there
/// degrades a crate's analysis instead of dropping it. All run against
/// `output_base`. `bazel_args` are the user's and go to every command;
/// `build_settings` are the analyzer server's (see
/// [`analyzer_build_settings`]) and go to the commands which configure.
#[allow(clippy::too_many_arguments)]
pub fn generate_rust_project(
    bazel: &Utf8Path,
    output_base: &Utf8Path,
    workspace: &Utf8Path,
    execution_root: &Utf8Path,
    bazel_startup_options: &[String],
    bazel_args: &[String],
    build_settings: &[String],
    rules_rust_name: &str,
    targets: &[String],
) -> anyhow::Result<RustProject> {
    let configuring_args: Vec<String> = bazel_args.iter().chain(build_settings).cloned().collect();
    let labels = query_rust_targets(
        bazel,
        output_base,
        workspace,
        bazel_startup_options,
        bazel_args,
        rules_rust_name,
        targets,
    )?;
    log::info!("{} Rust targets in {:?}", labels.len(), targets);

    let query = discovery_query(rules_rust_name, &labels);
    let run = run_cquery(
        bazel,
        output_base,
        workspace,
        bazel_startup_options,
        &configuring_args,
        &query,
    )?;

    // Sorted and deduplicated: a wrapper forwarding its crate's info
    // prints the same entry twice.
    let mut lines: Vec<String> = run
        .stdout
        .lines()
        .filter(|line| !line.trim().is_empty())
        .map(str::to_owned)
        .collect();
    lines.sort();
    lines.dedup();
    if lines.is_empty() && !run.success {
        bail!(
            "bazel cquery failed and described no crates:\n{}",
            run.stderr
        );
    }
    if !run.success {
        log::warn!(
            "some targets failed to analyze; the rust-analyzer project may be \
             incomplete. Run `bazel build //...` to see the errors."
        );
    }

    let mut crate_specs = Vec::new();
    let mut toolchain: Option<ToolchainInfo> = None;
    for line in &lines {
        let entry: DiscoveryEntry =
            deserialize_with_substitution(line, output_base, workspace, execution_root)
                .with_context(|| format!("deserializing the discovery entry {line}"))?;
        match entry {
            DiscoveryEntry::Crate(spec) => crate_specs.push(*spec),
            DiscoveryEntry::Toolchain(info) => {
                if toolchain.is_none() {
                    toolchain = Some(info);
                }
            }
            DiscoveryEntry::OutdatedRules(outdated) => {
                if outdated {
                    bail!(
                        "the `rules_rust` of this checkout predates the installed rust-analyzer \
                         tools, and does not describe its crates in a way they read. Run \
                         `bazel run @rules_rust//tools/rust_analyzer:setup -- <editor>` in this \
                         checkout to install the tools matching it."
                    )
                }
            }
        }
    }
    let Some(toolchain_info) = toolchain else {
        bail!(
            "the discovery query described no rust-analyzer toolchain (`{TOOLCHAIN_TARGET}`). \
             Is a `rust_analyzer_toolchain` registered for the host platform?\n{}",
            run.stderr
        )
    };
    log::info!("discovered {} crate entries", crate_specs.len());

    let crate_specs = consolidate_crate_specs(crate_specs)?;

    // The artifacts rust-analyzer loads, and the sysroot. Built in the
    // same server the query ran against, so the analysis is already done;
    // only the actions still missing run. Runs before the cache is
    // consulted since a `bazel clean` removes the artifacts, not the cache.
    let needs_artifacts = crate_specs.iter().any(|spec| {
        spec.proc_macro_dylib_path.is_some()
            || spec.env.contains_key("OUT_DIR")
            || spec.root_module.starts_with(execution_root.as_str())
    });
    build_artifacts(
        bazel,
        output_base,
        workspace,
        bazel_startup_options,
        &configuring_args,
        rules_rust_name,
        if needs_artifacts { &labels } else { &[] },
    );

    let launcher_dir = std::env::var(LAUNCHER_DIR_ENV_VAR).unwrap_or_default();

    // Publish sysroot_src + workspace + output_base + saved-file→label
    // map to `<launcher_dir>/toolchain_info.json`. Flycheck reads this
    // to un-remap rustc's `/rustc/<sha>/library/...` diagnostic paths,
    // pick the right workspace root when rust-analyzer spawns it with
    // cwd inside a package, find the analyzer server, and skip a
    // `bazel query` when it already knows which target owns the saved
    // file. Best-effort — a write failure just means flycheck falls
    // back to the slow paths.
    if !launcher_dir.is_empty() {
        write_toolchain_info_sidecar(
            Utf8Path::new(&launcher_dir),
            &toolchain_info.sysroot_src,
            workspace,
            output_base,
            build_file_label_map(&crate_specs),
        );
    }

    let project =
        rust_project::assemble_rust_project(bazel, workspace, toolchain_info, &crate_specs)?;

    // Log warnings AND persist to disk — progress events scroll off
    // the status bar before anyone reads them.
    report_diagnostics(output_base, &crate_specs);

    Ok(project)
}

/// The last discovery's warnings, kept in the analyzer output base so
/// that `bazel clean --expunge` is the only cleanup there is.
pub const WARNINGS_LOG: &str = "rules_rust_analyzer_warnings.log";

/// Publish sysroot_src, workspace, the analyzer output_base, and the
/// saved-file→label map to `<launcher_dir>/toolchain_info.json` for
/// flycheck. Best-effort: a write failure just means flycheck falls back to
/// slow per-save paths (bazel query, cwd guess, `bazel info output_base`).
fn write_toolchain_info_sidecar(
    launcher_dir: &Utf8Path,
    sysroot_src: &Utf8Path,
    workspace: &Utf8Path,
    analyzer_output_base: &Utf8Path,
    file_labels: BTreeMap<Utf8PathBuf, String>,
) {
    let sidecar = ToolchainInfoSidecar {
        sysroot_src: sysroot_src.to_path_buf(),
        workspace: Some(workspace.to_path_buf()),
        output_base: None,
        analyzer_output_base: Some(analyzer_output_base.to_path_buf()),
        file_labels,
    };
    let path = launcher_dir.join(TOOLCHAIN_INFO_SIDECAR);
    match serde_json::to_vec(&sidecar) {
        Ok(bytes) => {
            if let Err(e) = fs::write(&path, &bytes) {
                log::warn!("toolchain_info sidecar: writing {path}: {e}");
            }
        }
        Err(e) => log::warn!("toolchain_info sidecar: serializing failed: {e}"),
    }
}

/// Map each spec's `root_module` to its label. Multi-file siblings
/// fall back to `bazel query`.
fn build_file_label_map(
    crate_specs: &std::collections::BTreeSet<CrateSpec>,
) -> BTreeMap<Utf8PathBuf, String> {
    let mut out = BTreeMap::new();
    for spec in crate_specs {
        let Some(build) = spec.build.as_ref() else {
            continue;
        };
        out.insert(Utf8PathBuf::from(&spec.root_module), build.label.clone());
    }
    out
}

fn report_diagnostics(output_base: &Utf8Path, crate_specs: &std::collections::BTreeSet<CrateSpec>) {
    let diag = rust_project::diagnose(crate_specs);
    let log_path = output_base.join(WARNINGS_LOG);
    if diag.is_empty() {
        // Absence-of-file signals "clean this round".
        let _ = fs::remove_file(&log_path);
        return;
    }
    let report = rust_project::format_diagnostics(&diag);
    for line in report.lines() {
        log::warn!("{line}");
    }
    if let Err(e) = fs::write(&log_path, &report) {
        log::warn!("could not write {log_path}: {e}");
    }
}

/// The process wrappers every rustc action runs through. A rule which
/// compiles a crate with `rules_rust` depends on one through an implicit
/// attribute, which a loading-phase query sees.
const PROCESS_WRAPPERS: [&str; 2] = [
    "//util/process_wrapper:process_wrapper",
    "//util/process_wrapper:bootstrap_process_wrapper",
];

/// The `bazel query` expression selecting the targets discovery starts
/// from among `targets`: the targets of the rules which compile a crate,
/// whatever they are called, and the targets depending on one directly.
/// The latter are the wrappers which reach their crate in a configuration
/// of their own, as `rust_wasm_bindgen` does behind its transition; a crate
/// built for wasm32 alone would otherwise be missing. Everything else a
/// pattern matches, images, Python, `genquery`s, is never analyzed.
/// Patterns starting with `-` are excluded, as on a `bazel build` command
/// line.
fn targets_query(rules_rust: &str, targets: &[String]) -> anyhow::Result<String> {
    let (negatives, positives): (Vec<&str>, Vec<&str>) = targets
        .iter()
        .map(String::as_str)
        .partition(|target| target.starts_with('-'));
    if positives.is_empty() {
        bail!("no targets to discover (got {targets:?})");
    }
    let mut pattern = positives.join(" + ");
    if !negatives.is_empty() {
        let excluded = negatives
            .iter()
            .map(|target| &target[1..])
            .collect::<Vec<_>>()
            .join(" + ");
        pattern = format!("({pattern}) - ({excluded})");
    }
    let process_wrappers = PROCESS_WRAPPERS
        .iter()
        .map(|label| format!("{rules_rust}{label}"))
        .collect::<Vec<_>>()
        .join(" ");
    // `rdeps` searches the dependencies of the patterns too, so the targets
    // which compile are narrowed back to the patterns.
    let compiling = format!("rdeps({pattern}, set({process_wrappers}), 1) intersect ({pattern})");
    Ok(format!("rdeps({pattern}, {compiling}, 1)"))
}

/// The `bazel cquery` expression describing `labels`: their transitive
/// dependencies, in every configuration, plus the toolchain target.
fn discovery_query(rules_rust: &str, labels: &[String]) -> String {
    let toolchain = format!("{rules_rust}{TOOLCHAIN_TARGET}");
    if labels.is_empty() {
        return toolchain;
    }
    format!("deps(set({})) + {toolchain}", labels.join(" "))
}

/// The targets compiling Rust among `targets`, from a loading-phase `bazel
/// query`: no target is configured, so a pattern such as `//...` costs
/// package loading only, and the targets of other rules are never analyzed
/// by the commands which follow.
fn query_rust_targets(
    bazel: &Utf8Path,
    output_base: &Utf8Path,
    workspace: &Utf8Path,
    bazel_startup_options: &[String],
    bazel_args: &[String],
    rules_rust: &str,
    targets: &[String],
) -> anyhow::Result<Vec<String>> {
    let query = targets_query(rules_rust, targets)?;
    log::info!("running bazel query for the Rust targets...");
    log::debug!("query: {query}");
    let mut command = bazel_command(bazel, Some(workspace), Some(output_base));
    command
        .args(bazel_startup_options)
        .arg("query")
        .args(bazel_args)
        // The output is captured and only shown with an error, which
        // progress lines would bury.
        .arg("--noshow_progress")
        .arg("--keep_going")
        .arg("--output=label")
        .arg("--order_output=no")
        .arg("--")
        .arg(&query);
    let run = run_bazel(command)?;
    let mut labels: Vec<String> = run
        .stdout
        .lines()
        .map(str::trim)
        .filter(|line| line.starts_with("//") || line.starts_with('@'))
        .map(str::to_owned)
        .collect();
    labels.sort();
    labels.dedup();
    if labels.is_empty() && !run.success {
        bail!("bazel query found no Rust targets:\n{}", run.stderr);
    }
    if !run.success {
        log::warn!(
            "some packages failed to load; the rust-analyzer project may be \
             incomplete. Run `bazel query //...` to see the errors."
        );
    }
    Ok(labels)
}

/// Write `labels` and the toolchain target one per line for
/// `--target_pattern_file`.
fn write_target_pattern_file(
    path: &Utf8Path,
    rules_rust: &str,
    labels: &[String],
) -> anyhow::Result<()> {
    let mut content = format!("{rules_rust}{TOOLCHAIN_TARGET}\n");
    for label in labels {
        content.push_str(label);
        content.push('\n');
    }
    fs::write(path, content).with_context(|| format!("writing the target pattern file {path}"))
}

/// Best-effort cleanup of a temporary file.
struct RemoveOnDrop(Utf8PathBuf);
impl Drop for RemoveOnDrop {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

/// Executes `bazel info` to get a map of context information.
pub fn bazel_info(
    bazel: &Utf8Path,
    workspace: Option<&Utf8Path>,
    output_base: Option<&Utf8Path>,
    bazel_startup_options: &[String],
    bazel_args: &[String],
) -> anyhow::Result<BTreeMap<String, String>> {
    let output = bazel_command(bazel, workspace, output_base)
        .args(bazel_startup_options)
        .arg("info")
        .args(bazel_args)
        .output()?;

    if !output.status.success() {
        let status = output.status;
        let stderr = String::from_utf8_lossy(&output.stderr);
        bail!("bazel info failed: ({status:?})\n{stderr}");
    }

    // Extract and parse the output.
    let info_map = String::from_utf8(output.stdout)?
        .trim()
        .split('\n')
        .filter_map(|line| line.split_once(':'))
        .map(|(k, v)| (k.to_owned(), v.trim().to_owned()))
        .collect();

    Ok(info_map)
}

/// The target pattern whole-workspace discovery starts from, unless the
/// user's `root_target_query` replaces it.
///
/// `root_target_query` replaces [`ROOT_TARGET_PATTERN`] only; package
/// patterns are kept as they are.
pub fn apply_root_target_query(pattern: &str, root_target_query: Option<&str>) -> String {
    match root_target_query.map(str::trim) {
        Some(query) if pattern == ROOT_TARGET_PATTERN && !query.is_empty() => query.to_owned(),
        _ => pattern.to_owned(),
    }
}

/// The outcome of a Bazel command. With `--keep_going` a non-`success`
/// exit isn't fatal — the caller proceeds with whatever was produced.
struct BazelRun {
    success: bool,
    stdout: String,
    stderr: String,
}

fn run_bazel(mut command: Command) -> anyhow::Result<BazelRun> {
    let output = command
        .output()
        .with_context(|| format!("invoking {:?}", command.get_program()))?;
    Ok(BazelRun {
        success: output.status.success(),
        stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
        stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
    })
}

/// Run the discovery query. Analysis only: no action executes, and a crate
/// whose own compilation would fail is described all the same.
fn run_cquery(
    bazel: &Utf8Path,
    output_base: &Utf8Path,
    workspace: &Utf8Path,
    bazel_startup_options: &[String],
    bazel_args: &[String],
    query: &str,
) -> anyhow::Result<BazelRun> {
    log::info!("running bazel cquery for the crate graph...");
    log::debug!("query: {query}");

    let format_file = Utf8PathBuf::try_from(std::env::temp_dir())
        .context("$TMPDIR was not valid UTF-8")?
        .join(format!("rules_rust_ra_format_{}.bzl", std::process::id()));
    fs::write(&format_file, CQUERY_FORMAT)
        .with_context(|| format!("writing the cquery format {format_file}"))?;
    let _cleanup = RemoveOnDrop(format_file.clone());

    // The expression names every Rust target; a file keeps it off the
    // command line, whose length Windows limits.
    let query_file = format_file.with_extension("query");
    fs::write(&query_file, query).with_context(|| format!("writing the query {query_file}"))?;
    let _query_cleanup = RemoveOnDrop(query_file.clone());

    let mut command = bazel_command(bazel, Some(workspace), Some(output_base));
    command
        .args(bazel_startup_options)
        .arg("cquery")
        .args(bazel_args)
        // The output is captured and only shown with an error, which
        // progress lines would bury.
        .arg("--noshow_progress")
        // Don't let one broken target abort discovery for the whole
        // workspace; the caller decides if the partial result is usable.
        .arg("--keep_going")
        .arg("--output=starlark")
        .arg(format!("--starlark:file={format_file}"))
        .arg(format!("--query_file={query_file}"));
    let run = run_bazel(command)?;
    if run.success {
        log::info!("bazel cquery finished");
    }
    Ok(run)
}

/// Build what rust-analyzer loads at runtime, best-effort: the sysroot of
/// the toolchain target and, when `labels` is not empty, the proc-macro
/// dylibs, build script outputs and generated sources of `labels`'
/// crates. Failures leave the affected crates without those artifacts and
/// are reported, not fatal.
#[allow(clippy::too_many_arguments)]
fn build_artifacts(
    bazel: &Utf8Path,
    output_base: &Utf8Path,
    workspace: &Utf8Path,
    bazel_startup_options: &[String],
    bazel_args: &[String],
    rules_rust: &str,
    labels: &[String],
) {
    log::info!("running bazel build for the artifacts rust-analyzer loads...");

    let Ok(temp_dir) = Utf8PathBuf::try_from(std::env::temp_dir()) else {
        log::warn!("$TMPDIR was not valid UTF-8; skipping the artifact build");
        return;
    };
    let pattern_file = temp_dir.join(format!("rules_rust_ra_targets_{}.txt", std::process::id()));
    if let Err(e) = write_target_pattern_file(&pattern_file, rules_rust, labels) {
        log::warn!("{e:#}; skipping the artifact build");
        return;
    }
    let _cleanup = RemoveOnDrop(pattern_file.clone());

    let mut command = bazel_command(bazel, Some(workspace), Some(output_base));
    command
        .args(bazel_startup_options)
        .arg("build")
        .args(bazel_args)
        .arg(KEEP_CONVENIENCE_SYMLINKS)
        // The output is captured and only shown with an error, which
        // progress lines would bury.
        .arg("--noshow_progress")
        .arg("--keep_going")
        .arg("--norun_validations")
        // The requested output groups of the top-level targets are all
        // that has to be on disk; intermediate outputs of a remote build
        // can stay remote.
        .arg("--remote_download_toplevel")
        // The labels are explicit; the ones incompatible with the host
        // platform are described in their own configurations, not built.
        .arg("--skip_incompatible_explicit_targets")
        .arg(format!(
            "--aspects={rules_rust}//rust:defs.bzl%rust_analyzer_aspect"
        ))
        .arg(format!("--output_groups={ARTIFACT_OUTPUT_GROUPS}"))
        .arg(format!("--target_pattern_file={pattern_file}"));
    match run_bazel(command) {
        Ok(run) if run.success => log::info!("bazel build finished"),
        Ok(run) => {
            let tail = run.stderr.lines().rev().take(20).collect::<Vec<_>>();
            log::warn!(
                "some artifacts failed to build; proc macros or generated code of the affected \
                 crates will not resolve. Run `bazel build //...` to see the errors.\n{}",
                tail.into_iter().rev().collect::<Vec<_>>().join("\n")
            );
        }
        Err(e) => log::warn!("could not run the artifact build: {e:#}"),
    }
}

pub fn bazel_command(
    bazel: &Utf8Path,
    workspace: Option<&Utf8Path>,
    output_base: Option<&Utf8Path>,
) -> Command {
    let mut cmd = Command::new(bazel);

    cmd
        // Switch to the workspace directory if one was provided.
        .current_dir(workspace.unwrap_or(Utf8Path::new(".")))
        .env_remove("BAZELISK_SKIP_WRAPPER")
        .env_remove("BUILD_WORKING_DIRECTORY")
        .env_remove("BUILD_WORKSPACE_DIRECTORY")
        // Set the output_base if one was provided.
        .args(output_base.map(|s| format!("--output_base={s}")));

    cmd
}

fn deserialize_with_substitution<T>(
    content: &str,
    output_base: &Utf8Path,
    workspace: &Utf8Path,
    execution_root: &Utf8Path,
) -> anyhow::Result<T>
where
    T: DeserializeOwned,
{
    let content = content
        .replace("__WORKSPACE__", workspace.as_str())
        .replace("${pwd}", execution_root.as_str())
        .replace("__EXEC_ROOT__", execution_root.as_str())
        .replace("__OUTPUT_BASE__", output_base.as_str())
        // exec_root/external contains symlinks into the output_base/external
        // but those symlinks are ephemeral. if we do not replace here, goto
        // definition can fail because those symlinks would no longer be found.
        .replace(
            &format!("{execution_root}/external/"),
            &format!("{output_base}/external/"),
        );

    serde_json::from_str(&content).context("failed to deserialize after template substitution")
}

/// `rust-analyzer` associates workspaces with buildfiles. Therefore, when it passes in a
/// source file path, we use this function to identify the buildfile the file belongs to.
fn source_file_to_buildfile(file: &Utf8Path) -> anyhow::Result<Utf8PathBuf> {
    // Skip the first element as it's always the full file path.
    file.ancestors()
        .skip(1)
        .flat_map(|dir| BUILD_FILE_NAMES.iter().map(move |build| dir.join(build)))
        .find(|p| p.exists())
        .with_context(|| format!("no buildfile found for {file}"))
}

fn buildfile_to_targets(workspace: &Utf8Path, buildfile: &Utf8Path) -> anyhow::Result<String> {
    log::info!("getting targets for buildfile: {buildfile}");

    let parent_dir = buildfile
        .strip_prefix(workspace)
        .with_context(|| format!("{buildfile} not part of workspace"))?
        .parent();

    let targets = match parent_dir {
        Some(p) if !p.as_str().is_empty() => format!("//{}:all", dir_to_bazel_package(p.as_str())),
        _ => ROOT_TARGET_PATTERN.to_string(),
    };

    Ok(targets)
}

/// Convert a workspace-relative directory path to a Bazel package
/// segment (always `/`-separated).
///
/// On Windows, `Utf8Path::strip_prefix(...).parent()` returns a path
/// with native `\` separators, which Bazel rejects with "invalid
/// package name 'foo\\bar\\baz'". This normalization makes the resulting
/// Bazel target pattern valid on both platforms.
fn dir_to_bazel_package(dir: &str) -> String {
    dir.replace('\\', "/")
}

#[derive(Debug, Deserialize)]
pub struct ToolchainInfo {
    pub sysroot: Utf8PathBuf,
    pub sysroot_src: Utf8PathBuf,
    /// The target of the host configuration, as it appears in the crates'
    /// `target`, so the host crates can be listed first. Empty when the
    /// toolchain does not state it.
    #[serde(default)]
    pub target: String,
    /// Declared rust-analyzer version (e.g. `"1.96.0"`). Empty when the
    /// toolchain rule didn't set it (user-supplied
    /// `rust_analyzer_toolchain` that omits the attribute). Consumers
    /// should treat empty as "assume oldest supported" to avoid emitting
    /// features that newer rust-analyzer versions added but older ones
    /// reject.
    #[serde(default)]
    pub version: String,
}

/// Build a workspace dir in $TMPDIR, populated with the listed
/// files. Returns the dir path; caller is responsible for cleanup
/// (use `remove_dir_all` in a `_guard`-style drop, or accept the
/// leak — TMPDIR gets cleaned eventually).
pub fn make_workspace(tag: &str, files: &[(&str, &str)]) -> Utf8PathBuf {
    let tmp = std::env::temp_dir().join(format!("setup_{tag}_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    std::fs::create_dir_all(&tmp).unwrap();
    for (name, content) in files {
        let abs_path = tmp.join(name);
        std::fs::create_dir_all(abs_path.parent().unwrap()).unwrap();
        std::fs::write(abs_path, content).unwrap();
    }
    Utf8PathBuf::try_from(tmp).unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bazel_info_cache_of_a_deleted_output_base_is_ignored() {
        let dir = Utf8PathBuf::from(std::env::var("TEST_TMPDIR").unwrap()).join("bazel_info_cache");
        let output_base = dir.join("output_base");
        fs::create_dir_all(&output_base).unwrap();
        let info = BazelInfo {
            execution_root: output_base.join("execroot/_main"),
            output_base: output_base.clone(),
            workspace: dir.join("workspace"),
        };
        info.save(&dir);
        assert_eq!(BazelInfo::load(&dir), Some(info));

        fs::remove_dir_all(&output_base).unwrap();
        assert_eq!(BazelInfo::load(&dir), None);
    }

    #[test]
    fn dir_to_bazel_package_normalizes_backslashes() {
        // Windows-shaped input (post-strip_prefix.parent()): backslashes.
        assert_eq!(dir_to_bazel_package(r"foo\bar\baz"), "foo/bar/baz");
        assert_eq!(dir_to_bazel_package(r"util\label"), "util/label");
        // POSIX-shaped input: pass through unchanged.
        assert_eq!(dir_to_bazel_package("foo/bar"), "foo/bar");
        assert_eq!(dir_to_bazel_package(""), "");
        // Mixed (defense in depth).
        assert_eq!(dir_to_bazel_package(r"a/b\c/d"), "a/b/c/d");
    }

    #[test]
    fn analyzer_output_base_is_inside_the_users() {
        // Inside the user's output base, so their `bazel clean --expunge`
        // removes it, and under the same output_user_root so the two
        // servers share `install/`.
        assert_eq!(
            flycheck_output_base(Utf8Path::new("/home/u/.cache/bazel/_bazel_u/abc123")),
            Utf8PathBuf::from("/home/u/.cache/bazel/_bazel_u/abc123/rules_rust_analyzer"),
        );
        assert_eq!(
            legacy_output_base(Utf8Path::new("/home/u/.cache/bazel/_bazel_u/abc123")),
            Utf8PathBuf::from("/home/u/.cache/bazel/_bazel_u/abc123_rra"),
        );
    }

    #[test]
    fn find_workspace_prefers_an_explicit_start() {
        // A `--workspace` flag wins over `bazel run`'s environment, so a
        // launcher started from a `bazel run` script still describes the
        // workspace it was pointed at.
        let dir = make_workspace(
            "find_workspace",
            &[("MODULE.bazel", ""), ("pkg/BUILD.bazel", "")],
        );
        std::env::set_var("BUILD_WORKSPACE_DIRECTORY", "/elsewhere");
        let found = find_workspace(Some(&dir.join("pkg"))).unwrap();
        std::env::remove_var("BUILD_WORKSPACE_DIRECTORY");
        assert_eq!(found, dir);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn root_target_query_replaces_the_whole_workspace_pattern_only() {
        let root = Some(r#"kind("rust_.* rule", //...)"#);
        assert_eq!(
            apply_root_target_query(ROOT_TARGET_PATTERN, root),
            r#"kind("rust_.* rule", //...)"#
        );
        assert_eq!(
            apply_root_target_query("//foo/bar:all", root),
            "//foo/bar:all"
        );
    }

    #[test]
    fn root_target_query_defaults_to_the_pattern() {
        assert_eq!(apply_root_target_query(ROOT_TARGET_PATTERN, None), "//...");
        assert_eq!(
            apply_root_target_query(ROOT_TARGET_PATTERN, Some("  ")),
            "//..."
        );
        assert_eq!(apply_root_target_query("//foo:all", None), "//foo:all");
    }

    #[test]
    fn root_buildfile_maps_to_root_target_pattern() {
        let workspace = Utf8Path::new("/ws");
        assert_eq!(
            buildfile_to_targets(workspace, Utf8Path::new("/ws/BUILD.bazel")).unwrap(),
            ROOT_TARGET_PATTERN
        );
        assert_eq!(
            buildfile_to_targets(workspace, Utf8Path::new("/ws/foo/BUILD.bazel")).unwrap(),
            "//foo:all"
        );
    }

    #[test]
    fn analyzer_build_settings_match_between_discovery_and_flycheck() {
        // One configuration for the analyzer server: the clippy settings
        // only join when clippy on save is on, for both commands alike.
        let plain = analyzer_build_settings(&UserConfig::default(), false);
        assert!(plain
            .iter()
            .any(|s| s == "--@rules_rust//rust/settings:error_format=json"));
        assert!(!plain.iter().any(|s| s.contains("clippy")));
        let clippy = analyzer_build_settings(
            &UserConfig {
                clippy: true,
                ..UserConfig::default()
            },
            false,
        );
        assert!(clippy
            .iter()
            .any(|s| s == "--@rules_rust//rust/settings:clippy_output_diagnostics=true"));
        // Colored diagnostics change rustc's flags, so they are part of the
        // shared set and not something flycheck adds on its own.
        let colored = analyzer_build_settings(&UserConfig::default(), true);
        assert!(colored.iter().any(|s| s
            == "--@rules_rust//rust/settings:extra_rustc_flag=--json=diagnostic-rendered-ansi"));
        assert!(colored
            .iter()
            .any(|s| s == "--@rules_rust//rust/settings:clippy_error_format=json"));
    }

    #[test]
    fn targets_query_selects_compiling_targets_and_their_direct_dependents() {
        assert_eq!(
            targets_query("@rules_rust", &["//pkg:all".to_owned()]).unwrap(),
            "rdeps(//pkg:all, rdeps(//pkg:all, set(@rules_rust//util/process_wrapper:process_wrapper @rules_rust//util/process_wrapper:bootstrap_process_wrapper), 1) intersect (//pkg:all), 1)"
        );
    }

    #[test]
    fn targets_query_excludes_negative_patterns() {
        let query = targets_query(
            "",
            &[
                "//...".to_owned(),
                "-//vendored/...".to_owned(),
                "//extra:lib".to_owned(),
            ],
        )
        .unwrap();
        assert_eq!(
            query,
            "rdeps((//... + //extra:lib) - (//vendored/...), rdeps((//... + //extra:lib) - (//vendored/...), set(//util/process_wrapper:process_wrapper //util/process_wrapper:bootstrap_process_wrapper), 1) intersect ((//... + //extra:lib) - (//vendored/...)), 1)"
        );
    }

    #[test]
    fn targets_query_needs_a_positive_pattern() {
        assert!(targets_query("", &["-//a/...".to_owned()]).is_err());
        assert!(targets_query("", &[]).is_err());
    }

    #[test]
    fn discovery_query_covers_deps_and_toolchain() {
        assert_eq!(
            discovery_query("@rules_rust", &["//pkg:a".to_owned(), "//pkg:b".to_owned()]),
            "deps(set(//pkg:a //pkg:b)) + @rules_rust//rust/private:rust_analyzer_detect_sysroot"
        );
        // Without a Rust target the toolchain is still described.
        assert_eq!(
            discovery_query("", &[]),
            "//rust/private:rust_analyzer_detect_sysroot"
        );
    }

    #[test]
    fn discovery_entry_of_an_outdated_rules_rust() {
        let entry: DiscoveryEntry = serde_json::from_str(r#"{"outdated_rules":true}"#).unwrap();
        assert!(matches!(entry, DiscoveryEntry::OutdatedRules(true)));
    }

    #[test]
    fn crate_entries_accept_fields_added_later() {
        let entry: DiscoveryEntry = serde_json::from_str(
            r#"{"crate": {"aliases": {}, "crate_id": "ID-t-lib.rs", "display_name": "lib",
                "edition": "2021", "root_module": "lib.rs", "is_workspace_member": true,
                "deps": [], "cfg": [], "env": {}, "target": "t", "crate_type": "rlib",
                "is_test": false, "added_by_a_later_release": 1}}"#,
        )
        .unwrap();
        assert!(matches!(entry, DiscoveryEntry::Crate(c) if c.display_name == "lib"));
    }

    #[test]
    fn discovery_entries_are_tagged() {
        let toolchain: DiscoveryEntry = serde_json::from_str(
            r#"{"toolchain":{"sysroot":"/s","sysroot_src":"/s/library","version":"1.99.1"}}"#,
        )
        .unwrap();
        assert!(matches!(toolchain, DiscoveryEntry::Toolchain(t) if t.version == "1.99.1"));
        let krate: DiscoveryEntry = serde_json::from_str(
            r#"{"crate":{"aliases":{},"crate_id":"ID-x86_64-unknown-linux-gnu-lib.rs","display_name":"lib","edition":"2021","root_module":"/ws/lib.rs","is_workspace_member":true,"deps":[],"proc_macro_dylib_path":null,"source":null,"cfg":["test"],"env":{},"target":"x86_64-unknown-linux-gnu","crate_type":"rlib","is_test":false,"build":null}}"#,
        )
        .unwrap();
        assert!(matches!(krate, DiscoveryEntry::Crate(c) if c.display_name == "lib"));
    }
}
