"""Utility macros for use in rules_rust repository rules"""

load(
    "@bazel_tools//tools/build_defs/repo:utils.bzl",
    "read_netrc",
    "read_user_netrc",
    "use_netrc",
)
load(
    "//rust/platform:triple_mappings.bzl",
    "system_to_binary_ext",
    "system_to_dylib_ext",
    "system_to_staticlib_ext",
    "system_to_stdlib_linkflags",
)
load("//rust/private:known_shas.bzl", "FILE_KEY_TO_SHA")
load(":channel_manifest.bzl", "archive_extension", "manifest_urls", "parse_manifest")
load(":common.bzl", "DEFAULT_NIGHTLY_ISO_DATE")
load(":semver.bzl", "semver")

DEFAULT_TOOLCHAIN_NAME_PREFIX = "toolchain_for"

# `.tar.xz` at the Rust project's request, see
# https://github.com/bazelbuild/rules_rust/pull/2399: the gzip archives are
# larger to serve and may stop being published. `urls` picks a mirror or the
# other format.
DEFAULT_STATIC_RUST_URL_TEMPLATES = ["https://static.rust-lang.org/dist/{}.tar.xz"]
DEFAULT_NIGHTLY_VERSION = "nightly/{}".format(DEFAULT_NIGHTLY_ISO_DATE)

# Toolchains are cheap to declare so we can add common target platforms here
# to make cross-compilation likelier to work out of the box.
# TODO(zbarsky): Should we register even more?
DEFAULT_EXTRA_TARGET_TRIPLES = [
    "aarch64-apple-darwin",
    "aarch64-unknown-linux-gnu",
    "x86_64-apple-darwin",
    "x86_64-unknown-linux-gnu",
    "wasm32-unknown-unknown",
    "wasm32-wasip1",
    "wasm32-wasip2",
]

TINYJSON_KWARGS = dict(
    name = "rules_rust_tinyjson",
    sha256 = "9ab95735ea2c8fd51154d01e39cf13912a78071c2d89abc49a7ef102a7dd725a",
    url = "https://static.crates.io/crates/tinyjson/tinyjson-2.5.1.crate",
    strip_prefix = "tinyjson-2.5.1",
    type = "tar.gz",
    build_file = "@rules_rust//util/process_wrapper:BUILD.tinyjson.bazel",
)

_build_file_for_compiler_template = """\
filegroup(
    name = "rustc",
    srcs = ["bin/rustc{binary_ext}"],
    visibility = ["//visibility:public"],
)

filegroup(
    name = "rustc_lib",
    srcs = glob(
        [
            "bin/*{dylib_ext}",
            "lib/*{dylib_ext}*",
            "lib/rustlib/{target_triple}/bin/*{dylib_ext}",
            "lib/rustlib/{target_triple}/codegen-backends/*{dylib_ext}",
            "lib/rustlib/{target_triple}/lib/*{dylib_ext}*",
            "lib/rustlib/{target_triple}/lib/*.rmeta",
        ],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "rustdoc",
    srcs = ["bin/rustdoc{binary_ext}"],
    visibility = ["//visibility:public"],
)
"""

_build_file_for_linker_template = """\
filegroup(
    name = "rust-lld",
    srcs = ["lib/rustlib/{target_triple}/bin/rust-lld{binary_ext}"],
    data = glob(
        include = [
            "lib/rustlib/{target_triple}/bin/*-ld{binary_ext}",
            "lib/rustlib/{target_triple}/bin/gcc-ld/*",
        ],
        exclude = [
            "lib/rustlib/{target_triple}/bin/rust-lld{binary_ext}",
        ],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)
"""

_build_file_for_objcopy_template = """\
filegroup(
    name = "rust-objcopy",
    srcs = glob(
        ["lib/rustlib/{target_triple}/bin/rust-objcopy{binary_ext}"],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_compiler(target_triple, include_linker = False, include_objcopy = False, include_proc_macro_srv = False):
    """Emits a BUILD file the compiler archive.

    Args:
        target_triple (struct): The triple of the target platform
        include_linker (bool): Whether to generate targets for linkers.
        include_objcopy (bool): Whether to generate targets for rust-objcopy.
        include_proc_macro_srv (bool): Whether to generate a target for rust-analyzer's proc-macro
            server, which the `rustc` archive carries in `libexec/` from Rust 1.64.0.

    Returns:
        str: The contents of a BUILD file
    """
    content = [_build_file_for_compiler_template.format(
        binary_ext = system_to_binary_ext(target_triple.system),
        staticlib_ext = system_to_staticlib_ext(target_triple.system, target_triple.abi),
        dylib_ext = system_to_dylib_ext(target_triple.system),
        target_triple = target_triple.str,
    )]

    if include_proc_macro_srv:
        content.append(_build_file_for_rust_analyzer_proc_macro_srv.format(
            binary_ext = system_to_binary_ext(target_triple.system),
        ))

    if include_linker:
        content.append(
            _build_file_for_linker_template.format(
                binary_ext = system_to_binary_ext(target_triple.system),
                staticlib_ext = system_to_staticlib_ext(target_triple.system, target_triple.abi),
                dylib_ext = system_to_dylib_ext(target_triple.system),
                target_triple = target_triple.str,
            ),
        )

    if include_objcopy:
        content.append(
            _build_file_for_objcopy_template.format(
                binary_ext = system_to_binary_ext(target_triple.system),
                target_triple = target_triple.str,
            ),
        )

    return "\n".join(content)

_build_file_for_cargo_template = """\
filegroup(
    name = "cargo",
    srcs = ["bin/cargo{binary_ext}"],
    visibility = ["//visibility:public"],
)"""

def BUILD_for_cargo(target_triple):
    """Emits a BUILD file the cargo archive.

    Args:
        target_triple (struct): The triple of the target platform

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_cargo_template.format(
        binary_ext = system_to_binary_ext(target_triple.system),
    )

_build_file_for_rust_analyzer_template = """\
filegroup(
    name = "rust_analyzer",
    srcs = ["bin/rust-analyzer{binary_ext}"],
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_rust_analyzer(target_triple):
    """Emits a BUILD file for the rust-analyzer archive.

    Args:
        target_triple (struct): The triple of the target platform

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_rust_analyzer_template.format(
        binary_ext = system_to_binary_ext(target_triple.system),
    )

