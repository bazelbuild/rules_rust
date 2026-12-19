"""Repository rules and macros for defining Rust toolchains."""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "maybe")
load("//rust/platform:triple.bzl", "triple")
load("//rust/platform:triple_mappings.bzl", "triple_to_constraint_set")
load("//rust/private:common.bzl", "rust_common")
load("//rust/private:nightly_versions.bzl", "NIGHTLY_VERSION_TRANSITIONS")
load(
    "//rust/private:repository_utils.bzl",
    "BUILD_for_cargo_toolchain",
    "BUILD_for_clippy_toolchain",
    "BUILD_for_exec_tool_aliases",
    "BUILD_for_rust_analyzer_toolchain",
    "BUILD_for_rust_toolchain",
    "BUILD_for_rustdoc_toolchain",
    "BUILD_for_rustfmt_toolchain",
    "DEFAULT_EXTRA_TARGET_TRIPLES",
    "DEFAULT_NIGHTLY_VERSION",
    "DEFAULT_STATIC_RUST_URL_TEMPLATES",
    "check_version_valid",
    "includes_rust_analyzer_proc_macro_srv",
    "load_cargo",
    "load_clippy",
    "load_llvm_tools",
    "load_rust_analyzer",
    "load_rust_compiler",
    "load_rust_mingw",
    "load_rust_src",
    "load_rust_stdlib",
    "load_rustc_dev_nightly",
    "load_rustfmt",
    "sibling_libc_triple",
    "toolchain_repository_hub",
)
load("//rust/private:semver.bzl", "semver")

# Note: Code in `.github/workflows/crate_universe.yaml` looks for this line, if you remove it or change its format, you will also need to update that code.
DEFAULT_TOOLCHAIN_TRIPLES = {
    "aarch64-apple-darwin": "rust_macos_aarch64",
    "aarch64-pc-windows-msvc": "rust_windows_aarch64",
    "aarch64-unknown-linux-gnu": "rust_linux_aarch64",
    "loongarch64-unknown-linux-gnu": "rust_linux_loongarch64",
    "powerpc64le-unknown-linux-gnu": "rust_linux_powerpc64le",
    "riscv64gc-unknown-linux-gnu": "rust_linux_riscv64",
    "s390x-unknown-linux-gnu": "rust_linux_s390x",
    "x86_64-apple-darwin": "rust_macos_x86_64",
    "x86_64-pc-windows-msvc": "rust_windows_x86_64",
    "x86_64-unknown-freebsd": "rust_freebsd_x86_64",
    "x86_64-unknown-linux-gnu": "rust_linux_x86_64",
}

_COMPACT_WINDOWS_NAMES = True

# The toolchains declared next to every `rust_toolchain` in its tools
# repository, keyed by the name of their target there. They come from the
# same Rust release as `rustc` and must stay
# with it (`rustdoc` and `clippy-driver` are rustc drivers which must match
# `rustc` exactly, and rust-analyzer's proc-macro server loads the libraries
# of the `rustc` which built the proc-macro crates), so they are registered
# with the same constraints and target settings as the `rust_toolchain` they
# accompany and resolve in lockstep.
COMPANION_TOOLCHAIN_TYPES = {
    "cargo_toolchain": "@rules_rust//cargo:toolchain_type",
    "clippy_toolchain": "@rules_rust//rust/clippy:toolchain_type",
    "rust_analyzer_toolchain": "@rules_rust//rust/rust_analyzer:toolchain_type",
    "rustdoc_toolchain": "@rules_rust//rust/rustdoc:toolchain_type",
}

# The archives of a Rust release a toolchain is assembled from, grouped by the
# repository `rust_repository_set` downloads them into. The compiler
# repository holds the compiler and the tools which run beside it, and is
# shared by every target triple of the execution platform. Each target
# triple's standard library, the execution platform's included, is a
# repository of its own, `<toolchain>_std`, which the `rust_toolchain` names
# beside the compiler, so the two archives download and extract in parallel;
# rustc finds it through the `--sysroot` every action passes. Cargo, Clippy and
# rust-analyzer (with the sources of the standard library it reads) are
# fetched only once a `cargo_toolchain`, `clippy_toolchain` or
# `rust_analyzer_toolchain` is analyzed, which happens only for targets which
# run them, and llvm-tools only under `bazel coverage`. rustfmt is not part
# of a toolchain: `rustfmt_toolchain` has a repository of its own, with the
# compiler its build requires.
#
# The names are those of the archives on the static file server
# (`rust-std-1.99.1-x86_64-unknown-linux-gnu.tar.gz`), hyphens included.
# Listing a component lets a repository hold it; each is downloaded only when
# the release and the attributes call for it. `rustc-dev` comes only with
# `dev_components`, `rust-mingw` only for a `*-pc-windows-gnu` execution
# platform, `llvm-tools` only from the releases which ship it.
COMPONENT = struct(
    cargo = "cargo",
    clippy = "clippy",
    llvm_tools = "llvm-tools",
    rust_analyzer = "rust-analyzer-preview",
    rust_mingw = "rust-mingw",
    rust_src = "rust-src",
    rust_std = "rust-std",
    rustc = "rustc",
    rustc_dev = "rustc-dev",
)

COMPILER_COMPONENTS = [COMPONENT.rustc, COMPONENT.rust_mingw]
LLVM_TOOLS_COMPONENTS = [COMPONENT.llvm_tools]

# `rustc-dev` extracts its rlibs beside the standard library's, and the
# `rust_std-<triple>` filegroup which picks both up is declared where
# `rust-std` is, so the two share a repository.
STD_COMPONENTS = [COMPONENT.rust_std, COMPONENT.rustc_dev]
CARGO_COMPONENTS = [COMPONENT.cargo]
CLIPPY_COMPONENTS = [COMPONENT.clippy]
RUST_ANALYZER_COMPONENTS = [COMPONENT.rust_analyzer, COMPONENT.rust_src]
ALL_COMPONENTS = COMPILER_COMPONENTS + LLVM_TOOLS_COMPONENTS + STD_COMPONENTS + CARGO_COMPONENTS + CLIPPY_COMPONENTS + RUST_ANALYZER_COMPONENTS

# The repository holding rust-analyzer and `rust-src`, named apart from the
# archives since it holds two of them.
RUST_ANALYZER_REPOSITORY = "rust_analyzer"

# The repositories shared by the target triples of a toolchain, by the
# suffix which names them (`<name>__rustc`, ...) and the components they
# download.
_SHARED_REPOSITORIES = {
    COMPONENT.cargo: CARGO_COMPONENTS,
    COMPONENT.clippy: CLIPPY_COMPONENTS,
    COMPONENT.llvm_tools: LLVM_TOOLS_COMPONENTS,
    RUST_ANALYZER_REPOSITORY: RUST_ANALYZER_COMPONENTS,
    COMPONENT.rustc: COMPILER_COMPONENTS,
}

def _companion_toolchain_labels(tools_repo_name):
    """The `toolchain` implementation labels of the companions in `tools_repo_name`."""
    return {
        name: "@{}//:{}".format(tools_repo_name, name)
        for name in COMPANION_TOOLCHAIN_TYPES
    }

def _companion_hub_name(toolchain_name, companion):
    """The name of a companion's `toolchain` target in the hub repository."""
    return "{}__{}".format(toolchain_name, companion.removesuffix("_toolchain"))

_RUST_TOOLCHAIN_VERSIONS = [
    rust_common.default_version,
    DEFAULT_NIGHTLY_VERSION,
]

