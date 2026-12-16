"""Starlark tests for `rust_toolchain.strip_level`"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary")

def _strip_level_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").contains_at_least_args([
        "--codegen=strip=" + env.ctx.attr.expected_level,
    ])

def _strip_level_test(name, compilation_mode, expected_level):
    util.helper_target(
        write_file,
        name = name + "_main",
        out = name + "_main.rs",
        content = [
            "fn main() {}",
            "",
        ],
    )

    util.helper_target(
        rust_binary,
        name = name + "_bin",
        srcs = [":" + name + "_main.rs"],
        edition = "2021",
    )

    analysis_test(
        name = name,
        impl = _strip_level_test_impl,
        target = ":" + name + "_bin",
        config_settings = {
            "//command_line_option:compilation_mode": compilation_mode,
        },
        attrs = {
            "expected_level": attr.string(mandatory = True),
        },
        attr_values = {
            "expected_level": expected_level,
        },
    )

def _strip_level_for_dbg_test(name):
    _strip_level_test(
        name = name,
        compilation_mode = "dbg",
        expected_level = "none",
    )

def _strip_level_for_fastbuild_test(name):
    _strip_level_test(
        name = name,
        compilation_mode = "fastbuild",
        expected_level = "none",
    )

def _strip_level_for_opt_test(name):
    _strip_level_test(
        name = name,
        compilation_mode = "opt",
        expected_level = "debuginfo",
    )

def strip_level_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _strip_level_for_dbg_test,
            _strip_level_for_fastbuild_test,
            _strip_level_for_opt_test,
        ],
    )