_build_file_for_rustfmt_template = """\
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")

filegroup(
    name = "rustfmt_bin",
    srcs = ["bin/rustfmt{binary_ext}"],
    visibility = ["//visibility:public"],
)

sh_binary(
    name = "rustfmt",
    srcs = [":rustfmt_bin"],
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_rustfmt(target_triple):
    """Emits a BUILD file the rustfmt archive.

    Args:
        target_triple (struct): The triple of the target platform

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_rustfmt_template.format(
        binary_ext = system_to_binary_ext(target_triple.system),
    )

# rust-analyzer's proc-macro server, part of the `rustc` archive. It lives in
# `libexec/` beside the compiler's `lib/`, whose libraries it loads.
_build_file_for_rust_analyzer_proc_macro_srv = """\
filegroup(
    name = "rust_analyzer_proc_macro_srv",
    srcs = ["libexec/rust-analyzer-proc-macro-srv{binary_ext}"],
    visibility = ["//visibility:public"],
)
"""

_build_file_for_clippy_template = """\
filegroup(
    name = "clippy_driver_bin",
    srcs = ["bin/clippy-driver{binary_ext}"],
    visibility = ["//visibility:public"],
)
filegroup(
    name = "cargo_clippy_bin",
    srcs = ["bin/cargo-clippy{binary_ext}"],
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_clippy(target_triple):
    """Emits a BUILD file the clippy archive.

    Args:
        target_triple (struct): The triple of the target platform

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_clippy_template.format(
        binary_ext = system_to_binary_ext(target_triple.system),
    )

_build_file_for_llvm_tools = """\
filegroup(
    name = "llvm_lib",
    srcs = glob(
      [
        "lib/rustlib/{target_triple}/lib/libLLVM*.so*",
        "lib/rustlib/{target_triple}/lib/libLLVM*.dylib",
      ],
      allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "llvm_cov_bin",
    srcs = ["lib/rustlib/{target_triple}/bin/llvm-cov{binary_ext}"],
    visibility = ["//visibility:public"],
)

filegroup(
    name = "llvm_profdata_bin",
    srcs = ["lib/rustlib/{target_triple}/bin/llvm-profdata{binary_ext}"],
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_llvm_tools(target_triple):
    """Emits a BUILD file the llvm-tools binaries.

    Args:
        target_triple (struct): The triple of the target platform

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_llvm_tools.format(
        binary_ext = system_to_binary_ext(target_triple.system),
        target_triple = target_triple.str,
    )

_build_file_for_rust_mingw = """\
filegroup(
    name = "rust_mingw_dlltool",
    srcs = ["lib/rustlib/{target_triple}/bin/self-contained/dlltool.exe"],
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_rust_mingw(target_triple):
    """Emits a BUILD file for the rust-mingw binaries.

    Args:
        target_triple (struct): The triple of the exec platform

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_rust_mingw.format(
        target_triple = target_triple.str,
    )

_build_file_for_stdlib_template = """\
load("@rules_rust//rust:toolchain.bzl", "rust_stdlib_filegroup")

rust_stdlib_filegroup(
    name = "rust_std-{target_triple}",
    srcs = glob(
        [
            "lib/rustlib/{target_triple}/lib/*.o",
            "lib/rustlib/{target_triple}/lib/*.rlib",
            "lib/rustlib/{target_triple}/lib/*.rmeta",
            "lib/rustlib/{target_triple}/lib/*{dylib_ext}*",
            "lib/rustlib/{target_triple}/lib/*{staticlib_ext}",
            "lib/rustlib/{target_triple}/lib/self-contained/**",
        ],
        # Some patterns (e.g. `lib/*.a`) don't match anything, see https://github.com/bazelbuild/rules_rust/pull/245
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

# For legacy support
alias(
    name = "rust_lib-{target_triple}",
    actual = "rust_std-{target_triple}",
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_stdlib(target_triple):
    """Emits a BUILD file the stdlib archive.

    Args:
        target_triple (triple): The triple of the target platform

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_stdlib_template.format(
        binary_ext = system_to_binary_ext(target_triple.system),
        staticlib_ext = system_to_staticlib_ext(target_triple.system, target_triple.abi),
        dylib_ext = system_to_dylib_ext(target_triple.system),
        target_triple = target_triple.str,
    )

_build_file_for_rust_toolchain_template = """\
load("@rules_rust//rust:toolchain.bzl", "rust_toolchain")

rust_toolchain(
    name = "{toolchain_name}",
    rust_std = {rust_std},
    rustc = "{rustc_label}",
    linker = {linker_label},
    linker_type = {linker_type},
    rust_objcopy = {rust_objcopy_label},
    llvm_cov = {llvm_cov_label},
    llvm_profdata = {llvm_profdata_label},
    llvm_lib = {llvm_lib_label},
    rustc_lib = "{rustc_lib_label}",
    allocator_library = {allocator_library},
    global_allocator_library = {global_allocator_library},
    dlltool = {dlltool},
    binary_ext = "{binary_ext}",
    staticlib_ext = "{staticlib_ext}",
    dylib_ext = "{dylib_ext}",
    stdlib_linkflags = [{stdlib_linkflags}],
    default_edition = "{default_edition}",
    exec_triple = "{exec_triple}",
    target_triple = {target_triple},
    visibility = ["//visibility:public"],
    extra_rustc_flags = {extra_rustc_flags},
    extra_exec_rustc_flags = {extra_exec_rustc_flags},
    opt_level = {opt_level},
    strip_level = {strip_level},
    version = "{version}",
    channel = "{channel}",
    iso_date = {iso_date},
    xcode_config = {xcode_config},
    tags = ["rust_version={version}"],
)
"""

_APPLE_SYSTEMS = ["ios", "macos", "tvos", "visionos", "watchos"]

def _when_including_llvm_tools(label):
    """A `select` taking `label` only under `bazel coverage` or `//rust/settings:always_include_llvm_tools`, \
    so other builds do not fetch its repository."""
    if not label:
        return repr(None)
    return 'select({{"@rules_rust//rust/private:include_llvm_tools": "{}", "//conditions:default": None}})'.format(label)

_build_file_for_alias_template = """\
alias(
    name = "{name}",
    actual = {actual},
    visibility = ["//visibility:public"],
)
"""

# The libcs `//rust/private/libc` tells apart, with the `config_setting` of each.
_LIBC_SETTINGS = {
    "glibc": "@rules_rust//rust/private/libc:glibc",
    "musl": "@rules_rust//rust/private/libc:musl",
}