def rust_register_toolchains(
        *,
        dev_components = False,
        edition = None,
        allocator_library = None,
        global_allocator_library = None,
        dlltool = None,
        rustfmt_version = None,
        rust_analyzer_version = None,
        sha256s = None,
        extra_target_triples = DEFAULT_EXTRA_TARGET_TRIPLES,
        extra_rustc_flags = None,
        extra_exec_rustc_flags = None,
        opt_level = None,
        strip_level = None,
        urls = DEFAULT_STATIC_RUST_URL_TEMPLATES,
        versions = _RUST_TOOLCHAIN_VERSIONS,
        aliases = {},
        hub_name = None,
        compact_windows_names = _COMPACT_WINDOWS_NAMES,
        toolchain_triples = DEFAULT_TOOLCHAIN_TRIPLES,
        rustfmt_toolchain_triples = DEFAULT_TOOLCHAIN_TRIPLES,
        target_settings = [],
        extra_toolchain_infos = None):
    """Emits a default set of toolchains for Linux, MacOS, and Freebsd

    Skip this macro and call the `rust_repository_set` macros directly if you need a compiler for \
    other hosts or for additional target triples.

    The `sha256s` attribute represents a dict associating tool subdirectories to sha256 hashes. As an example:
    ```python
    {
        "rust-1.46.0-x86_64-unknown-linux-gnu": "e3b98bc3440fe92817881933f9564389eccb396f5f431f33d48b979fa2fbdcf5",
        "rustfmt-1.4.12-x86_64-unknown-linux-gnu": "1894e76913303d66bf40885a601462844eec15fca9e76a6d13c390d7000d64b0",
        "rust-std-1.46.0-x86_64-unknown-linux-gnu": "ac04aef80423f612c0079829b504902de27a6997214eb58ab0765d02f7ec1dbc",
    }
    ```
    This would match for `exec_triple = "x86_64-unknown-linux-gnu"`.  If not specified, rules_rust pulls from a non-exhaustive \
    list of known checksums..

    Args:
        dev_components (bool, optional): Whether to download the rustc-dev components (defaults to False). Requires version to be "nightly".
        edition (str, optional): The rust edition to be used by default (2015, 2018, or 2021). If absent, every target is required to specify its `edition` attribute.
        allocator_library (str, optional): Target that provides allocator functions when rust_library targets are embedded in a cc_binary.
        global_allocator_library (str, optional): Target that provides allocator functions when global allocator is used with cc_common.link.
        dlltool (str, optional): Target that provides the `dlltool` binary used to generate import libraries. Defaults to the `dlltool.exe` shipped in `rust-mingw` when both the exec and target triples are `*-pc-windows-gnu`. See `rust_toolchain.dlltool`.
        rustfmt_version (str, optional): The version of rustfmt. If none is supplied and only a single version in `versions` is given, then this defaults to that version, otherwise will default to the default nightly version.
        rust_analyzer_version (str, optional): Deprecated and ignored. A `rust_analyzer_toolchain` of the same release
            accompanies every `rust_toolchain` registered here, as `clippy_toolchain` and `rustdoc_toolchain` do.
        sha256s (str, optional): A dict associating tool subdirectories to sha256 hashes.
        extra_target_triples (list or map, optional): Additional rust-style targets that this set of
            toolchains should support. If a map, values should be (optional) target_compatible_with lists for that particular target triple.
        extra_rustc_flags (dict, list, optional): Dictionary of target triples to list of extra flags to pass to rustc in non-exec configuration.
        extra_exec_rustc_flags (dict, list, optional): Dictionary of target triples to list of extra flags to pass to rustc in exec configuration.
        opt_level (dict, optional): Rustc optimization levels. For more details see the documentation for `rust_toolchain.opt_level`.
        strip_level (dict, dict, optional): Dictionary of target triples to strip config.
        urls (list, optional): A list of mirror urls containing the tools from the Rust-lang static file server. These must contain the '{}' used to substitute the tool being fetched (using .format).
        versions (list, optional): A list of toolchain versions to download. This parameter only accepts one versions
            per channel. E.g. `["1.65.0", "nightly/2022-11-02", "beta/2020-12-30"]`.
        aliases (dict, optional): A mapping of "full" repository name to another name to use instead.
        hub_name (str, optional): The name of the bzlmod hub repository for toolchains.
        compact_windows_names (bool): Whether or not to produce compact repository names for windows
            toolchains. This is to avoid MAX_PATH issues.
        toolchain_triples (dict[str, str], optional): Mapping of rust target triple -> repository name to create.
        rustfmt_toolchain_triples (dict[str, str], optional): Like toolchain_triples, but for rustfmt toolchains.
        target_settings (list of labels as strings, optional): A list of `config_settings` that must be satisfied by the target configuration in order for this toolchain to be selected during toolchain resolution.
        extra_toolchain_infos: (dict[str, dict], optional): Mapping of information about extra toolchains which were created outside of this call, which should be added to the hub repo.
    """
    if not rustfmt_version:
        if len(versions) == 1:
            rustfmt_version = versions[0]
        else:
            rustfmt_version = DEFAULT_NIGHTLY_VERSION

    if dev_components:
        has_nightly = False
        for ver in versions:
            if ver.startswith("nightly"):
                has_nightly = True
                break
        if not has_nightly:
            fail("rustc-dev components were requested but no \"nightly\" is being registered. Please update `versions` to include a nightly version.")

    if rust_analyzer_version:
        # buildifier: disable=print
        print((
            "`rust_analyzer_version` is deprecated and ignored: a `rust_analyzer_toolchain` of the " +
            "same release now accompanies every `rust_toolchain`. Remove it from `rust_register_toolchains` " +
            "or the `rust.toolchain` tag."
        ))

    aliases = dict(aliases)

    toolchain_names = []
    toolchain_labels = {}
    toolchain_target_settings = {}
    toolchain_types = {}
    exec_compatible_with_by_toolchain = {}
    target_compatible_with_by_toolchain = {}

    # Rust toolchains per exec triple
    for exec_triple, name in toolchain_triples.items():
        extra = extra_target_triples.keys() if type(extra_target_triples) == "dict" else extra_target_triples
        opt_level_by_triple = {t: opt_level for t in depset([exec_triple] + list(extra)).to_list()} if opt_level else None

        maybe(
            rust_repository_set,
            name = name,
            dev_components = dev_components,
            edition = edition,
            exec_triple = exec_triple,
            extra_target_triples = extra_target_triples,
            allocator_library = allocator_library,
            global_allocator_library = global_allocator_library,
            dlltool = dlltool,
            extra_rustc_flags = extra_rustc_flags,
            extra_exec_rustc_flags = extra_exec_rustc_flags,
            opt_level = opt_level_by_triple,
            strip_level = strip_level,
            sha256s = sha256s,
            urls = urls,
            versions = versions,
            aliases = dict(aliases),
            libc_variants = True,
        )

        for toolchain in _get_toolchain_repositories(
            name = name,
            exec_triple = exec_triple,
            extra_target_triples = extra_target_triples,
            versions = versions,
            fallback_target_compatible_with = None,
            aliases = aliases,
            compact_windows_names = compact_windows_names,
            libc_variants = True,
        ):
            toolchain_names.append(toolchain.name)
            toolchain_labels[toolchain.name] = "@{}//:{}".format(toolchain.name + "_tools", "rust_toolchain")
            exec_compatible_with_by_toolchain[toolchain.name] = _libc_free_constraints(exec_triple)
            target_compatible_with_by_toolchain[toolchain.name] = toolchain.target_constraints
            toolchain_types[toolchain.name] = "@rules_rust//rust:toolchain"
            toolchain_target_settings[toolchain.name] = ["@rules_rust//rust/toolchain/channel:{}".format(toolchain.channel.name)] + target_settings

            # `rust_repository_set` consumed aliases of the shared repositories
            # of this channel from its own copy; take them out of ours too.
            for suffix in _SHARED_REPOSITORIES:
                aliases.pop("{}__{}__{}".format(name, toolchain.channel.name, suffix), None)

            for companion, companion_type in COMPANION_TOOLCHAIN_TYPES.items():
                companion_name = _companion_hub_name(toolchain.name, companion)
                toolchain_names.append(companion_name)
                toolchain_labels[companion_name] = "@{}//:{}".format(toolchain.name + "_tools", companion)
                exec_compatible_with_by_toolchain[companion_name] = exec_compatible_with_by_toolchain[toolchain.name]
                target_compatible_with_by_toolchain[companion_name] = toolchain.target_constraints
                toolchain_types[companion_name] = companion_type
                toolchain_target_settings[companion_name] = toolchain_target_settings[toolchain.name]

    # Rustfmt toolchains per exec triple
    for exec_triple, name in rustfmt_toolchain_triples.items():
        rustfmt_repo_name = "rustfmt_{}__{}".format(rustfmt_version.replace("/", "-"), exec_triple)
        if rustfmt_repo_name in aliases:
            rustfmt_repo_name = aliases.pop(rustfmt_repo_name)

        maybe(
            rustfmt_toolchain_tools_repository,
            name = rustfmt_repo_name + "_tools",
            version = rustfmt_version,
            urls = urls,
            sha256s = sha256s,
            exec_triple = exec_triple,
        )
        toolchain_names.append(rustfmt_repo_name)
        toolchain_labels[rustfmt_repo_name] = "@{}_tools//:rustfmt_toolchain".format(rustfmt_repo_name)

        # Like the Rust toolchains, rustfmt runs on execution platforms of either libc.
        exec_compatible_with_by_toolchain[rustfmt_repo_name] = _libc_free_constraints(exec_triple)
        target_compatible_with_by_toolchain[rustfmt_repo_name] = []
        toolchain_types[rustfmt_repo_name] = "@rules_rust//rust/rustfmt:toolchain_type"

    if aliases:
        fail("No repositories were created matching the requested names to alias:\n{}".format("\n".join(sorted(aliases))))

    # Hub repository
    if hub_name:
        if extra_toolchain_infos:
            for name, info in extra_toolchain_infos.items():
                toolchain_names.append(name)
                toolchain_labels[name] = info["tools_toolchain_label"]
                exec_compatible_with_by_toolchain[name] = info["exec_compatible_with"]
                target_compatible_with_by_toolchain[name] = info["target_compatible_with"]
                toolchain_target_settings[name] = info["target_settings"]
                toolchain_types[name] = info["toolchain_type"]

        toolchain_repository_hub(
            name = hub_name,
            toolchain_names = toolchain_names,
            toolchain_labels = toolchain_labels,
            toolchain_types = toolchain_types,
            target_settings = toolchain_target_settings,
            exec_compatible_with = exec_compatible_with_by_toolchain,
            target_compatible_with = target_compatible_with_by_toolchain,
        )

