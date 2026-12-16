"""Starlark tests for `rust_toolchain.strip_level`"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_binary", "rust_library", "rust_proc_macro")
load(
    "//test/unit:common.bzl",
    "assert_action_mnemonic",
    "assert_argv_contains",
)

def _strip_level_test_impl(ctx, expected_level):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    action = target.actions[0]
    assert_action_mnemonic(env, action, "Rustc")

    assert_argv_contains(env, action, "--codegen=strip={}".format(expected_level))
    return analysistest.end(env)

def _strip_level_for_dbg_test_impl(ctx):
    return _strip_level_test_impl(ctx, "none")

_strip_level_for_dbg_test = analysistest.make(
    _strip_level_for_dbg_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
    },
)

def _strip_level_for_fastbuild_test_impl(ctx):
    return _strip_level_test_impl(ctx, "debuginfo")

def _strip_level_none_test_impl(ctx):
    return _strip_level_test_impl(ctx, "none")

_strip_level_none_for_fastbuild_test = analysistest.make(
    _strip_level_none_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "fastbuild",
    },
)

_strip_level_for_fastbuild_test = analysistest.make(
    _strip_level_for_fastbuild_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "fastbuild",
    },
)

def _strip_level_for_opt_test_impl(ctx):
    return _strip_level_test_impl(ctx, "debuginfo")

_strip_level_for_opt_test = analysistest.make(
    _strip_level_for_opt_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
    },
)

_strip_level_g_extra_rustc_flag_test = analysistest.make(
    _strip_level_none_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "fastbuild",
        str(Label("//rust/settings:extra_rustc_flag")): ["-g"],
    },
)

_ExecDepInfo = provider(
    doc = "The exec-configured dependency of `_with_exec_dep`.",
    fields = {"dep": "Target: the dependency, built for the exec configuration."},
)

def _with_exec_dep_impl(ctx):
    return [_ExecDepInfo(dep = ctx.attr.dep)]

_with_exec_dep = rule(
    doc = "Builds `dep` for the exec configuration of the test's transitioned configuration.",
    implementation = _with_exec_dep_impl,
    attrs = {
        "dep": attr.label(
            cfg = "exec",
            mandatory = True,
        ),
    },
)

def _exec_strip_level_test_impl(ctx, expected_level):
    env = analysistest.begin(ctx)
    exec_dep = analysistest.target_under_test(env)[_ExecDepInfo].dep
    action = [a for a in exec_dep.actions if a.mnemonic == "Rustc"][0]
    assert_argv_contains(env, action, "--codegen=strip={}".format(expected_level))
    return analysistest.end(env)

def _exec_strip_level_debuginfo_test_impl(ctx):
    return _exec_strip_level_test_impl(ctx, "debuginfo")

def _exec_strip_level_none_test_impl(ctx):
    return _exec_strip_level_test_impl(ctx, "none")

_exec_strip_level_for_fastbuild_test = analysistest.make(
    _exec_strip_level_debuginfo_test_impl,
    config_settings = {
        "//command_line_option:host_compilation_mode": "fastbuild",
    },
)

_exec_strip_level_for_dbg_test = analysistest.make(
    _exec_strip_level_none_test_impl,
    config_settings = {
        "//command_line_option:host_compilation_mode": "dbg",
    },
)

_exec_strip_level_none_for_fastbuild_test = analysistest.make(
    _exec_strip_level_none_test_impl,
    config_settings = {
        "//command_line_option:host_compilation_mode": "fastbuild",
    },
)

_TargetAndExecDepInfo = provider(
    doc = "The target- and exec-configured builds of the dependency of `_with_target_and_exec_dep`.",
    fields = {
        "exec_dep": "Target: the dependency, built for the exec configuration.",
        "target_dep": "Target: the dependency, built for the target configuration.",
    },
)

def _with_target_and_exec_dep_impl(ctx):
    return [_TargetAndExecDepInfo(target_dep = ctx.attr.target_dep, exec_dep = ctx.attr.exec_dep)]

_with_target_and_exec_dep = rule(
    doc = "Builds one dependency for both the target and the exec configuration.",
    implementation = _with_target_and_exec_dep_impl,
    attrs = {
        "exec_dep": attr.label(
            cfg = "exec",
            mandatory = True,
        ),
        "target_dep": attr.label(
            mandatory = True,
        ),
    },
)

def _strip_flags(dep):
    action = [a for a in dep.actions if a.mnemonic == "Rustc"][0]
    return [arg for arg in action.argv if arg.startswith("--codegen=strip=")]

def _target_exec_strip_parity_test_impl(ctx, expected_level):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_TargetAndExecDepInfo]
    target_flags = _strip_flags(info.target_dep)
    exec_flags = _strip_flags(info.exec_dep)

    # A crate built for both configurations must keep one Rustc command line,
    # so that under path mapping both builds share a cache entry.
    asserts.equals(env, target_flags, exec_flags)
    asserts.equals(env, ["--codegen=strip={}".format(expected_level)], target_flags)
    return analysistest.end(env)

def _target_exec_strip_parity_none_test_impl(ctx):
    return _target_exec_strip_parity_test_impl(ctx, "none")

def _target_exec_strip_parity_debuginfo_test_impl(ctx):
    return _target_exec_strip_parity_test_impl(ctx, "debuginfo")

_target_exec_strip_parity_for_dbg_test = analysistest.make(
    _target_exec_strip_parity_none_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:host_compilation_mode": "dbg",
    },
)

_target_exec_strip_parity_for_fastbuild_test = analysistest.make(
    _target_exec_strip_parity_debuginfo_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "fastbuild",
        "//command_line_option:host_compilation_mode": "fastbuild",
    },
)

_target_exec_strip_parity_for_opt_test = analysistest.make(
    _target_exec_strip_parity_debuginfo_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:host_compilation_mode": "opt",
    },
)

def strip_level_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    write_file(
        name = "bin_main",
        out = "main.rs",
        content = [
            "fn main() {}",
            "",
        ],
    )

    rust_binary(
        name = "bin",
        srcs = [":main.rs"],
        edition = "2021",
    )

    write_file(
        name = "lib_src",
        out = "lib.rs",
        content = [""],
    )

    rust_library(
        name = "lib",
        srcs = [":lib.rs"],
        edition = "2021",
    )

    rust_binary(
        name = "bin_with_debuginfo",
        srcs = [":main.rs"],
        edition = "2021",
        rustc_flags = ["-Cdebuginfo=2"],
    )

    rust_proc_macro(
        name = "proc_macro",
        srcs = [":lib.rs"],
        edition = "2021",
    )

    _with_exec_dep(
        name = "bin_exec",
        dep = ":bin",
    )

    _with_exec_dep(
        name = "proc_macro_exec",
        dep = ":proc_macro",
    )

    _with_exec_dep(
        name = "lib_exec",
        dep = ":lib",
    )

    _with_exec_dep(
        name = "bin_with_debuginfo_exec",
        dep = ":bin_with_debuginfo",
    )

    _with_target_and_exec_dep(
        name = "bin_target_and_exec",
        exec_dep = ":bin",
        target_dep = ":bin",
    )

    _with_target_and_exec_dep(
        name = "proc_macro_target_and_exec",
        exec_dep = ":proc_macro",
        target_dep = ":proc_macro",
    )

    _strip_level_for_dbg_test(
        name = "strip_level_for_dbg_test",
        target_under_test = ":bin",
    )

    _strip_level_for_fastbuild_test(
        name = "strip_level_for_fastbuild_test",
        target_under_test = ":bin",
    )

    _strip_level_for_opt_test(
        name = "strip_level_for_opt_test",
        target_under_test = ":bin",
    )

    _strip_level_none_for_fastbuild_test(
        name = "strip_level_for_fastbuild_lib_test",
        target_under_test = ":lib",
    )

    _strip_level_none_for_fastbuild_test(
        name = "strip_level_for_fastbuild_debuginfo_flag_test",
        target_under_test = ":bin_with_debuginfo",
    )

    _exec_strip_level_for_fastbuild_test(
        name = "exec_strip_level_for_fastbuild_test",
        target_under_test = ":bin_exec",
    )

    _exec_strip_level_for_fastbuild_test(
        name = "exec_strip_level_for_fastbuild_proc_macro_test",
        target_under_test = ":proc_macro_exec",
    )

    _exec_strip_level_for_dbg_test(
        name = "exec_strip_level_for_dbg_test",
        target_under_test = ":bin_exec",
    )

    _exec_strip_level_none_for_fastbuild_test(
        name = "exec_strip_level_for_fastbuild_lib_test",
        target_under_test = ":lib_exec",
    )

    _exec_strip_level_none_for_fastbuild_test(
        name = "exec_strip_level_for_fastbuild_debuginfo_flag_test",
        target_under_test = ":bin_with_debuginfo_exec",
    )

    _strip_level_g_extra_rustc_flag_test(
        name = "strip_level_for_fastbuild_g_extra_rustc_flag_test",
        target_under_test = ":bin",
    )

    _target_exec_strip_parity_for_dbg_test(
        name = "target_exec_strip_parity_for_dbg_test",
        target_under_test = ":bin_target_and_exec",
    )

    _target_exec_strip_parity_for_fastbuild_test(
        name = "target_exec_strip_parity_for_fastbuild_test",
        target_under_test = ":bin_target_and_exec",
    )

    _target_exec_strip_parity_for_fastbuild_test(
        name = "target_exec_strip_parity_for_fastbuild_proc_macro_test",
        target_under_test = ":proc_macro_target_and_exec",
    )

    _target_exec_strip_parity_for_opt_test(
        name = "target_exec_strip_parity_for_opt_test",
        target_under_test = ":bin_target_and_exec",
    )

    native.test_suite(
        name = name,
        tests = [
            ":exec_strip_level_for_dbg_test",
            ":exec_strip_level_for_fastbuild_debuginfo_flag_test",
            ":exec_strip_level_for_fastbuild_lib_test",
            ":exec_strip_level_for_fastbuild_proc_macro_test",
            ":exec_strip_level_for_fastbuild_test",
            ":strip_level_for_dbg_test",
            ":strip_level_for_fastbuild_debuginfo_flag_test",
            ":strip_level_for_fastbuild_g_extra_rustc_flag_test",
            ":strip_level_for_fastbuild_lib_test",
            ":strip_level_for_fastbuild_test",
            ":strip_level_for_opt_test",
            ":target_exec_strip_parity_for_dbg_test",
            ":target_exec_strip_parity_for_fastbuild_proc_macro_test",
            ":target_exec_strip_parity_for_fastbuild_test",
            ":target_exec_strip_parity_for_opt_test",
        ],
    )