# The libc linked by a Linux ABI with the given prefix.
_LIBC_BY_ABI_PREFIX = {"gnu": "glibc", "musl": "musl"}

def _select(branches, default):
    """Renders a `select()` over `branches` (pairs of setting and value) falling back to `default`."""
    lines = ["select({"]
    for setting, value in branches:
        lines.append("        {}: {},".format(repr(setting), repr(value)))
    lines.append("        \"//conditions:default\": {},".format(repr(default)))
    lines.append("    })")
    return "\n".join(lines)

def sibling_libc_triple(target_triple, libc):
    """The triple of `target_triple`'s `libc` variant, e.g. the musl triple of a glibc one.

    Args:
        target_triple (triple): A Linux triple with a `gnu*` or `musl*` ABI.
        libc (str): `glibc` or `musl`.

    Returns:
        str: The triple with its libc swapped for `libc`, or `None` for other triples.
    """
    new_prefix = [prefix for prefix, prefix_libc in _LIBC_BY_ABI_PREFIX.items() if prefix_libc == libc][0]
    for prefix in _LIBC_BY_ABI_PREFIX:
        if target_triple.abi.startswith(prefix):
            abi = new_prefix + target_triple.abi[len(prefix):]
            return "{}-{}-{}-{}".format(target_triple.arch, target_triple.vendor, target_triple.system, abi)
    return None

def BUILD_for_exec_tool_aliases(tools, exec_triple, variants):
    """Emits aliases for a toolchain's tools which select the compiler by the libc of the execution platform.

    Attributes configured for the execution platform (`cfg = "exec"`) cannot select on it
    themselves: a `select()` is resolved in the configuration of the target carrying it. An
    alias reached through such an attribute is analyzed in the exec configuration, so its own
    `select()` sees the execution platform.

    Args:
        tools (dict): The targets to alias, mapped to the component repository providing them
            (`rustc`, `cargo` or `clippy`).
        exec_triple (triple): The exec triple the aliases default to.
        variants (dict): Per libc, the canonical names of the component repositories for that
            libc's exec triple, keyed by component. Must include the libc of `exec_triple`. An
            execution platform declaring a libc without a variant falls back to `exec_triple`'s.

    Returns:
        str: The rendered aliases.
    """
    default_libc = _LIBC_BY_ABI_PREFIX.get([prefix for prefix in _LIBC_BY_ABI_PREFIX if exec_triple.abi.startswith(prefix)][0])
    if default_libc not in variants:
        fail("the exec triple {} has no entry in the exec libc variants {}".format(exec_triple.str, variants))

    def tool(libc, component, name):
        return "@@{}//:{}".format(variants[libc][component], name)  # buildifier: disable=canonical-repository

    # Every libc is listed, falling back to the default's tools, so the
    # choice reads the same in every toolchain.
    rendered = []
    for name, component in tools.items():
        branches = [
            (setting, tool(libc if libc in variants else default_libc, component, name))
            for libc, setting in _LIBC_SETTINGS.items()
        ]
        rendered.append(_build_file_for_alias_template.format(
            name = name,
            actual = _select(branches, tool(default_libc, component, name)),
        ))
    return "".join(rendered)