_RUST_TOOLCHAIN_REPOSITORY_ATTRS = {
    "allocator_library": attr.string(
        doc = "Target that provides allocator functions when `rust_library` targets are embedded in a `cc_binary`.",
    ),
    "auth": attr.string_dict(
        doc = (
            "Auth object compatible with repository_ctx.download to use when downloading files. " +
            "See [repository_ctx.download](https://docs.bazel.build/versions/main/skylark/lib/repository_ctx.html#download) for more details."
        ),
    ),
    "auth_patterns": attr.string_list(
        doc = "A list of patterns to match against urls for which the auth object should be used.",
    ),
    "cargo_anchor": attr.label(
        doc = (
            "A label to any file in the repository holding the `cargo` component when it is not in " +
            "`components`. The `cargo_toolchain` declared here takes Cargo from there, so that repository " +
            "is fetched only when a target runs Cargo."
        ),
    ),
    "clippy_anchor": attr.label(
        doc = (
            "A label to any file in the repository holding the `clippy` component when it is not in " +
            "`components`. The `clippy_toolchain` declared here takes Clippy from there, so that " +
            "repository is fetched only when a target runs Clippy."
        ),
    ),
    "components": attr.string_list(
        doc = (
            "The archives of the release to download into this repository, among `rustc`, `llvm-tools`, " +
            "`rust-mingw`, `cargo`, `clippy`, `rust-analyzer-preview`, `rust-src`, `rust-std` and `rustc-dev`. " +
            "Each is downloaded only " +
            "where the release and the attributes call for it (`rustc-dev` needs `dev_components`, " +
            "`rust-mingw` a `*-pc-windows-gnu` platform, ...). The toolchains declared here (see `declare_toolchains`) " +
            "take the components not downloaded from `rustc_anchor`, `std_anchor`, " +
            "`cargo_anchor`, `clippy_anchor`, `llvm_tools_anchor` and `rust_analyzer_anchor`. The default downloads everything into one " +
            "self-contained repository."
        ),
        default = ALL_COMPONENTS,
    ),
    "declare_toolchains": attr.bool(
        doc = (
            "Whether to declare the `rust_toolchain` for `target_triple` and the `cargo_toolchain`, " +
            "`clippy_toolchain`, `rustdoc_toolchain` and `rust_analyzer_toolchain` accompanying it. A repository " +
            "which only holds components for the toolchains of other repositories leaves this unset."
        ),
        default = True,
    ),
    "dev_components": attr.bool(
        doc = "Whether to download the rustc-dev components (defaults to False). Requires version to be \"nightly\".",
        default = False,
    ),
    "dlltool": attr.string(
        doc = "Target that provides the `dlltool` binary used to generate import libraries. Defaults to the `dlltool.exe` shipped in `rust-mingw` when both the exec and target triples are `*-pc-windows-gnu`. See `rust_toolchain.dlltool`.",
    ),
    "edition": attr.string(
        doc = (
            "The rust edition to be used by default (2015, 2018, or 2021). " +
            "If absent, every rule is required to specify its `edition` attribute."
        ),
    ),
    "exec_libc_anchors": attr.label_keyed_string_dict(
        doc = (
            "The component repositories of each libc the toolchain's tools are provided for, " +
            "each a label to any file in it, mapped to `<libc>/<component>` (`rustc`, `cargo`, " +
            "`clippy` or `llvm-tools`). Given, the tools become aliases selecting among them by the libc of the " +
            "execution platform's C++ toolchain, with `exec_triple`'s libc as the default."
        ),
        default = {},
    ),
    "exec_triple": attr.string(
        doc = "The Rust-style target that this compiler runs on",
        mandatory = True,
    ),
    "extra_exec_rustc_flags": attr.string_list(
        doc = "Extra flags to pass to rustc in exec configuration",
    ),
    "extra_rustc_flags": attr.string_list(
        doc = "Extra flags to pass to rustc in non-exec configuration",
    ),
    "global_allocator_library": attr.string(
        doc = "Target that provides allocator functions when a global allocator is used with [`cc_common.link`](https://bazel.build/rules/lib/toplevel/cc_common#link).",
    ),
    "llvm_tools_anchor": attr.label(
        doc = (
            "A label to any file in the repository holding the `llvm-tools` component when it is not in " +
            "`components`. The `rust_toolchain` declared here takes `llvm-cov`, `llvm-profdata` and their " +
            "libraries from there under `bazel coverage` only, so other builds do not fetch that repository."
        ),
    ),
    "libc_std_anchors": attr.label_keyed_string_dict(
        doc = (
            "The repositories holding the standard libraries of `libc_variants`, each a label to " +
            "any file in it, mapped to the libc it serves."
        ),
        default = {},
    ),
    "libc_variants": attr.string_dict(
        doc = (
            "The target triples the `rust_toolchain` selects between by the libc of the target " +
            "platform, keyed by libc (`glibc`, `musl`). `target_triple` must be one of them: it " +
            "serves platforms declaring no libc, or a libc without a variant. See `//rust/private/libc`."
        ),
        default = {},
    ),
    "netrc": attr.string(
        doc = ".netrc file to use for authentication; mirrors the eponymous attribute from http_archive",
    ),
    "opt_level": attr.string_dict(
        doc = "Rustc optimization levels. For more details see the documentation for `rust_toolchain.opt_level`.",
    ),
    "rust_analyzer_anchor": attr.label(
        doc = (
            "A label to any file in the repository holding the `rust-analyzer-preview` and `rust-src` " +
            "components when they are not in `components`. The `rust_analyzer_toolchain` declared here " +
            "takes rust-analyzer and the sources of the standard library from there, so that repository " +
            "is fetched only when rust-analyzer is set up."
        ),
    ),
    "rustc_anchor": attr.label(
        doc = (
            "A label to any file in the repository holding the `rustc` component (and " +
            "`rust-mingw`) when it is not in `components`. The `rust_toolchain` declared here takes the " +
            "compiler, its libraries and its tools from there, so one download serves every target triple. " +
            "A repository holding `clippy` or `rust-analyzer-preview` without `rustc` links that repository's " +
            "libraries beside `clippy-driver` and `rust-analyzer`, which load them relative to their own location."
        ),
    ),
    "sha256s": attr.string_dict(
        doc = "A dict associating tool subdirectories to sha256 hashes. See [rust_register_toolchains](#rust_register_toolchains) for more details.",
    ),
    "std_anchor": attr.label(
        doc = (
            "A label to any file in the repository holding the `rust-std` component for `target_triple` " +
            "when it is not in `components`."
        ),
    ),
    "strip_level": attr.string_dict(
        doc = "Rustc strip levels. For more details see the documentation for `rust_toolchain.strip_level`.",
    ),
    "target_triple": attr.string(
        doc = "The Rust-style target that this compiler builds for.",
        mandatory = True,
    ),
    "urls": attr.string_list(
        doc = "A list of mirror urls containing the tools from the Rust-lang static file server. These must contain the '{}' used to substitute the tool being fetched (using .format).",
        default = DEFAULT_STATIC_RUST_URL_TEMPLATES,
    ),
    "version": attr.string(
        doc = "The version of the tool among \"nightly\", \"beta\", or an exact version.",
        mandatory = True,
    ),
}

def _include_llvm_tools(version, iso_date):
    """Rust 1.45.0 and nightly builds after 2020-05-22 need the llvm-tools gzip to get the libLLVM dylib"""
    if version in ("nightly", "beta"):
        return iso_date > "2020-05-22"
    return semver(version).minor >= 45

def _include_rust_objcopy(version, iso_date):
    """rust-objcopy is available in Rust 1.84.0+ and nightly builds after 2024-10-17"""
    if version in ("nightly", "beta"):
        return iso_date > "2024-10-17"
    return semver(version).minor >= 84

def _is_windows_gnu(triple):
    """Whether `triple` is a `*-pc-windows-gnu` triple, for which rust-mingw is published"""
    return triple.vendor == "pc" and triple.system == "windows" and triple.abi == "gnu"

def _resolve_nightly_version(iso_date):
    """Resolve a nightly iso_date to its underlying Rust semver version.

    First tries a direct lookup, then falls back to scanning sorted
    transition dates for the last entry whose date is <= the requested
    iso_date.

    Args:
        iso_date (str): The nightly ISO date (e.g. "2026-03-26").

    Returns:
        str: The resolved Rust version (e.g. "1.96.0"), or None if
            the date precedes all tracked transitions.
    """
    direct = NIGHTLY_VERSION_TRANSITIONS.get(iso_date)
    if direct:
        return direct
    result = None
    for transition_date in sorted(NIGHTLY_VERSION_TRANSITIONS):
        if transition_date <= iso_date:
            result = NIGHTLY_VERSION_TRANSITIONS[transition_date]
        else:
            break
    return result

def _repository_root(ctx, anchor):
    """The root directory of the repository a label points into.

    Args:
        ctx (repository_ctx): The repository's context.
        anchor (Label): A label to any file in the other repository.

    Returns:
        path: The repository's root. Resolving it fetches that repository.
    """
    root = ctx.path(anchor)
    for _ in [segment for segment in anchor.package.split("/") + anchor.name.split("/") if segment]:
        root = root.dirname
    return root

def _link_compiler_libraries(ctx, compiler_root, exec_triple):
    """Link the libraries of the compiler repository at `compiler_root` beside the binaries of this one.

    `lib/` is linked whole, or entry by entry where the repository has a
    `lib/` of its own. On Windows the DLLs live beside the executables, so
    those of the compiler's `bin/` are linked into `bin/` as well.
    `repository_ctx.symlink` makes junctions for directories there and, where
    symbolic links are not enabled, copies files.

    Args:
        ctx (repository_ctx): The repository's context.
        compiler_root (path): The root of the compiler repository.
        exec_triple (struct): The triple the tools run on.
    """
    lib = ctx.path("lib")
    if lib.exists:
        for entry in compiler_root.get_child("lib").readdir():
            if not lib.get_child(entry.basename).exists:
                ctx.symlink(entry, "lib/" + entry.basename)
    else:
        ctx.symlink(compiler_root.get_child("lib"), "lib")

    if exec_triple.system == "windows":
        for entry in compiler_root.get_child("bin").readdir():
            if entry.basename.endswith(".dll") and not ctx.path("bin/" + entry.basename).exists:
                ctx.symlink(entry, "bin/" + entry.basename)

