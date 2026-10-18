"""Common utilities useful for unifying the behavior of different parts of `cargo-bazel`."""

# buildifier: disable=bzl-visibility
load("//cargo/private:cargo_utils.bzl", _rust_get_rust_tools = "get_rust_tools")
load("//rust/platform:triple.bzl", _get_host_triple = "get_host_triple")

get_host_triple = _get_host_triple

CARGO_BAZEL_ISOLATED = "CARGO_BAZEL_ISOLATED"
CARGO_BAZEL_REPIN = "CARGO_BAZEL_REPIN"
CARGO_BAZEL_DEBUG = "CARGO_BAZEL_DEBUG"
CARGO_BAZEL_TIMEOUT = "CARGO_BAZEL_TIMEOUT"
REPIN = "REPIN"

CARGO_BAZEL_REPIN_ONLY = "CARGO_BAZEL_REPIN_ONLY"

# Overrides every repository's `lockfile_mode`; how CI enforces `error`.
CARGO_BAZEL_LOCKFILE_MODE = "CARGO_BAZEL_LOCKFILE_MODE"

# What to do when a `lockfile` no longer matches its inputs. `error` fails and
# `update` regenerates it in place, as Bazel's own `--lockfile_mode` does for
# `MODULE.bazel.lock`. `auto` is `update` where `--lockfile_mode=error` can
# tell that happened, and `error` elsewhere.
LOCKFILE_MODES = ["auto", "error", "update"]

LOCKFILE_MODE_DOC = (
    "What to do when `lockfile` no longer matches its inputs. `error` fails with instructions " +
    "to repin. `update` regenerates it in place, but only when the lockfile's recorded `inputs` " +
    "say what changed: a manifest, the `Cargo.lock`, an annotation. A lockfile which is out of " +
    "date for no recorded reason, was edited by hand, or predates recorded inputs is an error " +
    "in either mode. `auto` (the default) is `update` where Bazel records the lockfile's " +
    "checksum among the extension's facts in `MODULE.bazel.lock`, so that " +
    "`--lockfile_mode=error` fails a build which had to regenerate it, and `error` elsewhere: " +
    "under `WORKSPACE` and in a Bazel without facts. `" + CARGO_BAZEL_LOCKFILE_MODE + "` " +
    "overrides this for every repository, for a CI which keeps no `MODULE.bazel.lock`. " +
    "Repositories of other modules are never regenerated."
)

def resolve_lockfile_mode(ctx, lockfile_mode):
    """Decide what to do with a lockfile which is out of date.

    Args:
        ctx (repository_ctx or module_ctx): The context of the rule or extension.
        lockfile_mode (str): The repository's `lockfile_mode`, one of `LOCKFILE_MODES`.

    Returns:
        str: `error` or `update`.
    """

    # `getenv` tells Bazel the result depends on the variable. Bazel 7.0 has none.
    getenv = getattr(ctx, "getenv", None)
    if getenv:
        mode = getenv(CARGO_BAZEL_LOCKFILE_MODE, lockfile_mode)
    else:
        mode = ctx.os.environ.get(CARGO_BAZEL_LOCKFILE_MODE, lockfile_mode)
    if mode not in LOCKFILE_MODES:
        fail("`{}` must be one of {}, got `{}`".format(CARGO_BAZEL_LOCKFILE_MODE, LOCKFILE_MODES, mode))
    if mode == "auto":
        # Only an extension has facts, and only in a Bazel which checks them.
        return "update" if hasattr(ctx, "facts") else "error"
    return mode

REPIN_ENV_VARS = [
    CARGO_BAZEL_REPIN,
    REPIN,
]

REPIN_ALLOWLIST_ENV_VAR = CARGO_BAZEL_REPIN_ONLY

_EXECUTE_ERROR_MESSAGE = """\
Command {args} failed with exit code {exit_code}.
STDOUT ------------------------------------------------------------------------
{stdout}
STDERR ------------------------------------------------------------------------
{stderr}
"""