def BUILD_for_rust_toolchain(
        name,
        exec_triple,
        target_triple,
        version,
        channel,
        iso_date = None,
        allocator_library = None,
        global_allocator_library = None,
        dlltool = None,
        default_edition = "",
        include_llvm_tools = False,
        include_linker = False,
        include_objcopy = False,
        stdlib_linkflags = None,
        extra_rustc_flags = None,
        extra_exec_rustc_flags = None,
        opt_level = None,
        strip_level = None,
        tools_repository = None,
        std_repository = None,
        llvm_tools_repository = None,
        libc_variants = {}):
    """Emits a toolchain declaration to match an existing compiler and stdlib.

    Args:
        name (str): The name of the toolchain declaration
        exec_triple (triple): The rust-style target that this compiler runs on
        target_triple (triple): The rust-style target triple of the tool
        version (str): The semver Rust version for the toolchain (e.g. `1.94.1`).
        channel (str): The Rust release channel (`stable`, `nightly`, or `beta`).
        iso_date (str, optional): The ISO date of the nightly or beta release (e.g. `2026-03-26`).
        allocator_library (str, optional): Target that provides allocator functions when rust_library targets are embedded in a cc_binary.
        global_allocator_library (str, optional): Target that provides allocator functions when a global allocator is used with cc_common_link.
                                                  This target is only used in the target configuration; exec builds still use the symbols provided
                                                  by the `allocator_library` target.
        dlltool (str, optional): Target that provides the `dlltool` binary.
        default_edition (str): Default Rust edition.
        include_llvm_tools (bool): Whether llvm-tools are present in the toolchain.
        include_linker (bool): Whether a linker is available in the toolchain.
        include_objcopy (bool): Whether rust-objcopy is available in the toolchain.
        stdlib_linkflags (list, optional): Overridden flags needed for linking to rust
                                           stdlib, akin to BAZEL_LINKLIBS. Defaults to
                                           None.
        extra_rustc_flags (list, optional): Extra flags to pass to rustc in non-exec configuration.
        extra_exec_rustc_flags (list, optional): Extra flags to pass to rustc in exec configuration.
        opt_level (dict, optional): Optimization level config for this toolchain.
        strip_level (dict, optional): Strip level config for this toolchain.
        tools_repository (str, optional): The canonical name of the repository holding the compiler, its
            libraries and the tools beside it, when it is not the repository this declaration is written to.
        std_repository (str, optional): The canonical name of the repository holding the standard library
            for `target_triple`, when it is not the repository this declaration is written to.
        llvm_tools_repository (str, optional): The canonical name of the repository holding `llvm-tools`,
            when it is not the repository this declaration is written to.
        libc_variants (dict, optional): The variants the toolchain selects between by the libc of the
            target platform, keyed by libc: structs of `target_triple` (a `triple`) and
            `std_repository`. `target_triple` must be one of them and serves platforms declaring no
            libc; a platform declaring a libc without a variant falls back to it as well.

    Returns:
        str: A rendered template of a `rust_toolchain` declaration
    """
    tools = "@@{}//:".format(tools_repository) if tools_repository else "//:"  # buildifier: disable=canonical-repository
    llvm_tools = "@@{}//:".format(llvm_tools_repository) if llvm_tools_repository else "//:"  # buildifier: disable=canonical-repository

    def std_label(repository, variant_triple):
        std = "@@{}//:".format(repository) if repository else "//:"  # buildifier: disable=canonical-repository
        return std + "rust_std-" + variant_triple.str

    rust_std = repr(std_label(std_repository, target_triple))
    target_triple_value = repr(target_triple.str)
    if libc_variants:
        default_libcs = [libc for libc, variant in libc_variants.items() if variant.target_triple.str == target_triple.str]
        if len(default_libcs) != 1:
            fail("`target_triple` {} must be one of the `libc_variants` {}".format(target_triple.str, libc_variants))

        # Every libc is listed, falling back to the default variant, so the
        # choice reads the same in every toolchain.
        default_variant = libc_variants[default_libcs[0]]
        branches = [
            (setting, libc_variants.get(libc, default_variant))
            for libc, setting in _LIBC_SETTINGS.items()
        ]
        rust_std = _select(
            [(setting, std_label(variant.std_repository, variant.target_triple)) for setting, variant in branches],
            std_label(std_repository, target_triple),
        )
        target_triple_value = _select(
            [(setting, variant.target_triple.str) for setting, variant in branches],
            target_triple.str,
        )

    if stdlib_linkflags == None:
        stdlib_linkflags = ", ".join([
            '"%s"' % x
            for x in system_to_stdlib_linkflags(
                target_triple.system,
                target_triple.abi,
                version = version,
            )
        ])

    llvm_cov_label = None
    llvm_profdata_label = None
    llvm_lib_label = None
    if include_llvm_tools:
        llvm_cov_label = llvm_tools + "llvm_cov_bin"
        llvm_profdata_label = llvm_tools + "llvm_profdata_bin"
        llvm_lib_label = llvm_tools + "llvm_lib"
    allocator_library_label = None
    if allocator_library:
        allocator_library_label = allocator_library
    global_allocator_library_label = None
    if global_allocator_library:
        global_allocator_library_label = global_allocator_library

    linker_label = None
    linker_type = None
    if include_linker:
        linker_label = tools + "rust-lld"
        linker_type = "direct"

    rust_objcopy_label = None
    if include_objcopy:
        rust_objcopy_label = tools + "rust-objcopy"

    # Only toolchains that can run Xcode and link against an Apple SDK depend
    # on the Xcode configuration, so no other platform ever loads it.
    xcode_config = None
    if exec_triple.system == "macos" and target_triple.system in _APPLE_SYSTEMS:
        xcode_config = "@rules_rust//rust/toolchain:current_xcode_config"

    return _build_file_for_rust_toolchain_template.format(
        toolchain_name = name,
        rust_std = rust_std,
        rustc_label = tools + "rustc",
        rustc_lib_label = tools + "rustc_lib",
        binary_ext = system_to_binary_ext(target_triple.system),
        staticlib_ext = system_to_staticlib_ext(target_triple.system, target_triple.abi),
        dylib_ext = system_to_dylib_ext(target_triple.system),
        allocator_library = repr(allocator_library_label),
        global_allocator_library = repr(global_allocator_library_label),
        dlltool = repr(dlltool or None),
        stdlib_linkflags = stdlib_linkflags,
        default_edition = default_edition,
        exec_triple = exec_triple.str,
        target_triple = target_triple_value,
        xcode_config = repr(xcode_config),
        llvm_cov_label = _when_including_llvm_tools(llvm_cov_label),
        llvm_profdata_label = _when_including_llvm_tools(llvm_profdata_label),
        llvm_lib_label = _when_including_llvm_tools(llvm_lib_label),
        linker_label = repr(linker_label),
        linker_type = repr(linker_type),
        rust_objcopy_label = repr(rust_objcopy_label),
        extra_rustc_flags = extra_rustc_flags,
        extra_exec_rustc_flags = extra_exec_rustc_flags,
        opt_level = opt_level,
        strip_level = strip_level,
        version = version,
        channel = channel,
        iso_date = repr(iso_date),
    )

_build_file_for_clippy_toolchain_template = """\
load("@rules_rust//rust:clippy_toolchain.bzl", "clippy_toolchain")

clippy_toolchain(
    name = "{name}",
    clippy_driver = "{clippy_driver}",
    cargo_clippy = {cargo_clippy},
    rust_toolchain = "{rust_toolchain}",
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_clippy_toolchain(name, clippy_driver, rust_toolchain, cargo_clippy = None):
    """Emits a `clippy_toolchain` target.

    Args:
        name (str): The name of the toolchain target.
        clippy_driver (str): The label of the `clippy-driver` binary.
        rust_toolchain (str): The label of the `rust_toolchain` from the same release, which the toolchain takes its release from.
        cargo_clippy (str, optional): The label of the `cargo-clippy` binary.

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_clippy_toolchain_template.format(
        name = name,
        clippy_driver = clippy_driver,
        cargo_clippy = repr(cargo_clippy),
        rust_toolchain = rust_toolchain,
    )

_build_file_for_rustdoc_toolchain_template = """\
load("@rules_rust//rust:rustdoc_toolchain.bzl", "rustdoc_toolchain")

rustdoc_toolchain(
    name = "{name}",
    rustdoc = "{rustdoc}",
    rust_toolchain = "{rust_toolchain}",
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_rustdoc_toolchain(name, rustdoc, rust_toolchain):
    """Emits a `rustdoc_toolchain` target.

    Args:
        name (str): The name of the toolchain target.
        rustdoc (str): The label of the `rustdoc` binary.
        rust_toolchain (str): The label of the `rust_toolchain` from the same release, which the toolchain takes its release from.

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_rustdoc_toolchain_template.format(
        name = name,
        rustdoc = rustdoc,
        rust_toolchain = rust_toolchain,
    )

_build_file_for_toolchain_template = """\
toolchain(
    name = "{name}",
    exec_compatible_with = {exec_constraint_sets_serialized},
    target_compatible_with = {target_constraint_sets_serialized},
    toolchain = "{toolchain}",
    toolchain_type = "{toolchain_type}",
    {target_settings}
)
"""

def BUILD_for_toolchain(
        name,
        toolchain,
        toolchain_type,
        target_settings,
        target_compatible_with,
        exec_compatible_with):
    target_settings_value = "target_settings = {},".format(json.encode(target_settings)) if target_settings else "# target_settings = []"

    return _build_file_for_toolchain_template.format(
        name = name,
        exec_constraint_sets_serialized = json.encode(exec_compatible_with),
        target_constraint_sets_serialized = json.encode(target_compatible_with),
        toolchain = toolchain,
        toolchain_type = toolchain_type,
        target_settings = target_settings_value,
    )