def _rust_toolchain_tools_repository_impl(ctx):
    """The implementation of the rust toolchain tools repository rule."""
    sha256s = dict(ctx.attr.sha256s)
    components = ctx.attr.components
    for component in components:
        if component not in ALL_COMPONENTS:
            fail("{}: unknown component `{}` in `components`. Expected any of {}".format(ctx.name, component, ALL_COMPONENTS))

    iso_date = None
    version = ctx.attr.version
    version_array = version.split("/")
    if len(version_array) > 1:
        version = version_array[0]
        iso_date = version_array[1]

    check_version_valid(ctx.attr.version, iso_date)

    if version in ("nightly", "beta"):
        channel = version
    else:
        channel = "stable"

    toolchain_version = version
    if channel == "nightly" and iso_date:
        resolved = _resolve_nightly_version(iso_date)
        if resolved:
            toolchain_version = resolved

    exec_triple = triple(ctx.attr.exec_triple)
    target_triple = triple(ctx.attr.target_triple)
    include_linker = True

    # rust-objcopy is only available in Rust 1.84.0+
    include_objcopy = _include_rust_objcopy(version, iso_date)
    include_llvm_tools = _include_llvm_tools(version, iso_date)

    # Where the components this repository leaves out are found: another
    # repository when its anchor is given, else nowhere, and the targets
    # needing them are not declared.
    rustc_anchor = None if COMPONENT.rustc in components else ctx.attr.rustc_anchor
    std_anchor = None if COMPONENT.rust_std in components else ctx.attr.std_anchor
    cargo_anchor = None if COMPONENT.cargo in components else ctx.attr.cargo_anchor
    clippy_anchor = None if COMPONENT.clippy in components else ctx.attr.clippy_anchor
    llvm_tools_anchor = None if COMPONENT.llvm_tools in components else ctx.attr.llvm_tools_anchor
    rust_analyzer_anchor = None if COMPONENT.rust_analyzer in components else ctx.attr.rust_analyzer_anchor
    has_rustc = COMPONENT.rustc in components or bool(rustc_anchor)
    has_std = COMPONENT.rust_std in components or bool(std_anchor)

    # The standard libraries the `rust_toolchain` selects between by the libc
    # of the target platform, keyed by libc.
    # The component repositories per libc of the execution platform; given,
    # the toolchain's tools become aliases selecting among them.
    exec_variants = {}
    for anchor, key in ctx.attr.exec_libc_anchors.items():
        libc, _, component = key.partition("/")
        exec_variants.setdefault(libc, {})[component] = anchor.repo_name

    libc_std_anchors = {libc: anchor for anchor, libc in ctx.attr.libc_std_anchors.items()}
    libc_variants = {}
    for libc, variant_triple in ctx.attr.libc_variants.items():
        if libc not in libc_std_anchors:
            fail("{}: `libc_std_anchors` names no repository for the {} standard library".format(ctx.name, libc))
        libc_variants[libc] = struct(
            target_triple = triple(variant_triple),
            std_repository = libc_std_anchors[libc].repo_name,
        )
    has_cargo = COMPONENT.cargo in components or bool(cargo_anchor)
    has_clippy = COMPONENT.clippy in components or bool(clippy_anchor)
    has_rust_analyzer = COMPONENT.rust_analyzer in components or bool(rust_analyzer_anchor)

    # The proc-macro server ships in the `rustc` archive from Rust 1.64.0.
    include_proc_macro_srv = includes_rust_analyzer_proc_macro_srv(version, iso_date)

    def tool_label(repository, target):
        """The label of `target` in `repository` (a `Label` in it), or in this repository when `None`."""
        if repository:
            # A `Label` only knows the canonical name of its repository, which
            # a generated BUILD file may use as any other label.
            return "@@{}//:{}".format(repository.repo_name, target)  # buildifier: disable=canonical-repository
        return "//:{}".format(target)

    # A rustc driver loads `librustc_driver` relative to its own real path
    # (see `//rust/private:sysroot.bzl`), and so does the `rust-analyzer`
    # of a release, so a repository holding Clippy or rust-analyzer without
    # the compiler links the compiler repository's libraries beside the
    # binary, as a rustup toolchain has them. Resolving a path in another
    # repository may restart this rule, so it happens before any download.
    compiler_root = None
    if COMPONENT.rustc not in components and (COMPONENT.clippy in components or COMPONENT.rust_analyzer in components):
        if not rustc_anchor:
            fail("{}: `clippy` or `rust-analyzer-preview` without `rustc` in `components` needs `rustc_anchor`, whose libraries the binaries load".format(ctx.name))
        compiler_root = _repository_root(ctx, rustc_anchor)

    build_components = []

    if COMPONENT.rustc in components:
        rustc_content, rustc_sha256 = load_rust_compiler(
            ctx = ctx,
            iso_date = iso_date,
            target_triple = exec_triple,
            version = version,
            include_linker = include_linker,
            include_objcopy = include_objcopy,
            include_proc_macro_srv = include_proc_macro_srv,
        )
        build_components.append(rustc_content)
        sha256s.update(rustc_sha256)

    if COMPONENT.clippy in components:
        clippy_content, clippy_sha256 = load_clippy(
            ctx = ctx,
            iso_date = iso_date,
            target_triple = exec_triple,
            version = version,
        )
        build_components.append(clippy_content)
        sha256s.update(clippy_sha256)

    if COMPONENT.cargo in components:
        cargo_content, cargo_sha256 = load_cargo(
            ctx = ctx,
            iso_date = iso_date,
            target_triple = exec_triple,
            version = version,
        )
        build_components.append(cargo_content)
        sha256s.update(cargo_sha256)

    if COMPONENT.rust_analyzer in components:
        rust_analyzer_content, rust_analyzer_sha256 = load_rust_analyzer(
            ctx = ctx,
            iso_date = iso_date,
            target_triple = exec_triple,
            version = version,
        )
        build_components.append(rust_analyzer_content)
        sha256s.update(rust_analyzer_sha256)

    if COMPONENT.rust_src in components:
        rust_src_content, rust_src_sha256 = load_rust_src(
            ctx = ctx,
            iso_date = iso_date,
            version = version,
        )
        build_components.append(rust_src_content)
        sha256s.update(rust_src_sha256)

    if include_llvm_tools and COMPONENT.llvm_tools in components:
        llvm_tools_content, llvm_tools_sha256 = load_llvm_tools(
            ctx = ctx,
            target_triple = exec_triple,
            version = version,
            iso_date = iso_date,
        )
        build_components.append(llvm_tools_content)
        sha256s.update(llvm_tools_sha256)

    if COMPONENT.rust_std in components:
        rust_stdlib_content, rust_stdlib_sha256 = load_rust_stdlib(
            ctx = ctx,
            target_triple = target_triple,
            version = version,
            iso_date = iso_date,
        )
        build_components.append(rust_stdlib_content)
        sha256s.update(rust_stdlib_sha256)

    # `rust-mingw` carries the `dlltool` of a `*-pc-windows-gnu` execution
    # platform, used by toolchains for a `*-pc-windows-gnu` target.
    dlltool = ctx.attr.dlltool
    if not dlltool and COMPONENT.rust_mingw in components and _is_windows_gnu(exec_triple) and _is_windows_gnu(target_triple):
        rust_mingw_content, rust_mingw_sha256 = load_rust_mingw(
            ctx = ctx,
            target_triple = exec_triple,
            version = version,
            iso_date = iso_date,
        )
        build_components.append(rust_mingw_content)
        sha256s.update(rust_mingw_sha256)
    if not dlltool and _is_windows_gnu(exec_triple) and _is_windows_gnu(target_triple) and (COMPONENT.rust_mingw in components or rustc_anchor):
        dlltool = tool_label(rustc_anchor, "rust_mingw_dlltool")

    # Not all target triples are expected to have dev components
    if COMPONENT.rustc_dev in components and ctx.attr.dev_components:
        rustc_dev_sha256 = load_rustc_dev_nightly(
            ctx = ctx,
            target_triple = target_triple,
            version = version,
            iso_date = iso_date,
        )
        sha256s.update(rustc_dev_sha256)

    # Linked once every component is extracted: an archive extracted after
    # `lib/` is a link to the compiler repository would be written into that
    # repository, and lost whenever it is fetched again on its own.
    if compiler_root:
        _link_compiler_libraries(ctx, compiler_root, exec_triple)

    # One `rust_toolchain` for `target_triple`, with the companions from the
    # same release beside it.
    if ctx.attr.declare_toolchains:
        if not has_rustc or not has_std:
            fail((
                "{}: a `rust_toolchain` needs `rustc` and `rust-std`, each either in `components` or " +
                "named by `rustc_anchor` and `std_anchor`. Set `declare_toolchains = False` for " +
                "a repository which only holds components."
            ).format(ctx.name))

        stdlib_linkflags = None
        if "BAZEL_RUST_STDLIB_LINKFLAGS" in ctx.os.environ:
            stdlib_linkflags = ctx.os.environ["BAZEL_RUST_STDLIB_LINKFLAGS"].split(":")

        # With exec libc variants the tools are aliases in this repository
        # which select the compiler by the libc of the execution platform.
        tools_repository = rustc_anchor.repo_name if rustc_anchor else None
        llvm_tools_repository = llvm_tools_anchor.repo_name if llvm_tools_anchor else None
        has_llvm_tools = include_llvm_tools and (COMPONENT.llvm_tools in components or bool(llvm_tools_anchor))
        cargo_label = tool_label(cargo_anchor, "cargo")
        clippy_driver_label = tool_label(clippy_anchor, "clippy_driver_bin")
        cargo_clippy_label = tool_label(clippy_anchor, "cargo_clippy_bin")
        rustdoc_label = tool_label(rustc_anchor, "rustdoc")
        if exec_variants:
            tools = {
                "rustc": COMPONENT.rustc,
                "rustc_lib": COMPONENT.rustc,
                "rustdoc": COMPONENT.rustc,
            }
            if include_linker:
                tools["rust-lld"] = COMPONENT.rustc
            if include_objcopy:
                tools["rust-objcopy"] = COMPONENT.rustc
            if has_llvm_tools:
                tools.update({
                    "llvm_cov_bin": COMPONENT.llvm_tools,
                    "llvm_lib": COMPONENT.llvm_tools,
                    "llvm_profdata_bin": COMPONENT.llvm_tools,
                })
            if has_clippy:
                tools["cargo_clippy_bin"] = COMPONENT.clippy
                tools["clippy_driver_bin"] = COMPONENT.clippy
            if has_cargo:
                tools["cargo"] = COMPONENT.cargo
            build_components.append(BUILD_for_exec_tool_aliases(tools, exec_triple, exec_variants))
            tools_repository = None
            llvm_tools_repository = None
            cargo_label = tool_label(None, "cargo")
            clippy_driver_label = tool_label(None, "clippy_driver_bin")
            cargo_clippy_label = tool_label(None, "cargo_clippy_bin")
            rustdoc_label = tool_label(None, "rustdoc")

        build_components.append(BUILD_for_rust_toolchain(
            name = "rust_toolchain",
            exec_triple = exec_triple,
            allocator_library = ctx.attr.allocator_library,
            global_allocator_library = ctx.attr.global_allocator_library,
            dlltool = dlltool,
            target_triple = target_triple,
            stdlib_linkflags = stdlib_linkflags,
            default_edition = ctx.attr.edition,
            tools_repository = tools_repository,
            std_repository = std_anchor.repo_name if std_anchor else None,
            llvm_tools_repository = llvm_tools_repository,
            libc_variants = libc_variants,
            include_llvm_tools = has_llvm_tools,
            include_linker = include_linker,
            include_objcopy = include_objcopy,
            extra_rustc_flags = ctx.attr.extra_rustc_flags,
            extra_exec_rustc_flags = ctx.attr.extra_exec_rustc_flags,
            opt_level = ctx.attr.opt_level if ctx.attr.opt_level else None,
            strip_level = ctx.attr.strip_level if ctx.attr.strip_level else None,
            version = toolchain_version,
            channel = channel,
            iso_date = iso_date,
        ))

        # The companions accompany the `rust_toolchain` from the same release.
        # Cargo states the release itself; Clippy, rustdoc and rust-analyzer
        # take theirs from the `rust_toolchain` they derive their sysroot from.
        if has_cargo:
            build_components.append(BUILD_for_cargo_toolchain(
                name = "cargo_toolchain",
                cargo = cargo_label,
                version = toolchain_version,
                channel = channel,
                iso_date = iso_date,
            ))

        if has_clippy:
            build_components.append(BUILD_for_clippy_toolchain(
                name = "clippy_toolchain",
                clippy_driver = clippy_driver_label,
                cargo_clippy = cargo_clippy_label,
                rust_toolchain = "//:rust_toolchain",
            ))

        build_components.append(BUILD_for_rustdoc_toolchain(
            name = "rustdoc_toolchain",
            rustdoc = rustdoc_label,
            rust_toolchain = "//:rust_toolchain",
        ))

        if has_rust_analyzer:
            build_components.append(BUILD_for_rust_analyzer_toolchain(
                name = "rust_analyzer_toolchain",
                rust_analyzer = tool_label(rust_analyzer_anchor, "rust_analyzer"),
                proc_macro_srv = tool_label(rustc_anchor, "rust_analyzer_proc_macro_srv") if include_proc_macro_srv else None,
                rust_src = tool_label(rust_analyzer_anchor, "rust_src"),
                rust_toolchain = "//:rust_toolchain",
            ))

    ctx.file("WORKSPACE.bazel", """workspace(name = "{}")""".format(
        ctx.name,
    ))
    ctx.file("BUILD.bazel", "\n".join(build_components))

    # Used to locate `rust_host_tools` repositories.
    ctx.file(ctx.name, "")

    repro = {"name": ctx.name}
    for key in _RUST_TOOLCHAIN_REPOSITORY_ATTRS:
        repro[key] = getattr(ctx.attr, key)
    repro["sha256s"] = sha256s

    # Bazel <8.3.0 lacks ctx.repo_metadata
    if not hasattr(ctx, "repo_metadata"):
        return repro

    reproducible = sha256s == dict(ctx.attr.sha256s)
    return ctx.repo_metadata(
        reproducible = reproducible,
        attrs_for_reproducibility = {} if reproducible else repro,
    )

