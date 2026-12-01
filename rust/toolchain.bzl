"""# Legacy toolchains interface

This file re-exports the public toolchain rules from their dedicated bzl
files for backwards compatibility.
"""

load(
    "//rust/private:rust_analyzer.bzl",
    "rust_analyzer_toolchain_alias",
)
load(
    "//rust/private:rustfmt.bzl",
    "rustfmt_toolchain_alias",
)
load(
    ":clippy_toolchain.bzl",
    _clippy_toolchain = "clippy_toolchain",
)
load(
    ":rust_analyzer_toolchain.bzl",
    _rust_analyzer_toolchain = "rust_analyzer_toolchain",
)
load(
    ":rust_stdlib_filegroup.bzl",
    _rust_stdlib_filegroup = "rust_stdlib_filegroup",
)
load(
    ":rust_toolchain.bzl",
    _rust_toolchain = "rust_toolchain",
)
load(
    ":rustdoc_toolchain.bzl",
    _rustdoc_toolchain = "rustdoc_toolchain",
)
load(
    ":rustfmt_toolchain.bzl",
    _rustfmt_toolchain = "rustfmt_toolchain",
)

rust_toolchain = _rust_toolchain
rust_stdlib_filegroup = _rust_stdlib_filegroup
rust_analyzer_toolchain = _rust_analyzer_toolchain
rustfmt_toolchain = _rustfmt_toolchain
clippy_toolchain = _clippy_toolchain
rustdoc_toolchain = _rustdoc_toolchain

def current_rust_analyzer_toolchain(name, **kwargs):
    """Deprecated: use `rust_analyzer_toolchain_alias`.

    Args:
        name (str): The name of the target.
        **kwargs (dict): Additional keyword arguments for `rust_analyzer_toolchain_alias`.
    """

    # buildifier: disable=print
    print("`current_rust_analyzer_toolchain` is deprecated in favor of `rust_analyzer_toolchain_alias`. Please update {}".format(
        native.package_relative_label(name),
    ))

    rust_analyzer_toolchain_alias(name = name, **kwargs)

def current_rustfmt_toolchain(name, **kwargs):
    """Deprecated: use `rustfmt_toolchain_alias`.

    Args:
        name (str): The name of the target.
        **kwargs (dict): Additional keyword arguments for `rustfmt_toolchain_alias`.
    """

    # buildifier: disable=print
    print("`current_rustfmt_toolchain` is deprecated in favor of `rustfmt_toolchain_alias`. Please update {}".format(
        native.package_relative_label(name),
    ))

    rustfmt_toolchain_alias(name = name, **kwargs)

def _rust_miri_toolchain_impl(ctx):
    # The Miri launcher needs both the driver and a prebuilt sysroot available
    # in runfiles; the anchor file gives it a stable way to locate that sysroot
    # directory at runtime.
    sysroot_anchor = ctx.file.sysroot_anchor
    sysroot_path = sysroot_anchor.dirname
    sysroot_short_path, _, _ = sysroot_anchor.short_path.rpartition("/")

    transitive_inputs = [ctx.attr.sysroot_files[DefaultInfo].files]
    if ctx.attr.runtime_files:
        transitive_inputs.append(ctx.attr.runtime_files[DefaultInfo].files)

    return [platform_common.ToolchainInfo(
        all_files = depset([ctx.executable.miri, sysroot_anchor], transitive = transitive_inputs),
        env = ctx.attr.env,
        miri = ctx.executable.miri,
        sysroot = sysroot_path,
        sysroot_anchor = sysroot_anchor,
        sysroot_anchor_rlocationpath = sysroot_short_path + "/" + sysroot_anchor.basename if sysroot_short_path else sysroot_anchor.basename,
        sysroot_short_path = sysroot_short_path,
    )]

rust_miri_toolchain = rule(
    implementation = _rust_miri_toolchain_impl,
    attrs = {
        "env": attr.string_dict(default = {}),
        "miri": attr.label(
            mandatory = True,
            executable = True,
            allow_single_file = True,
            cfg = "exec",
        ),
        # Miri is executed at test/run time, so shared libraries and other
        # runtime-only files must ride along in the toolchain runfiles as well.
        "runtime_files": attr.label(
            allow_files = True,
        ),
        "sysroot_anchor": attr.label(
            mandatory = True,
            allow_single_file = True,
        ),
        "sysroot_files": attr.label(
            mandatory = True,
            allow_files = True,
        ),
    },
    doc = "Declares a Miri toolchain containing the `miri` driver and a prebuilt Miri sysroot.",
)