def load_rust_analyzer(ctx, target_triple, version, iso_date):
    """Loads a rust-analyzer binary and yields corresponding BUILD for it

    Args:
        ctx (repository_ctx): The repository rule's context object.
        target_triple (struct): The platform triple to download rust-analyzer for.
        version (str): The version or channel of rust-analyzer.
        iso_date (str): The date of the tool (or None, if the version is a specific version).

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD file contents for this rust-analyzer binary and sha256 of its artifact.
    """

    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "rust-analyzer",
        tool_subdirectories = ["rust-analyzer-preview"],
        version = version,
    )

    return BUILD_for_rust_analyzer(target_triple), sha256

def load_rustfmt(ctx, target_triple, version, iso_date):
    """Loads a rustfmt binary and yields corresponding BUILD for it

    Args:
        ctx (repository_ctx): The repository rule's context object.
        target_triple (struct): The platform triple to download rustfmt for.
        version (str): The version or channel of rustfmt.
        iso_date (str): The date of the tool (or None, if the version is a specific version).

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD file contents for this rustfmt binary and sha256 of it's artifact.
    """

    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "rustfmt",
        tool_subdirectories = ["rustfmt-preview"],
        version = version,
    )

    return BUILD_for_rustfmt(target_triple), sha256

def load_rust_compiler(ctx, iso_date, target_triple, version, include_linker = False, include_objcopy = False, include_proc_macro_srv = False):
    """Loads a rust compiler and yields corresponding BUILD for it

    Args:
        ctx (repository_ctx): A repository_ctx.
        iso_date (str): The date of the tool (or None, if the version is a specific version).
        target_triple (struct): The Rust-style target that this compiler runs on.
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.
        include_linker (bool): Whether to include linker targets in the output BUILD contents.
        include_objcopy (bool): Whether to include rust-objcopy targets in the output BUILD contents.
        include_proc_macro_srv (bool): Whether to include a target for rust-analyzer's proc-macro
            server in the output BUILD contents. See `includes_rust_analyzer_proc_macro_srv`.

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD file contents for this compiler and compiler library
            and sha256 of it's artifact.
    """

    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "rustc",
        tool_subdirectories = ["rustc"],
        version = version,
    )

    return BUILD_for_compiler(target_triple, include_linker, include_objcopy, include_proc_macro_srv), sha256

def load_clippy(ctx, iso_date, target_triple, version):
    """Loads Clippy and yields corresponding BUILD for it

    Args:
        ctx (repository_ctx): A repository_ctx.
        iso_date (str): The date of the tool (or None, if the version is a specific version).
        target_triple (struct): The Rust-style target that this compiler runs on.
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.

    Returns:
        Tuple[str, str]: The BUILD file contents for Clippy and the sha256 of it's artifact
    """
    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "clippy",
        tool_subdirectories = ["clippy-preview"],
        version = version,
    )

    return BUILD_for_clippy(target_triple), sha256

def load_cargo(ctx, iso_date, target_triple, version):
    """Loads Cargo and yields corresponding BUILD for it

    Args:
        ctx (repository_ctx): A repository_ctx.
        iso_date (str): The date of the tool (or None, if the version is a specific version).
        target_triple (struct): The Rust-style target that this compiler runs on.
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD file contents for Cargo and the sha256 of its artifact.
    """

    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "cargo",
        tool_subdirectories = ["cargo"],
        version = version,
    )

    return BUILD_for_cargo(target_triple), sha256

def includes_rust_analyzer_proc_macro_srv(version, iso_date):
    """Determine whether or not the rust_analyzer_proc_macro_srv binary in available in the given version of Rust.

    Args:
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.
        iso_date (str): The date of the tool (or None, if the version is a specific version).

    Returns:
        bool: Whether or not the binary is expected to be included
    """

    if version == "nightly":
        return iso_date >= "2022-09-21"

    if version == "beta":
        return False

    # version >= 1.64.0
    version_semver = semver(version)
    if version_semver.major >= 1 and version_semver.minor >= 64:
        return True

    return False

_build_file_for_rust_src_template = """\
filegroup(
    name = "rust_src",
    srcs = glob(["lib/rustlib/src/**"]),
    visibility = ["//visibility:public"],
)
"""

def load_rust_src(ctx, iso_date, version, sha256 = None):
    """Loads the sources of the standard library (`rust-src`) and yields corresponding BUILD for them.

    The archive is laid out as in a sysroot, at `lib/rustlib/src`, with
    `library/core/src/lib.rs` and friends below it. `rust_analyzer_toolchain`
    points rust-analyzer at that `library` directory.

    Args:
        ctx (ctx): A repository_ctx.
        version (str): The version of the tool among "nightly", "beta', or an exact version.
        iso_date (str): The date of the tool (or None, if the version is a specific version).
        sha256 (str): The sha256 value for the `rust-src` artifact

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD file contents for the sources and the sha256 of the artifact.
    """
    tool_suburl = produce_tool_suburl("rust-src", None, version, iso_date)
    url = ctx.attr.urls[0].format(tool_suburl)

    tool_path = produce_tool_path("rust-src", version, None)

    is_reproducible = True
    if sha256 == None:
        archive_path, sha256 = lookup_tool_sha256(ctx, "rust-src", None, version, iso_date)
        if not sha256:
            sha256 = manifest_sha256(ctx, archive_path, None, version, iso_date)
            is_reproducible = False
    else:
        archive_path = tool_suburl + archive_extension(getattr(ctx.attr, "urls", None))

    result = ctx.download_and_extract(
        url,
        output = "lib/rustlib/src",
        sha256 = sha256,
        auth = _make_auth_dict(ctx, [url]),
        stripPrefix = "{}/rust-src/lib/rustlib/src/rust".format(tool_path),
    )

    return _build_file_for_rust_src_template, ({} if is_reproducible else {archive_path: result.sha256})