rust_toolchain_tools_repository = repository_rule(
    doc = (
        "Composes a workspace containing components of a Rust release for compiling on a given " +
        "platform to a target platform, and the toolchains assembled from them.\n" +
        "\n" +
        "By default every component is downloaded into the one repository. `components` narrows " +
        "that down so a release can be spread over several repositories which are fetched " +
        "independently: `rust_repository_set` downloads the compiler once per execution platform, " +
        "the standard library of every target triple into a repository of its own, and Cargo, " +
        "Clippy and rust-analyzer into repositories which only targets running them fetch. A " +
        "repository with `declare_toolchains` declares the `rust_toolchain` and its companions, " +
        "naming the others through `rustc_anchor`, `std_anchor`, `cargo_anchor`, `clippy_anchor`, " +
        "`llvm_tools_anchor` and `rust_analyzer_anchor`.\n" +
        "\n" +
        "The toolchains are declared to Bazel by the `toolchain_repository_hub`, which only " +
        "names this repository: it is fetched once toolchain resolution selects one of its toolchains."
    ),
    attrs = _RUST_TOOLCHAIN_REPOSITORY_ATTRS,
    implementation = _rust_toolchain_tools_repository_impl,
)

def _shared_tool_repositories(
        *,
        name,
        exec_triple,
        version,
        dlltool,
        aliases,
        compact_windows_names,
        **kwargs):
    """Declare the repositories every target triple of a toolchain shares.

    They are `<name>__rustc`, holding the compiler and the tools which run
    beside it, `<name>__llvm-tools`, `<name>__cargo`, `<name>__clippy` and
    `<name>__rust_analyzer` (rust-analyzer with the sources of the standard
    library). None declares toolchains; the repositories of the target triples
    do, pointing here.

    Args:
        name (str): The prefix of the repository names.
        exec_triple (str): The Rust-style triple the tools run on.
        version (str): The version of the release, as passed to `rust_toolchain_tools_repository`.
        dlltool (str): A `dlltool` label which replaces the one of `rust-mingw`, or `None`.
        aliases (dict[str, str]): Replacement repository names, keyed by the names declared here.
            Entries used are removed.
        compact_windows_names (bool): Whether to hash the names of repositories for Windows
            execution platforms, to avoid MAX_PATH issues.
        **kwargs: Download settings for `rust_toolchain_tools_repository` (`sha256s`, `urls`, `auth`, ...).

    Returns:
        dict[str, str]: A label at the root of each repository, keyed by `rustc`, `llvm-tools`, `cargo`, `clippy`
            and `RUST_ANALYZER_REPOSITORY`.
    """
    names = {}
    for suffix in _SHARED_REPOSITORIES:
        repository_name = "{}__{}".format(name, suffix)
        if repository_name in aliases:
            repository_name = aliases.pop(repository_name)
        elif compact_windows_names and "windows" in exec_triple:
            repository_name = "rw-{}".format(abs(hash(repository_name)))
        names[suffix] = repository_name
    repositories = {suffix: "@{}//:BUILD.bazel".format(repository_name) for suffix, repository_name in names.items()}

    for suffix, components in _SHARED_REPOSITORIES.items():
        is_compiler = suffix == COMPONENT.rustc
        rust_toolchain_tools_repository(
            name = names[suffix],
            exec_triple = exec_triple,
            target_triple = exec_triple,
            version = version,
            components = components,
            declare_toolchains = False,
            dlltool = dlltool if is_compiler else None,
            # Clippy links the compiler's libraries beside `clippy-driver`.
            rustc_anchor = None if is_compiler else repositories[COMPONENT.rustc],
            **kwargs
        )
    return repositories

def _shared_anchors(shared):
    """The anchor attributes of a toolchain repository for the shared repositories of its release."""
    return {
        "cargo_anchor": shared[COMPONENT.cargo],
        "clippy_anchor": shared[COMPONENT.clippy],
        "llvm_tools_anchor": shared[COMPONENT.llvm_tools],
        "rust_analyzer_anchor": shared[RUST_ANALYZER_REPOSITORY],
        "rustc_anchor": shared[COMPONENT.rustc],
    }