def execute(repository_ctx, args, env = {}, allow_fail = False, quiet = True):
    """A helper macro for executing some arguments and displaying nicely formatted errors

    Args:
        repository_ctx (repository_ctx): The rule's context object.
        args (list): A list of strings which act as `argv` for execution.
        env (dict, optional): Environment variables to set in the execution environment.
        allow_fail (bool, optional): Allow the process to fail.
        quiet (bool): Whether or not to print output from the executable.

    Returns:
        struct: The results of `repository_ctx.execute`
    """

    if repository_ctx.os.environ.get(CARGO_BAZEL_DEBUG, None):
        quiet = False

    exec_kwargs = dict(environment = env, quiet = quiet)

    timeout = repository_ctx.os.environ.get(CARGO_BAZEL_TIMEOUT, None)
    if timeout:
        exec_kwargs.update(timeout = int(timeout))

    result = repository_ctx.execute(
        args,
        **exec_kwargs
    )

    if result.return_code and not allow_fail:
        fail(_EXECUTE_ERROR_MESSAGE.format(
            args = args,
            exit_code = result.return_code,
            stdout = result.stdout,
            stderr = result.stderr,
        ))

    return result

def new_cargo_bazel_fn(
        repository_ctx,
        cargo_bazel_path,
        cargo_path = None,
        rustc_path = None,
        rustc_version = None,
        isolated = True,
        quiet = False):
    """A helper function to allow executing cargo_bazel in repository rules module extensions.

    Only resolving (`splice`) needs Cargo. Checking, rendering and pooling
    lockfiles do not, so `cargo_path` is optional and the Cargo repository need
    not be fetched for them. Cargo runs without a rustc, `cargo-bazel` standing
    in for one. The `rustc --print=cfg` values `cfg(...)` dependencies are
    evaluated against come from the `rustc-cfgs` tables of `rustc_version`,
    which checking a lockfile needs too since their digest is part of it; a
    `rustc_path` is asked instead, for every platform.

    Args:
        repository_ctx (repository_ctx): The repository rule or module extension's context.
        cargo_bazel_path (path): Path The path to a `cargo-bazel` binary
        cargo_path (path, optional): Path to a Cargo binary.
        rustc_path (path, optional): Path to a rustc binary to pair with Cargo.
        rustc_version (str, optional): The Rust release whose cfg tables to resolve against.
        isolated (bool): Enable isolation upon request.
        quiet (bool): Whether or not to print output from the executable.
    Returns:
        A function that can be called to execute cargo_bazel.
    """
    tool_args = []
    tool_env = {}
    if cargo_path != None:
        tool_args = ["--cargo", cargo_path]
        tool_env = {"CARGO": str(cargo_path)}
    if rustc_path != None:
        tool_args += ["--rustc", rustc_path]
        tool_env["RUSTC"] = str(rustc_path)
    if rustc_version != None:
        tool_args += ["--rustc-version", rustc_version]

    def _execute(args, env = {}, allow_fail = False):
        return execute(
            repository_ctx,
            args = [cargo_bazel_path] + args + tool_args,
            env = tool_env | cargo_environ(repository_ctx, isolated = isolated) | env,
            allow_fail = allow_fail,
            quiet = quiet,
        )

    return _execute

def get_rust_tools(repository_ctx, host_triple):
    """Retrieve a cargo binary, and a rustc when a template names one, based on the host triple.

    Args:
        repository_ctx (repository_ctx): The rule's context object.
        host_triple (struct): A `@rules_rust//rust:triple.bzl%triple` object.

    Returns:
        struct: A struct containing the expected rust tools
    """

    # This is a bit hidden but to ensure Cargo behaves consistently based
    # on the user provided config file, the config file is installed into
    # the `CARGO_HOME` path. This is done so here since fetching tools
    # is expected to always occur before any subcommands are run.
    if repository_ctx.attr.isolated and repository_ctx.attr.cargo_config:
        cargo_home = _cargo_home_path(repository_ctx)
        cargo_home_config = repository_ctx.path("{}/config.toml".format(cargo_home))
        cargo_config = repository_ctx.path(repository_ctx.attr.cargo_config)
        repository_ctx.symlink(cargo_config, cargo_home_config)

    if repository_ctx.attr.rust_version.startswith(("beta", "nightly")):
        channel, _, version = repository_ctx.attr.rust_version.partition("/")
    else:
        channel = "stable"
        version = repository_ctx.attr.rust_version

    return _rust_get_rust_tools(
        cargo_template = repository_ctx.attr.rust_toolchain_cargo_template,
        rustc_template = repository_ctx.attr.rust_toolchain_rustc_template or None,
        host_triple = host_triple,
        channel = channel,
        version = version,
        compress_windows_names = repository_ctx.attr.compressed_windows_toolchain_names,
    )

