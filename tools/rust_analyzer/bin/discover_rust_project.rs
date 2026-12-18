//! Binary used for automatic Rust workspace discovery by `rust-analyzer`.
//! See [rust-analyzer documentation][rd] for a thorough description of this interface.
//! [rd]: <https://rust-analyzer.github.io/book/configuration.html#workspace.discoverConfig>.

use std::{
    env,
    fs::{self, File},
    io::{self, Read, Seek, SeekFrom, Write},
    time::Duration,
};

use anyhow::Context;
use camino::{Utf8Path, Utf8PathBuf};
use clap::Parser;
use env_logger::{fmt::Formatter, Target, WriteStyle};
use gen_rust_project_lib::{
    analyzer_build_settings, analyzer_server, apply_root_target_query, find_workspace,
    generate_rust_project, install_dir, user_config, DiscoverProject, RustAnalyzerArg,
    BUILD_FILE_NAMES, LAUNCHER_DIR_ENV_VAR, WORKSPACE_ROOT_FILE_NAMES,
};
use log::{LevelFilter, Record};

/// Looks within the current directory for a file that marks a bazel workspace.
///
/// # Errors
///
/// Returns an error if no file from [`WORKSPACE_ROOT_FILE_NAMES`] is found.
fn find_workspace_root_file(workspace: &Utf8Path) -> anyhow::Result<Utf8PathBuf> {
    BUILD_FILE_NAMES
        .iter()
        .chain(WORKSPACE_ROOT_FILE_NAMES)
        .map(|file| workspace.join(file))
        .find(|p| p.exists())
        .with_context(|| format!("no root file found for bazel workspace {workspace}"))
}

/// How long the packages of a rust-analyzer process are remembered.
const SESSION_LIFETIME: Duration = Duration::from_secs(7 * 24 * 60 * 60);

/// The build files this rust-analyzer process has asked about, `buildfile`
/// included, without the ones deleted since.
///
/// The list lives in the analyzer's output base under the id of the calling
/// process, and the returned file holds its lock: rust-analyzer runs one
/// discovery per opened file at the same time, and the last reply to arrive
/// has to be the one that knows every package.
fn session_buildfiles(
    output_base: &Utf8Path,
    buildfile: &Utf8Path,
) -> anyhow::Result<(File, Vec<Utf8PathBuf>)> {
    const PREFIX: &str = "rust_analyzer_session.";
    for entry in fs::read_dir(output_base)?.flatten() {
        let expired = entry
            .metadata()
            .and_then(|m| m.modified())
            .is_ok_and(|modified| modified.elapsed().is_ok_and(|age| age > SESSION_LIFETIME));
        if expired && entry.file_name().to_string_lossy().starts_with(PREFIX) {
            let _ = fs::remove_file(entry.path());
        }
    }

    #[cfg(unix)]
    let session = std::os::unix::process::parent_id();
    #[cfg(not(unix))]
    let session = 0;

    let path = output_base.join(format!("{PREFIX}{session}"));
    let mut file = File::options()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&path)
        .with_context(|| format!("opening {path}"))?;
    // TODO: Use `File::lock` once the oldest supported Rust release is
    // 1.89.0, and drop the `fs4` dependency.
    fs4::FileExt::lock(&file).with_context(|| format!("locking {path}"))?;

    let mut content = String::new();
    file.read_to_string(&mut content)?;
    let mut buildfiles: Vec<Utf8PathBuf> = content
        .lines()
        .map(Utf8PathBuf::from)
        .chain([buildfile.to_owned()])
        .filter(|buildfile| buildfile.exists())
        .collect();
    buildfiles.sort();
    buildfiles.dedup();

    file.set_len(0)?;
    file.seek(SeekFrom::Start(0))?;
    for buildfile in &buildfiles {
        writeln!(file, "{buildfile}")?;
    }

    Ok((file, buildfiles))
}