def _std_repository(*, toolchain_name, exec_triple, target_triple, version, dev_components, libc = None, **kwargs):
    """Declare the standard library repository of a target triple.

    `<toolchain_name>_std` holds the standard library of `target_triple`, the
    execution platform's included, and its `rustc-dev` with
    `dev_components`. The `rust_toolchain` in `_tools` names it beside the
    compiler repository, so a build fetches the two in parallel rather than
    one after the other. A toolchain selecting between libc variants has one
    per libc, `<toolchain_name>__<libc>_std`.

    Args:
        toolchain_name (str): The name of the toolchain, without the `_tools` suffix.
        exec_triple (str): The Rust-style triple the tools run on.
        target_triple (str): The Rust-style triple the toolchain builds for.
        version (str): The version of the release, as passed to `rust_toolchain_tools_repository`.
        dev_components (bool): Whether to download `rustc-dev` for `target_triple`.
        libc (str, optional): The libc `target_triple` links, for a variant of a toolchain selecting
            between them.
        **kwargs: Download settings for `rust_toolchain_tools_repository` (`sha256s`, `urls`, `auth`, ...).

    Returns:
        str: A label at the root of the repository, for `std_anchor`.
    """
    std_repo_name = "{}__{}_std".format(toolchain_name, libc) if libc else "{}_std".format(toolchain_name)
    rust_toolchain_tools_repository(
        name = std_repo_name,
        exec_triple = exec_triple,
        target_triple = target_triple,
        version = version,
        components = STD_COMPONENTS,
        declare_toolchains = False,
        dev_components = dev_components,
        **kwargs
    )
    return "@{}//:BUILD.bazel".format(std_repo_name)

_RUSTFMT_TOOLCHAIN_TOOLS_ATTRS = {
    "auth": attr.string_dict(
        doc = (
            "Auth object compatible with repository_ctx.download to use when downloading files. " +
            "See [repository_ctx.download](https://docs.bazel.build/versions/main/skylark/lib/repository_ctx.html#download) for more details."
        ),
    ),
    "auth_patterns": attr.string_dict(
        doc = "Override mapping of hostnames to authorization patterns; mirrors the eponymous attribute from http_archive",
    ),
    "exec_triple": attr.string(
        doc = "The Rust-style triple Rustfmt is expected to run on.",
        mandatory = True,
    ),
    "netrc": attr.string(
        doc = ".netrc file to use for authentication; mirrors the eponymous attribute from http_archive",
    ),
    "sha256s": attr.string_dict(
        doc = "A dict associating tool subdirectories to sha256 hashes. See [rust_register_toolchains](#rust_register_toolchains) for more details.",
    ),
    "urls": attr.string_list(
        doc = "A list of mirror urls containing the tools from the Rust-lang static file server. These must contain the '{}' used to substitute the tool being fetched (using .format).",
        default = DEFAULT_STATIC_RUST_URL_TEMPLATES,
    ),
    "version": attr.string(
        doc = "The version of the tool among \"nightly\", \"beta\" with an iso date, or an exact version.",
        mandatory = True,
    ),
}

def _rustfmt_toolchain_tools_repository_impl(repository_ctx):
    sha256s = dict(repository_ctx.attr.sha256s)
    repository_ctx.file("WORKSPACE.bazel", """workspace(name = "{}")""".format(
        repository_ctx.name,
    ))

    include_linker = True
    iso_date = None
    version = repository_ctx.attr.version
    version_array = version.split("/")
    if len(version_array) > 1:
        version = version_array[0]
        iso_date = version_array[1]

    exec_triple = triple(repository_ctx.attr.exec_triple)

    rustc_content, rustc_sha256 = load_rust_compiler(
        ctx = repository_ctx,
        iso_date = iso_date,
        target_triple = exec_triple,
        version = version,
        include_linker = include_linker,
    )
    rustfmt_content, rustfmt_sha256 = load_rustfmt(
        ctx = repository_ctx,
        iso_date = iso_date,
        target_triple = exec_triple,
        version = version,
    )

    build_contents = [
        rustc_content,
        rustfmt_content,
        BUILD_for_rustfmt_toolchain(
            name = "rustfmt_toolchain",
            rustfmt = "//:rustfmt_bin",
            rustc = "//:rustc",
            rustc_lib = "//:rustc_lib",
        ),
    ]
    sha256s.update(rustc_sha256 | rustfmt_sha256)

    repository_ctx.file("BUILD.bazel", "\n".join(build_contents))
    repository_ctx.file("WORKSPACE.bazel", """workspace(name = "{}")""".format(
        repository_ctx.name,
    ))

    repro = {"name": repository_ctx.name}
    for key in _RUSTFMT_TOOLCHAIN_TOOLS_ATTRS:
        repro[key] = getattr(repository_ctx.attr, key)
    repro["sha256s"] = sha256s

    # Bazel <8.3.0 lacks ctx.repo_metadata
    if not hasattr(repository_ctx, "repo_metadata"):
        return repro

    reproducible = sha256s == dict(repository_ctx.attr.sha256s)
    return repository_ctx.repo_metadata(
        reproducible = reproducible,
        attrs_for_reproducibility = {} if reproducible else repro,
    )

rustfmt_toolchain_tools_repository = repository_rule(
    doc = "Fetches rustfmt toolchain components.",
    attrs = _RUSTFMT_TOOLCHAIN_TOOLS_ATTRS,
    implementation = _rustfmt_toolchain_tools_repository_impl,
)

# The repository naming the Rust version the registered toolchains use, see
# `//rust/private:versions_repository.bzl`. `crate_universe` reads it to pick
# the `rustc --print=cfg` tables it resolves against.
RUST_VERSIONS_REPOSITORY_NAME = "rules_rust_versions"

def host_cargo_repository_name(exec_triple):
    """The repository holding the Cargo of `exec_triple`'s stable toolchain and nothing else of it.

    `rust_repository_set` spreads a release over per-component repositories;
    `<name>__stable__cargo` is the one `crate_universe` resolves with on a host
    of `exec_triple`. The name is fixed so `MODULE.bazel` can list it in
    `use_repo`; `declare_host_cargo_repositories` declares it when no stable
    toolchain was registered for the platform.

    Args:
        exec_triple (str): The Rust-style triple of the host.

    Returns:
        str: The repository name.
    """
    if exec_triple not in DEFAULT_TOOLCHAIN_TRIPLES:
        fail("rules_rust has no toolchain repositories for the host platform `{}`".format(exec_triple))
    return "{}__stable__cargo".format(DEFAULT_TOOLCHAIN_TRIPLES[exec_triple])

def host_cargo_aliases(exec_triples):
    """Aliases pinning the stable Cargo repositories of `exec_triples` to their plain names.

    `rust_repository_set` hashes the names of Windows repositories to stay
    under the path length limit; `crate_universe` reads these by name, so they
    keep it.

    Args:
        exec_triples (list[str]): Host platforms whose stable toolchain is registered.

    Returns:
        dict[str, str]: Identity aliases for `rust_register_toolchains`.
    """
    return {host_cargo_repository_name(triple): host_cargo_repository_name(triple) for triple in exec_triples}

def declare_host_cargo_repositories(*, exec_triples, sha256s, urls = DEFAULT_STATIC_RUST_URL_TEMPLATES):
    """Declares the stable Cargo repository of each of `exec_triples`.

    For host platforms whose stable toolchain `rust_register_toolchains` did
    not register. The repository holds Cargo alone, at rules_rust's default
    Rust version, under the name `host_cargo_repository_name` gives, so
    `crate_universe` can resolve whether or not the root module registers a
    stable toolchain. A module extension cannot ask whether a repository
    exists, so the caller passes only the platforms which lack one.

    Args:
        exec_triples (list[str]): The host platforms.
        sha256s (dict): Known sha256s of tool archives.
        urls (list, optional): Mirror url templates for the Rust-lang static file server.
    """
    for exec_triple in exec_triples:
        rust_toolchain_tools_repository(
            name = host_cargo_repository_name(exec_triple),
            exec_triple = exec_triple,
            target_triple = exec_triple,
            version = rust_common.default_version,
            components = CARGO_COMPONENTS,
            declare_toolchains = False,
            sha256s = sha256s,
            urls = urls,
        )

# The libc of a Linux ABI by its prefix: `gnu`, `gnueabi`, `gnueabihf`,
# `gnuabi64` and `gnux32` link glibc; `musl`, `musleabi`, `musleabihf` and
# `muslabi64` link musl.
_LINUX_LIBC_BY_ABI_PREFIX = {"gnu": "glibc", "musl": "musl"}

def _linux_libc_variant(target_triple):
    """Splits a Linux triple into the toolchain it belongs to and the libc it links.

    Args:
        target_triple (str): A Rust-style target triple.

    Returns:
        struct: `group`, the triple without its libc (`x86_64-unknown-linux`,
            `arm-unknown-linux-eabihf`), and `libc` (`glibc` or `musl`); or `None`
            for a triple without a libc variant.
    """
    parsed = triple(target_triple)
    if parsed.system != "linux" or not parsed.abi:
        return None
    for prefix, libc in _LINUX_LIBC_BY_ABI_PREFIX.items():
        if parsed.abi.startswith(prefix):
            group = "{}-{}-{}".format(parsed.arch, parsed.vendor, parsed.system)
            suffix = parsed.abi[len(prefix):]
            if suffix:
                group += "-" + suffix
            return struct(group = group, libc = libc)
    return None

# The Linux CPUs Rust ships host tools (`rustc`, Cargo, Clippy, the LLVM tools)
# for with musl as well as glibc, per the release manifests; s390x has glibc
# host tools only.
_MUSL_HOST_TOOLS_CPUS = ["aarch64", "loongarch64", "powerpc64le", "riscv64gc", "x86_64"]

def linux_exec_libc_variants(exec_triple):
    """The exec triples a Linux toolchain provides its tools for, keyed by libc.

    The default toolchain of a Linux execution platform selects its compiler by
    the libc the platform declares (see `//rust/private/libc`), so it carries the tools
    of both libcs where Rust ships them.

    Args:
        exec_triple (str): The Rust-style triple the toolchain runs on.

    Returns:
        dict: `glibc` and `musl` mapped to their exec triples, or empty for an
            execution platform without libc variants.
    """
    variant = _linux_libc_variant(exec_triple)
    if not variant:
        return {}
    parsed = triple(exec_triple)
    variants = {variant.libc: exec_triple}
    for libc in _LINUX_LIBC_BY_ABI_PREFIX.values():
        if libc != variant.libc and (libc == "glibc" or parsed.arch in _MUSL_HOST_TOOLS_CPUS):
            variants[libc] = sibling_libc_triple(parsed, libc)
    return variants