def _cargo_home_path(repository_ctx):
    """Define a path within the repository to use in place of `CARGO_HOME`

    Args:
        repository_ctx (repository_ctx): The rules context object

    Returns:
        path: The path to a directory to use as `CARGO_HOME`
    """
    return repository_ctx.path(".cargo_home")

def cargo_environ(repository_ctx, isolated = True):
    """Define Cargo environment variables for use with `cargo-bazel`

    Args:
        repository_ctx (repository_ctx): The rules context object
        isolated (bool): Enable isolation upon request.

    Returns:
        dict: A set of environment variables for `cargo-bazel` executions
    """
    env = dict()

    if CARGO_BAZEL_ISOLATED in repository_ctx.os.environ:
        if repository_ctx.os.environ[CARGO_BAZEL_ISOLATED].lower() in ["true", "1", "yes", "on"]:
            env.update({
                "CARGO_HOME": str(_cargo_home_path(repository_ctx)),
            })
    elif isolated:
        env.update({
            "CARGO_HOME": str(_cargo_home_path(repository_ctx)),
        })

    return env

def is_within_workspace(path, workspace_root):
    """Whether a path is inside the workspace being built.

    Files of other repositories (other modules, `http_archive`s, ...) are never
    modified by `cargo-bazel`; lockfiles found there are read-only inputs.
    Paths are compared by where they really live so that `local_path_override`
    and other symlinks are judged correctly.

    Args:
        path (path): The path to check.
        workspace_root (path): The root of the workspace being built.

    Returns:
        bool: True if `path` is inside `workspace_root`.
    """
    real_path = str(path.realpath)
    real_root = str(workspace_root.realpath).rstrip("/")
    return real_path == real_root or real_path.startswith(real_root + "/")

def parse_alias_rule(value):
    """Attempts to parse an `AliasRule` from supplied string.

    Args:
        value (str): String value to be parsed.

    Returns:
        value: A Rust compatible `AliasRule`.
    """
    if value == None:
        return None

    if value == "alias" or value == "dbg" or value == "fastbuild" or value == "opt":
        return value

    if value.count(":") != 2:
        fail("Invalid custom value for `alias_rule`.\n{}\nValues must be in the format '<label to .bzl>:<rule>'.".format(value))

    split = value.rsplit(":", 1)
    bzl = Label(split[0])
    rule = split[1]

    if rule == "alias":
        fail("Custom value rule cannot be named `alias`.\n{}".format(value))

    return struct(
        bzl = str(bzl),
        rule = rule,
    )

# buildifier: disable=canonical-repository
def sanitize_label_injections(label_injections):
    """Reduce `{Label(canonical): apparent_label}` to `{canonical_repo: apparent_repo}`.

    The `cargo-bazel` generator applies these as substring replacements over
    every string in an annotation, so the mapping must be keyed at the repo
    prefix only (e.g. `@@openssl+` -> `@openssl`). Appending a target would
    cause double-`//` mangling on references like `@openssl//:install`.

    Target portions on either side are dropped on ingestion; the Rust pass
    handles whatever target the user references in their annotation strings.

    Args:
        label_injections (dict[Label, str]): A mapping of labels (canonical) to string labels (apparent).

    Returns:
        dict[str, str]: A mapping of canonical repo prefix to apparent repo prefix.
    """
    updated = {}
    for canonical, apparent in label_injections.items():
        canon_repo, _, _ = str(canonical).partition("//")
        apparent_repo, _, _ = apparent.partition("//")
        if not canon_repo or not apparent_repo:
            continue
        existing = updated.get(canon_repo)
        if existing != None and existing != apparent_repo:
            fail("Conflicting label_injections for canonical repo {}: {} vs {}".format(
                canon_repo,
                existing,
                apparent_repo,
            ))
        updated[canon_repo] = apparent_repo

    return updated