_build_file_for_rust_analyzer_toolchain_template = """\
load("@rules_rust//rust:rust_analyzer_toolchain.bzl", "rust_analyzer_toolchain")

rust_analyzer_toolchain(
    name = "{name}",
    rust_analyzer = "{rust_analyzer}",
    proc_macro_srv = {proc_macro_srv},
    rust_src = "{rust_src}",
    rust_toolchain = "{rust_toolchain}",
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_rust_analyzer_toolchain(name, rust_analyzer, proc_macro_srv, rust_src, rust_toolchain):
    """Emits a `rust_analyzer_toolchain` target.

    Args:
        name (str): The name of the toolchain target.
        rust_analyzer (str): The label of the `rust-analyzer` binary.
        proc_macro_srv (str, optional): The label of the `rust-analyzer-proc-macro-srv` binary.
        rust_src (str): The label of the files of the `rust-src` component.
        rust_toolchain (str): The label of the `rust_toolchain` from the same release, which the toolchain derives its sysroot from.

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_rust_analyzer_toolchain_template.format(
        name = name,
        rust_analyzer = rust_analyzer,
        proc_macro_srv = repr(proc_macro_srv),
        rust_src = rust_src,
        rust_toolchain = rust_toolchain,
    )

_build_file_for_rustfmt_toolchain_template = """\
load("@rules_rust//rust:toolchain.bzl", "rustfmt_toolchain")

rustfmt_toolchain(
    name = "{name}",
    rustfmt = "{rustfmt}",
    rustc = "{rustc}",
    rustc_lib = "{rustc_lib}",
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_rustfmt_toolchain(name, rustfmt, rustc, rustc_lib):
    return _build_file_for_rustfmt_toolchain_template.format(
        name = name,
        rustfmt = rustfmt,
        rustc = rustc,
        rustc_lib = rustc_lib,
    )

_build_file_for_cargo_toolchain_template = """\
load("@rules_rust//cargo:cargo_toolchain.bzl", "cargo_toolchain")