def _libc_free_constraints(target_triple):
    """The constraints of a triple without its libc: those its glibc and musl variants share.

    A toolchain which picks the libc by the platform, for its target as well as
    its execution platform, matches platforms of either libc. Which constraint
    stands for the libc, if any, is known to `triple_mappings.bzl` alone, so it
    is found by comparing the triple with its other libc variant.

    Args:
        target_triple (str): A Rust-style triple.

    Returns:
        list: The constraint labels, those of `triple_to_constraint_set` for a triple
            without libc variants.
    """
    constraints = triple_to_constraint_set(target_triple)
    variant = _linux_libc_variant(target_triple)
    if not variant:
        return constraints
    other = [libc for libc in _LINUX_LIBC_BY_ABI_PREFIX.values() if libc != variant.libc][0]
    sibling = triple_to_constraint_set(sibling_libc_triple(triple(target_triple), other))
    return [c for c in constraints if c in sibling]

def _get_toolchain_repositories(
        *,
        name,
        exec_triple,
        extra_target_triples,
        versions,
        fallback_target_compatible_with,
        compact_windows_names,
        aliases,
        libc_variants = False,
        platforms_contrib_constraints = False):
    """Compute the set of toolchain repository structs for the given parameters.

    With `libc_variants`, the glibc and musl triples of one Linux CPU make up a
    single toolchain which picks its standard library by the libc of the target
    platform (see `//rust/private/libc`). It is named after the triple without its libc,
    e.g. `x86_64-unknown-linux`, and its `target_triple` is the variant used for
    platforms declaring no libc: the one of the execution platform, else glibc.
    The execution platform's own CPU gets both libcs without being asked, as its
    toolchain also runs on both; other CPUs get the variants in
    `extra_target_triples`.

    Args:
        name (str): The prefix of the toolchain names.
        exec_triple (str): The Rust-style triple the tools run on.
        extra_target_triples (list or dict): Further target triples, optionally mapped to their
            `target_compatible_with` constraints.
        versions (list): The toolchain versions, one per channel.
        fallback_target_compatible_with (list): Constraints for triples without their own, or `None`
            to derive them from the triple.
        compact_windows_names (bool): Whether to hash the names of toolchains for Windows execution
            platforms, to avoid MAX_PATH issues.
        aliases (dict): Replacement toolchain names, keyed by the names computed here. Entries used
            are removed.
        libc_variants (bool): Whether to merge the Linux libc variants of a CPU into one toolchain.
        platforms_contrib_constraints (bool): Whether the constraints derived from a triple include
            those of `platforms_contrib`, see `triple_to_constraint_set`.

    Returns:
        list: A struct per toolchain with `name`, `target_triple`, `channel`,
            `target_constraints` and `libc_variants` (the variant triples keyed by libc, or
            empty).
    """
    extra_target_triples_list = extra_target_triples.keys() if type(extra_target_triples) == "dict" else extra_target_triples

    # Parse all provided versions while checking for duplicates
    channels = {}
    for version in versions:
        if version.startswith(("beta", "nightly")):
            channel, _, _ = version.partition("/")
        else:
            channel = "stable"

        if channel in channels:
            fail("Duplicate {} channels provided for {}: {}".format(channel, name, versions))

        channels.update({channel: struct(
            name = channel,
            version = version,
        )})

    def target_constraints(target_triple):
        if type(extra_target_triples) == "dict" and target_triple in extra_target_triples:
            return extra_target_triples[target_triple]
        elif fallback_target_compatible_with != None:
            return fallback_target_compatible_with
        elif libc_variants:
            return _libc_free_constraints(target_triple)
        return triple_to_constraint_set(target_triple, platforms_contrib = platforms_contrib_constraints)

    # The execution platform's toolchain runs on both libcs of its CPU (see
    # `linux_exec_libc_variants`), so it builds for both as well.
    target_triples = [exec_triple] + extra_target_triples_list
    if libc_variants:
        target_triples += linux_exec_libc_variants(exec_triple).values()

    # The triples of each toolchain, keyed by libc; `None` for a toolchain
    # without libc variants.
    groups = {}
    for target_triple in depset(target_triples).to_list():
        variant = _linux_libc_variant(target_triple) if libc_variants else None
        if variant:
            groups.setdefault(variant.group, {})[variant.libc] = target_triple
        else:
            groups[target_triple] = {None: target_triple}

    exec_variant = _linux_libc_variant(exec_triple) if libc_variants else None

    toolchain_repos = {}
    for group, variants in groups.items():
        if None in variants:
            default_triple = variants[None]
            variants = {}
        elif exec_variant and exec_variant.libc in variants:
            default_triple = variants[exec_variant.libc]
        elif "glibc" in variants:
            default_triple = variants["glibc"]
        else:
            default_triple = variants.values()[0]

        # A toolchain selecting its libc by the platform carries the
        # constraints its variants share.
        constraints = target_constraints(default_triple)
        for variant_triple in variants.values():
            constraints = [c for c in constraints if c in target_constraints(variant_triple)]

        # Define toolchains for each requested version
        for channel in channels.values():
            # Check if this toolchain is requested to be aliased.
            full_name = "{}__{}__{}".format(name, group, channel.name)
            if full_name in aliases:
                full_name = aliases.pop(full_name)
            elif compact_windows_names and "windows" in exec_triple:
                full_name = "rw-{}".format(abs(hash(full_name)))

            toolchain_repo = struct(
                name = full_name,
                target_triple = default_triple,
                channel = channel,
                target_constraints = constraints,
                libc_variants = variants,
            )

            if full_name in toolchain_repos:
                fail("Duplicate toolchain name of {} found in Rust toolchain repositories:\n{}\n{}".format(
                    full_name,
                    toolchain_repos[full_name],
                    toolchain_repo,
                ))

            toolchain_repos[full_name] = toolchain_repo

    return toolchain_repos.values()

def _get_flags_for_triple(name, flags, target_triple):
    """Infer toolchain-specific flags depending on the type (list, dict, optional)."""
    if flags == None:
        return None
    elif type(flags) == "list":
        return flags
    elif type(flags) == "dict":
        return flags.get(target_triple)
    else:
        fail(name + " should be a list or a dict")