fn project_discovery() -> anyhow::Result<DiscoverProject<'static>> {
    let ConfigParser {
        workspace,
        bazel,
        bazel_startup_options,
        bazel_args,
        output_base,
        color_diagnostics,
        rust_analyzer_argument,
    } = ConfigParser::parse();

    let workspace = find_workspace(workspace.as_deref())?;

    // Per-user toggles live in `<launcher_dir>/user_config.json` so
    // the rendered `discoverConfig.command` stays identical for every
    // developer.
    let launcher_dir = install_dir()?;
    let user = user_config::load(&launcher_dir);
    log::info!(
        "user config: per_package_workspaces={} clippy={} root_target_query={:?}",
        user.per_package_workspaces,
        user.clippy,
        user.root_target_query
    );

    // Discovery runs against the analyzer's own Bazel server, with the
    // build settings flycheck uses, so the user's server is neither
    // locked nor its analysis cache discarded, and the two IDE commands
    // share one analysis cache.
    let server = analyzer_server(
        &bazel,
        &workspace,
        &launcher_dir,
        &user,
        output_base,
        &bazel_startup_options,
        &bazel_args,
    )?;
    let build_settings = analyzer_build_settings(&user, color_diagnostics);
    log::info!("analyzer server: {}", server.output_base);

    log::info!("got rust-analyzer argument: {rust_analyzer_argument:?}");

    // Whole-workspace mode ignores the RA-provided arg — the `{arg}`
    // template stays in the command for shape-parity with the
    // per-package case.
    let ra_arg = if user.per_package_workspaces {
        match rust_analyzer_argument {
            Some(ra_arg) => ra_arg,
            None => RustAnalyzerArg::Buildfile(find_workspace_root_file(&workspace)?),
        }
    } else {
        RustAnalyzerArg::Buildfile(find_workspace_root_file(&workspace)?)
    };

    // `ASPECT_REPOSITORY` is empty when discover was built inside
    // rules_rust itself — that produces `//rust:defs.bzl`, only valid
    // when the outer bazel invocation is IN rules_rust. Fall back to
    // the apparent `@rules_rust` name so a discover binary shipped to
    // a downstream workspace still resolves the aspect.
    let rules_rust_name = match env!("ASPECT_REPOSITORY") {
        "" => "@rules_rust",
        other => other,
    };

    log::info!("resolved rust-analyzer argument: {ra_arg:?}");

    let (per_call_buildfile, targets) = ra_arg.into_target_details(&workspace)?;

    // rust-analyzer keys discovered projects by build file: a reply
    // for a known one replaces that project, a new one adds a project
    // with its own proc-macro server. Every reply therefore names the
    // workspace root and describes every package opened so far, which
    // keeps one consistent project however many packages are open.
    let buildfile = find_workspace_root_file(&workspace)?;
    let (_session, targets) = if user.per_package_workspaces {
        let (session, buildfiles) = session_buildfiles(&server.output_base, &per_call_buildfile)?;
        let targets = buildfiles
            .into_iter()
            .map(|buildfile| RustAnalyzerArg::Buildfile(buildfile).into_target_details(&workspace))
            .map(|details| details.map(|(_, targets)| targets))
            .collect::<anyhow::Result<Vec<_>>>()?;
        (Some(session), targets)
    } else {
        (None, vec![targets])
    };
    log::debug!("reporting {buildfile} for {targets:?} (asked about {per_call_buildfile})");

    let targets: Vec<String> = targets
        .iter()
        .map(|targets| apply_root_target_query(targets, user.root_target_query.as_deref()))
        .collect();

    let project = generate_rust_project(
        &bazel,
        &server.output_base,
        &workspace,
        &server.execution_root,
        &bazel_startup_options,
        &bazel_args,
        &build_settings,
        rules_rust_name,
        &targets,
    )?;

    Ok(DiscoverProject::Finished { buildfile, project })
}

#[allow(clippy::writeln_empty_string)]
fn write_discovery<W>(mut writer: W, discovery: DiscoverProject) -> std::io::Result<()>
where
    W: Write,
{
    serde_json::to_writer(&mut writer, &discovery)?;
    // `rust-analyzer` reads messages line by line, so we must add a newline after each
    writeln!(writer, "")
}

/// Publish per-install state via env vars the library reads.
/// `dirname(current_exe())` is the launcher dir (setup copies this
/// binary into it). Pre-set values win so users and tests can override.
fn self_locate_config() -> anyhow::Result<()> {
    let launcher_dir = gen_rust_project_lib::install_dir()?;
    if env::var_os(LAUNCHER_DIR_ENV_VAR).is_none() {
        env::set_var(LAUNCHER_DIR_ENV_VAR, launcher_dir.as_str());
    }
    Ok(())
}

fn main() -> anyhow::Result<()> {
    self_locate_config()?;

    let log_format_fn = |fmt: &mut Formatter, rec: &Record| {
        let message = rec.args();
        let discovery = DiscoverProject::Progress { message };
        write_discovery(fmt, discovery)
    };

    // Treat logs as progress messages.
    env_logger::Builder::from_default_env()
        // Never write color/styling info
        .write_style(WriteStyle::Never)
        // Format logs as progress messages
        .format(log_format_fn)
        // `rust-analyzer` reads the stdout
        .filter_level(LevelFilter::Debug)
        .target(Target::Stdout)
        .init();

    let discovery = match project_discovery() {
        Ok(discovery) => discovery,
        Err(error) => DiscoverProject::Error {
            error: error.to_string(),
            source: error.source().as_ref().map(ToString::to_string),
        },
    };

    write_discovery(io::stdout(), discovery)?;
    Ok(())
}

#[derive(Debug, Parser)]
struct ConfigParser {
    /// The path to the Bazel workspace directory. If not specified, the
    /// nearest workspace root above the current directory is used.
    #[clap(long, env = "BUILD_WORKSPACE_DIRECTORY")]
    workspace: Option<Utf8PathBuf>,

    /// The path to a Bazel binary.
    #[clap(long, default_value = "bazel")]
    bazel: Utf8PathBuf,

    /// Startup options to pass to `bazel` invocations.
    /// See the [Command-Line Reference](<https://bazel.build/reference/command-line-reference>)
    /// for more details.
    #[clap(long = "bazel_startup_option")]
    bazel_startup_options: Vec<String>,

    /// Arguments to pass to `bazel` invocations.
    /// See the [Command-Line Reference](<https://bazel.build/reference/command-line-reference>)
    /// for more details.
    #[clap(long = "bazel_arg")]
    bazel_args: Vec<String>,

    /// The `--output_base` of the analyzer server to run against. Defaults
    /// to the one in `user_config.json`, else the `rules_rust_analyzer`
    /// directory inside the user's own `output_base`.
    #[clap(long)]
    output_base: Option<Utf8PathBuf>,

    /// Flycheck is run with `--color-diagnostics`. That changes the build
    /// settings, and the two commands share the analyzer server's analysis
    /// cache only while they pass the same ones.
    #[clap(long)]
    color_diagnostics: bool,

    /// The argument that `rust-analyzer` can pass to the binary.
    rust_analyzer_argument: Option<RustAnalyzerArg>,
}