cargo_toolchain(
    name = "{name}",
    cargo = "{cargo}",
    version = "{version}",
    channel = "{channel}",
    iso_date = {iso_date},
    visibility = ["//visibility:public"],
)
"""

def BUILD_for_cargo_toolchain(name, cargo, version, channel, iso_date = None):
    """Emits a `cargo_toolchain` target.

    Args:
        name (str): The name of the toolchain target.
        cargo (str): The label of the `cargo` binary.
        version (str): The Rust release Cargo comes from, as passed to `rust_toolchain.version`.
        channel (str): The release channel, as passed to `rust_toolchain.channel`.
        iso_date (str, optional): The ISO date of a nightly or beta release.

    Returns:
        str: The contents of a BUILD file
    """
    return _build_file_for_cargo_toolchain_template.format(
        name = name,
        cargo = cargo,
        version = version,
        channel = channel,
        iso_date = repr(iso_date),
    )

def load_rust_stdlib(ctx, target_triple, version, iso_date = None):
    """Loads a rust standard library and yields corresponding BUILD for it

    Args:
        ctx (repository_ctx): A repository_ctx.
        target_triple (struct): The rust-style target triple of the tool
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.
        iso_date (str): The iso_date to use with \"nightly\" or \"beta\" versions.

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD file contents for this stdlib and the sha256 of the artifact.
    """

    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "rust-std",
        tool_subdirectories = ["rust-std-{}".format(target_triple.str)],
        version = version,
    )

    return BUILD_for_stdlib(target_triple), sha256

def load_rustc_dev_nightly(ctx, target_triple, version, iso_date = None):
    """Loads the nightly rustc dev component

    Args:
        ctx: A repository_ctx.
        target_triple: The rust-style target triple of the tool
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.
        iso_date (str): The iso_date to use with \"nightly\" or \"beta\" versions.

    Returns:
        Dict[str, str]: The sha256 value of the rustc-dev artifact.
    """

    subdir_name = "rustc-dev"
    if iso_date and iso_date < "2020-12-24":
        subdir_name = "rustc-dev-{}".format(target_triple)

    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "rustc-dev",
        tool_subdirectories = [subdir_name],
        version = version,
    )

    return sha256

def load_llvm_tools(ctx, target_triple, version, iso_date = None):
    """Loads the llvm tools

    Args:
        ctx (repository_ctx): A repository_ctx.
        target_triple (struct): The rust-style target triple of the tool
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.
        iso_date (str): The iso_date to use with \"nightly\" or \"beta\" versions.

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD.bazel content and sha256 value of the llvm tools artifact.
    """
    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "llvm-tools",
        tool_subdirectories = ["llvm-tools-preview"],
        version = version,
    )

    return BUILD_for_llvm_tools(target_triple), sha256

def load_rust_mingw(ctx, target_triple, version, iso_date = None):
    """Loads the rust-mingw component

    Args:
        ctx (repository_ctx): A repository_ctx.
        target_triple (struct): The rust-style triple of the exec platform
        version (str): The version of the tool among \"nightly\", \"beta\", or an exact version.
        iso_date (str): The iso_date to use with \"nightly\" or \"beta\" versions.

    Returns:
        Tuple[str, Dict[str, str]]: The BUILD.bazel content and sha256 value of the rust-mingw artifact.
    """
    sha256 = load_arbitrary_tool(
        ctx,
        iso_date = iso_date,
        target_triple = target_triple,
        tool_name = "rust-mingw",
        tool_subdirectories = ["rust-mingw"],
        version = version,
    )

    return BUILD_for_rust_mingw(target_triple), sha256

def check_version_valid(version, iso_date, param_prefix = ""):
    """Verifies that the provided rust version and iso_date make sense.

    Args:
        version (str): The rustc version
        iso_date (str): The rustc nightly version's iso date
        param_prefix (str, optional): The name of the tool who's version is being checked.
    """

    if not version and iso_date:
        fail("{param_prefix}iso_date must be paired with a {param_prefix}version".format(param_prefix = param_prefix))

    if version in ("beta", "nightly") and not iso_date:
        fail("{param_prefix}iso_date must be specified if version is 'beta' or 'nightly'".format(param_prefix = param_prefix))

def produce_tool_suburl(tool_name, target_triple, version, iso_date = None):
    """Produces a fully qualified Rust tool name for URL

    Args:
        tool_name (str): The name of the tool per `static.rust-lang.org`.
        target_triple (struct): The rust-style target triple of the tool.
        version (str): The version of the tool among "nightly", "beta', or an exact version.
        iso_date (str): The date of the tool (or None, if the version is a specific version).

    Returns:
        str: The fully qualified url path for the specified tool.
    """
    path = produce_tool_path(tool_name, version, target_triple)
    return iso_date + "/" + path if (iso_date and version in ("beta", "nightly")) else path

def produce_tool_path(tool_name, version, target_triple = None):
    """Produces a qualified Rust tool name

    Args:
        tool_name (str): The name of the tool per static.rust-lang.org
        version (str): The version of the tool among "nightly", "beta', or an exact version.
        target_triple (struct, optional): The rust-style target triple of the tool

    Returns:
        str: The qualified path for the specified tool.
    """
    if not tool_name:
        fail("No tool name was provided")
    if not version:
        fail("No tool version was provided")

    # Not all tools require a triple. E.g. `rustc_src` (Rust source files for rust-analyzer).
    platform_triple = None
    if target_triple:
        platform_triple = target_triple.str

    return "-".join([e for e in [tool_name, version, platform_triple] if e])

def lookup_tool_sha256(
        repository_ctx,
        tool_name,
        target_triple,
        version,
        iso_date):
    """Looks up the sha256 hash of a specific tool archive.

    The lookup order is:

    1. The sha256s dict in the context attributes;
    2. The list of sha256 hashes populated in `//rust/private:known_shas.bzl`.

    `manifest_sha256` is the third step, taken by the loaders when both come
    up empty.

    Args:
        repository_ctx (repository_ctx): A repository_ctx (no attrs required).
        tool_name (str): The name of the given tool per the archive naming.
        target_triple (struct): The rust-style target triple of the tool.
        version (str): The version of the tool among "nightly", "beta', or an exact version.
        iso_date (str): The date of the tool (ignored if the version is a specific version).

    Returns:
        str: The sha256 of the tool archive, or an empty string if the hash could not be found.
    """
    tool_suburl = produce_tool_suburl(tool_name, target_triple, version, iso_date)
    archive_path = tool_suburl + archive_extension(getattr(repository_ctx.attr, "urls", None))
    sha256s = getattr(repository_ctx.attr, "sha256s", dict())

    from_attr = sha256s.get(archive_path, None)
    if from_attr:
        return archive_path, from_attr

    from_builtin = FILE_KEY_TO_SHA.get(archive_path, None)
    if from_builtin:
        return archive_path, from_builtin

    return archive_path, ""

def manifest_sha256(ctx, archive_path, target_triple, version, iso_date):
    """The sha256 of an archive according to its release's channel manifest.

    This is how an archive outside `known_shas.bzl` is verified when the
    module extension could not record its hash as a fact: on Bazel versions
    without facts, or for a repository rule used outside the extensions. The
    manifest is downloaded once per repository, into `.rules_rust/`, and read
    again for every further archive of the same release.

    Args:
        ctx (repository_ctx): A repository_ctx with the `urls` attribute, and `auth` where mirrors need it.
        archive_path (str): The archive's key, as `lookup_tool_sha256` returns it.
        target_triple (struct): The archive's target triple, or `None` for a target-independent archive.
        version (str): The version of the tool among "nightly", "beta", or an exact version.
        iso_date (str): The date of a nightly or beta release, else `None`.

    Returns:
        str: The sha256, or an empty string when the manifest cannot be fetched or does not list the archive.
    """
    urls = getattr(ctx.attr, "urls", DEFAULT_STATIC_RUST_URL_TEMPLATES)
    manifest = ctx.path(".rules_rust/channel-rust-{}{}.toml".format(version, "-" + iso_date if iso_date else ""))
    if not manifest.exists:
        manifest_url = manifest_urls(urls, version, iso_date)
        download = ctx.download(
            url = manifest_url,
            output = manifest,
            auth = _make_auth_dict(ctx, manifest_url),
            allow_fail = True,
        )
        if not download.success:
            return ""
    target = target_triple.str if target_triple else "*"
    return parse_manifest(ctx.read(manifest), [target], iso_date, archive_extension(urls)).get(archive_path, "")

def load_arbitrary_tool(
        ctx,
        tool_name,
        tool_subdirectories,
        version,
        iso_date,
        target_triple,
        sha256 = None):
    """Loads a Rust tool, downloads, and extracts into the common workspace.

    This function sources the tool from the Rust-lang static file server. The index is available at:
    - https://static.rust-lang.org/dist/channel-rust-stable.toml
    - https://static.rust-lang.org/dist/channel-rust-beta.toml
    - https://static.rust-lang.org/dist/channel-rust-nightly.toml

    Args:
        ctx (repository_ctx): A repository_ctx (no attrs required).
        tool_name (str): The name of the given tool per the archive naming.
        tool_subdirectories (list of str): The subdirectories of the tool files (at a level below the root directory of
            the archive). The root directory of the archive is expected to match
            $TOOL_NAME-$VERSION-$TARGET_TRIPLE.
            Example:
            tool_name
            |    version
            |    |      target_triple
            v    v      v
            rust-1.39.0-x86_64-unknown-linux-gnu/clippy-preview
                                             .../rustc
                                             .../etc
            tool_subdirectories = ["clippy-preview", "rustc"]
        version (str): The version of the tool among "nightly", "beta', or an exact version.
        iso_date (str): The date of the tool (ignored if the version is a specific version).
        target_triple (struct): The rust-style target triple of the tool.
        sha256 (str, optional): The expected hash of hash of the Rust tool. Defaults to "".

    Returns:
        Dict[str, str]: A mapping of the tool name to it's sha256 value if the requested tool does not have
            enough information in the repository_ctx to be reproducible.
    """
    check_version_valid(version, iso_date, param_prefix = tool_name + "_")

    # View the indices mentioned in the docstring to find the tool_suburl for a given
    # tool.
    tool_suburl = produce_tool_suburl(tool_name, target_triple, version, iso_date)
    urls = []

    for url in getattr(ctx.attr, "urls", DEFAULT_STATIC_RUST_URL_TEMPLATES):
        new_url = url.format(tool_suburl)
        if new_url not in urls:
            urls.append(new_url)

    tool_path = produce_tool_path(tool_name, version, target_triple)

    archive_path, known_sha256 = lookup_tool_sha256(ctx, tool_name, target_triple, version, iso_date)

    is_reproducible = True
    if sha256 == None:
        sha256 = known_sha256
        if not sha256:
            # Verified all the same, but not from the attributes, so the
            # repository is reported as not reproducible with this hash.
            sha256 = manifest_sha256(ctx, archive_path, target_triple, version, iso_date)
            is_reproducible = False

    for subdirectory in tool_subdirectories:
        # As long as the sha256 value is consistent across calls here the
        # cost of downloading an artifact is negated as by Bazel's caching.
        result = ctx.download_and_extract(
            urls,
            sha256 = sha256,
            auth = _make_auth_dict(ctx, urls),
            stripPrefix = "{}/{}".format(tool_path, subdirectory),
        )

        # In the event no sha256 was provided, set it to the value of the first
        # downloaded item so subsequent downloads use a cached artifact.
        if not sha256:
            sha256 = result.sha256

    # If the artifact is reproducibly downloadable then return an
    # empty dict to inform consumers no attributes require updating.
    if is_reproducible:
        return {}

    return {archive_path: sha256}

# The function is copied from the main branch of bazel_tools.
# It should become available there from version 7.1.0,
# We should remove this function when we upgrade minimum supported
# version to 7.1.0.
# https://github.com/bazelbuild/bazel/blob/d37762b494a4e122d46a5a71e3a8cc77fa15aa25/tools/build_defs/repo/utils.bzl#L424-L446
def _get_auth(ctx, urls):
    """Utility function to obtain the correct auth dict for a list of urls from .netrc file.

    Support optional netrc and auth_patterns attributes if available.

    Args:
      ctx: The repository context of the repository rule calling this utility
        function.
      urls: the list of urls to read

    Returns:
      the auth dict which can be passed to repository_ctx.download
    """
    if hasattr(ctx.attr, "netrc") and ctx.attr.netrc:
        netrc = read_netrc(ctx, ctx.attr.netrc)
    elif "NETRC" in ctx.os.environ:
        netrc = read_netrc(ctx, ctx.os.environ["NETRC"])
    else:
        netrc = read_user_netrc(ctx)
    auth_patterns = {}
    if hasattr(ctx.attr, "auth_patterns") and ctx.attr.auth_patterns:
        auth_patterns = ctx.attr.auth_patterns
    return use_netrc(netrc, urls, auth_patterns)

def _make_auth_dict(ctx, urls):
    auth = getattr(ctx.attr, "auth", {})
    if not auth:
        return _get_auth(ctx, urls)
    ret = {}
    for url in urls:
        ret[url] = auth
    return ret

def select_rust_version(versions):
    """Select the highest priority version for a list of Rust versions

    Priority order: `stable > nightly > beta`

    Note that duplicate channels are unexpected in `versions`.

    Args:
        versions (list): A list of Rust versions. E.g. [`1.66.0`, `nightly/2022-12-15`]

    Returns:
        str: The highest ranking value from `versions`
    """
    if not versions:
        fail("No versions were provided")

    current = versions[0]

    for ver in versions:
        if ver.startswith("beta"):
            if current[0].isdigit() or current.startswith("nightly"):
                continue
            if current.startswith("beta") and ver > current:
                current = ver
                continue

            current = ver
        elif ver.startswith("nightly"):
            if current[0].isdigit():
                continue
            if current.startswith("nightly") and ver > current:
                current = ver
                continue

            current = ver

        else:
            current = ver

    return current

def BUILD_for_toolchain_hub(
        toolchain_names,
        toolchain_labels,
        toolchain_types,
        target_settings,
        target_compatible_with,
        exec_compatible_with):
    """Generates BUILD file content for a toolchain hub repository.

    Uses BUILD_for_toolchain to generate each toolchain declaration with proper
    target_settings handling.

    Args:
        toolchain_names (list): List of toolchain names.
        toolchain_labels (dict): Map of toolchain name to toolchain label.
        toolchain_types (dict): Map of toolchain name to toolchain type.
        target_settings (dict): Map of toolchain name to target_settings list.
        target_compatible_with (dict): Map of toolchain name to target constraints.
        exec_compatible_with (dict): Map of toolchain name to exec constraints.

    Returns:
        str: The generated BUILD file content.
    """
    return "\n".join([
        BUILD_for_toolchain(
            name = toolchain_name,
            toolchain = toolchain_labels[toolchain_name],
            toolchain_type = toolchain_types[toolchain_name],
            target_settings = target_settings.get(toolchain_name, []),
            target_compatible_with = target_compatible_with[toolchain_name],
            exec_compatible_with = exec_compatible_with[toolchain_name],
        )
        for toolchain_name in toolchain_names
    ])

def _toolchain_repository_hub_impl(repository_ctx):
    repository_ctx.file("WORKSPACE.bazel", """workspace(name = "{}")""".format(
        repository_ctx.name,
    ))

    repository_ctx.file("BUILD.bazel", BUILD_for_toolchain_hub(
        toolchain_names = repository_ctx.attr.toolchain_names,
        toolchain_labels = repository_ctx.attr.toolchain_labels,
        toolchain_types = repository_ctx.attr.toolchain_types,
        target_settings = repository_ctx.attr.target_settings,
        target_compatible_with = repository_ctx.attr.target_compatible_with,
        exec_compatible_with = repository_ctx.attr.exec_compatible_with,
    ))

    if hasattr(repository_ctx, "repo_metadata"):
        return repository_ctx.repo_metadata(reproducible = True)
    return None

toolchain_repository_hub = repository_rule(
    doc = (
        "Generates a toolchain-bearing repository that declares a set of other toolchains from other " +
        "repositories. This exists to allow registering a set of toolchains in one go with the `:all` target."
    ),
    attrs = {
        "exec_compatible_with": attr.string_list_dict(
            doc = "A list of constraints for the execution platform for this toolchain, keyed by toolchain name.",
            mandatory = True,
        ),
        "target_compatible_with": attr.string_list_dict(
            doc = "A list of constraints for the target platform for this toolchain, keyed by toolchain name.",
            mandatory = True,
        ),
        "target_settings": attr.string_list_dict(
            doc = "A list of config_settings that must be satisfied by the target configuration in order for this toolchain to be selected during toolchain resolution, keyed by toolchain name.",
            mandatory = True,
        ),
        "toolchain_labels": attr.string_dict(
            doc = "The name of the toolchain implementation target, keyed by toolchain name.",
            mandatory = True,
        ),
        "toolchain_names": attr.string_list(
            mandatory = True,
        ),
        "toolchain_types": attr.string_dict(
            doc = "The toolchain type of the toolchain to declare, keyed by toolchain name.",
            mandatory = True,
        ),
    },
    implementation = _toolchain_repository_hub_impl,
)