def rust_repository_set(
        *,
        name,
        versions,
        exec_triple,
        target_settings = [],
        allocator_library = None,
        global_allocator_library = None,
        dlltool = None,
        extra_target_triples = {},
        edition = None,
        dev_components = False,
        extra_rustc_flags = None,
        extra_exec_rustc_flags = None,
        opt_level = None,
        strip_level = None,
        sha256s = None,
        urls = DEFAULT_STATIC_RUST_URL_TEMPLATES,
        auth = None,
        netrc = None,
        auth_patterns = None,
        exec_compatible_with = None,
        default_target_compatible_with = None,
        aliases = {},
        compact_windows_names = _COMPACT_WINDOWS_NAMES,
        libc_variants = False,
        platforms_contrib_constraints = False):
    """Assembles the repositories for the given toolchain params and returns the details \
    the hub needs to declare their toolchains.

    Per channel in `versions`, the release is spread over `<name>__<channel>__rustc` (the compiler
    and the tools beside it, shared by every target triple), `<name>__<channel>__cargo`,
    `<name>__<channel>__clippy` and `<name>__<channel>__rust_analyzer` (fetched only by targets
    running Cargo, Clippy or rust-analyzer), `<name>__<channel>__llvm-tools` (fetched only under
    `bazel coverage`), and per target triple `<name>__<target_triple>__<channel>_std`, its standard
    library, fetched in parallel with the compiler, and `<name>__<target_triple>__<channel>_tools`,
    the toolchain declarations.

    With `libc_variants`, the glibc and musl triples of one Linux CPU make up a single toolchain,
    `<name>__<triple without libc>__<channel>`, which selects its standard library by the libc of
    the target platform; see `_get_toolchain_repositories`. Each of its libcs has a standard library
    repository of its own, `<name>__<triple without libc>__<channel>__<libc>_std`, fetched only
    once a platform selects it.

    Args:
        name (str): The name of the generated repository
        versions (list, optional): A list of toolchain versions to download. This parameter only accepts one versions
            per channel. E.g. `["1.65.0", "nightly/2022-11-02", "beta/2020-12-30"]`.
        exec_triple (str): The Rust-style target that this compiler runs on
        target_settings (list of labels as strings, optional): A list of config_settings that must be satisfied by the target configuration in order for this set of toolchains to be selected during toolchain resolution.
        allocator_library (str, optional): Target that provides allocator functions when rust_library targets are
            embedded in a cc_binary.
        global_allocator_library (str, optional): Target that provides allocator functions a global allocator is used with cc_common.link.
        dlltool (str, optional): Target that provides the `dlltool` binary used to generate import libraries. Defaults to the `dlltool.exe` shipped in `rust-mingw` when both the exec and target triples are `*-pc-windows-gnu`. See `rust_toolchain.dlltool`.
        extra_target_triples (list or map, optional): Additional rust-style targets that this set of
            toolchains should support. If a map, values should be (optional) target_compatible_with lists for that particular target triple.
        edition (str, optional): The rust edition to be used by default (2015, 2018, or 2021). If absent, every rule is
            required to specify its `edition` attribute.
        dev_components (bool, optional): Whether to download the rustc-dev components.
            Requires version to be "nightly".
        extra_rustc_flags (dict, list, optional): Dictionary of target triples to list of extra flags to pass to rustc in non-exec configuration.
        extra_exec_rustc_flags (dict, list, optional): Dictionary of target triples to list of extra flags to pass to rustc in exec configuration.
        opt_level (dict, dict, optional): Dictionary of target triples to optimization config.
        strip_level (dict, dict, optional): Dictionary of target triples to strip config.
        sha256s (str, optional): A dict associating tool subdirectories to sha256 hashes. See
            [rust_register_toolchains](#rust_register_toolchains) for more details.
        urls (list, optional): A list of mirror urls containing the tools from the Rust-lang static file server. These
            must contain the '{}' used to substitute the tool being fetched (using .format).
        auth (dict): Auth object compatible with repository_ctx.download to use when downloading files.
            See [repository_ctx.download](https://docs.bazel.build/versions/main/skylark/lib/repository_ctx.html#download) for more details.
        netrc (str, optional): .netrc file to use for authentication; mirrors the eponymous attribute from http_archive
        auth_patterns (dict, optional): Override mapping of hostnames to authorization patterns; mirrors the eponymous attribute from http_archive
        exec_compatible_with (list, optional): A list of constraints for the execution platform for this toolchain.
        default_target_compatible_with (list, optional): A list of constraints for the target platform for this toolchain when the exec platform is the same as the target platform.
        aliases (dict): Replacement names to use for toolchains created by this macro.
        compact_windows_names (bool): Whether or not to produce compact repository names for windows
            toolchains. This is to avoid MAX_PATH issues.
        libc_variants (bool): Whether to merge the Linux libc variants of a CPU into one toolchain.
        platforms_contrib_constraints (bool): Whether the constraints derived from a triple include
            those of `platforms_contrib`, so that a `gnu` and a `musl` toolchain of one CPU stop
            matching the same platforms. See `triple_to_constraint_set`.

    Returns:
        dict[str, dict]: A dict of information about all generated toolchains.
    """

    all_toolchain_details = {}
    shared_by_channel = {}
    variant_shared_by_channel = {}
    exec_variants = linux_exec_libc_variants(exec_triple) if libc_variants else {}
    for toolchain in _get_toolchain_repositories(
        name = name,
        exec_triple = exec_triple,
        extra_target_triples = extra_target_triples,
        versions = versions,
        fallback_target_compatible_with = default_target_compatible_with,
        aliases = aliases,
        compact_windows_names = compact_windows_names,
        libc_variants = libc_variants,
        platforms_contrib_constraints = platforms_contrib_constraints,
    ):
        # The compiler, Cargo, Clippy and rust-analyzer of a release are the
        # same for every target triple: `<name>__<channel>__rustc` and
        # friends, declared once.
        if toolchain.channel.name not in shared_by_channel:
            shared_by_channel[toolchain.channel.name] = _shared_tool_repositories(
                name = "{}__{}".format(name, toolchain.channel.name),
                exec_triple = exec_triple,
                version = toolchain.channel.version,
                dlltool = dlltool,
                aliases = aliases,
                compact_windows_names = compact_windows_names,
                sha256s = sha256s,
                urls = urls,
                auth = auth,
                netrc = netrc,
                auth_patterns = auth_patterns,
            )
        shared = shared_by_channel[toolchain.channel.name]

        # The compilers for the other libcs of the execution platform, also
        # declared once per channel and only fetched by execution platforms
        # declaring that libc.
        if toolchain.channel.name not in variant_shared_by_channel:
            variant_shared_by_channel[toolchain.channel.name] = {}
            for libc, variant_exec_triple in exec_variants.items():
                if variant_exec_triple == exec_triple:
                    continue
                variant_shared_by_channel[toolchain.channel.name][libc] = _shared_tool_repositories(
                    name = "{}__{}__{}".format(name, toolchain.channel.name, libc),
                    exec_triple = variant_exec_triple,
                    version = toolchain.channel.version,
                    dlltool = dlltool,
                    aliases = aliases,
                    compact_windows_names = compact_windows_names,
                    sha256s = sha256s,
                    urls = urls,
                    auth = auth,
                    netrc = netrc,
                    auth_patterns = auth_patterns,
                )
        variant_shared = variant_shared_by_channel[toolchain.channel.name]
        exec_anchors = {}
        for libc, variant_exec_triple in exec_variants.items():
            repositories = shared if variant_exec_triple == exec_triple else variant_shared[libc]
            for component in (COMPONENT.rustc, COMPONENT.cargo, COMPONENT.clippy, COMPONENT.llvm_tools):
                exec_anchors[repositories[component]] = "{}/{}".format(libc, component)

        variant_triples = toolchain.libc_variants.values() if toolchain.libc_variants else [toolchain.target_triple]

        # Flags and levels belong to the toolchain, so its libc variants must agree on them.
        def for_triple(attr_name, value, target_triple):
            if attr_name in ("opt_level", "strip_level"):
                return value.get(target_triple) if value != None else None
            return _get_flags_for_triple(attr_name, value, target_triple)

        per_toolchain = {}
        for attr_name, value in {
            "extra_exec_rustc_flags": extra_exec_rustc_flags,
            "extra_rustc_flags": extra_rustc_flags,
            "opt_level": opt_level,
            "strip_level": strip_level,
        }.items():
            per_toolchain[attr_name] = for_triple(attr_name, value, toolchain.target_triple)
            for variant_triple in variant_triples:
                if for_triple(attr_name, value, variant_triple) != per_toolchain[attr_name]:
                    fail("{}: `{}` differs between the libc variants {} of the `{}` toolchain. Configure them through `repository_set` instead.".format(
                        name,
                        attr_name,
                        variant_triples,
                        toolchain.name,
                    ))

        if exec_compatible_with != None:
            tc_exec_compatible_with = exec_compatible_with
        elif libc_variants:
            # The tools select the compiler by the libc of the execution platform.
            tc_exec_compatible_with = _libc_free_constraints(exec_triple)
        else:
            tc_exec_compatible_with = triple_to_constraint_set(exec_triple, platforms_contrib = platforms_contrib_constraints)
        tc_target_compatible_with = toolchain.target_constraints if toolchain.target_constraints != None else triple_to_constraint_set(toolchain.target_triple, platforms_contrib = platforms_contrib_constraints)

        # Every target triple has a standard library repository of its own; the
        # one of a libc variant is only fetched once a platform selects it.
        libc_by_triple = {variant_triple: libc for libc, variant_triple in toolchain.libc_variants.items()}
        std_anchors = {
            variant_triple: _std_repository(
                toolchain_name = toolchain.name,
                libc = libc_by_triple.get(variant_triple),
                exec_triple = exec_triple,
                target_triple = variant_triple,
                version = toolchain.channel.version,
                dev_components = dev_components,
                sha256s = sha256s,
                urls = urls,
                auth = auth,
                netrc = netrc,
                auth_patterns = auth_patterns,
            )
            for variant_triple in variant_triples
        }

        tools_repo_name = "{}_tools".format(toolchain.name)
        rust_toolchain_tools_repository(
            name = tools_repo_name,
            exec_triple = exec_triple,
            allocator_library = allocator_library,
            global_allocator_library = global_allocator_library,
            dlltool = dlltool,
            target_triple = toolchain.target_triple,
            version = toolchain.channel.version,
            edition = edition,
            extra_rustc_flags = per_toolchain["extra_rustc_flags"],
            extra_exec_rustc_flags = per_toolchain["extra_exec_rustc_flags"],
            opt_level = per_toolchain["opt_level"],
            strip_level = per_toolchain["strip_level"],
            sha256s = sha256s,
            urls = urls,
            auth = auth,
            netrc = netrc,
            auth_patterns = auth_patterns,
            std_anchor = std_anchors[toolchain.target_triple],
            libc_variants = toolchain.libc_variants,
            libc_std_anchors = {std_anchors[variant_triple]: libc for libc, variant_triple in toolchain.libc_variants.items()},
            exec_libc_anchors = exec_anchors,
            # Every component is in a repository of its own.
            components = [],
            **_shared_anchors(shared)
        )

        tools_toolchain_label = "@{}//:rust_toolchain".format(tools_repo_name)
        toolchain_type = "@rules_rust//rust:toolchain"
        companion_labels = _companion_toolchain_labels(tools_repo_name)

        # A repository set is the escape hatch: its toolchains carry exactly the
        # constraints and settings it was given, neither the channel setting nor
        # the libc setting of the default toolchains. A set which only provides,
        # say, a nightly resolves without `--@rules_rust//rust/toolchain/channel=nightly`,
        # and modules rely on that.
        all_toolchain_details[toolchain.name] = {
            "exec_compatible_with": tc_exec_compatible_with,
            "name": toolchain.name,
            "target_compatible_with": tc_target_compatible_with,
            "target_settings": target_settings,
            "toolchain_type": toolchain_type,
            "tools_toolchain_label": tools_toolchain_label,
        }

        for companion, companion_type in COMPANION_TOOLCHAIN_TYPES.items():
            companion_name = _companion_hub_name(toolchain.name, companion)
            all_toolchain_details[companion_name] = {
                "exec_compatible_with": tc_exec_compatible_with,
                "name": companion_name,
                "target_compatible_with": tc_target_compatible_with,
                "target_settings": target_settings,
                "toolchain_type": companion_type,
                "tools_toolchain_label": companion_labels[companion],
            }

    return all_toolchain_details
