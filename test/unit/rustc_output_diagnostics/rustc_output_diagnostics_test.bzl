"""Unittests for settings that must reach the exec configuration.

The tests set `--incompatible_exclude_starlark_flags_from_exec_config`, so
a setting without `scope = "universal"` does not reach the exec configuration.
They are skipped on Bazel versions without that flag.
"""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//rust:defs.bzl", "rust_library")
load("//test/unit:common.bzl", "assert_argv_contains")

_EXCLUDE_SUPPORTED = bazel_features.toolchains.has_default_test_toolchain_type

_EXCLUDE_STARLARK_FLAGS_FROM_EXEC = {
    "//command_line_option:incompatible_exclude_starlark_flags_from_exec_config": True,
} if _EXCLUDE_SUPPORTED else {}

_ExecCrateActionsInfo = provider(
    doc = "The actions of a crate built in the exec configuration.",
    fields = {"actions": "list[Action]: The crate's actions."},
)

def _exec_crate_impl(ctx):
    return [
        ctx.attr.crate[OutputGroupInfo],
        _ExecCrateActionsInfo(actions = ctx.attr.crate.actions),
    ]

_exec_crate = rule(
    implementation = _exec_crate_impl,
    doc = "Forwards the output groups and actions of a crate built in the exec configuration.",
    attrs = {
        "crate": attr.label(cfg = "exec"),
    },
)

def _rustc_output_in_exec_test_impl(ctx):
    env = analysistest.begin(ctx)
    output_groups = analysistest.target_under_test(env)[OutputGroupInfo]
    asserts.true(env, hasattr(output_groups, "rustc_output"), "Expected a rustc_output output group in the exec configuration")
    if hasattr(output_groups, "rustc_output"):
        outputs = output_groups.rustc_output.to_list()
        asserts.true(env, len(outputs) > 0, "Expected a .rustc-output file in the exec configuration")
        for output in outputs:
            asserts.true(env, output.basename.endswith(".rustc-output"), "Expected %s to end with .rustc-output" % output)
    return analysistest.end(env)

rustc_output_in_exec_test = analysistest.make(
    _rustc_output_in_exec_test_impl,
    config_settings = {
        str(Label("//rust/settings:rustc_output_diagnostics")): True,
    } | _EXCLUDE_STARLARK_FLAGS_FROM_EXEC,
)

def _error_format_in_exec_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_under_test(env)[_ExecCrateActionsInfo].actions
    rustc_actions = [action for action in actions if action.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(rustc_actions), "Expected one Rustc action in the exec configuration")
    if rustc_actions:
        assert_argv_contains(env, rustc_actions[0], "--error-format=json")
    return analysistest.end(env)

error_format_in_exec_test = analysistest.make(
    _error_format_in_exec_test_impl,
    config_settings = {
        str(Label("//rust/settings:error_format")): "json",
    } | _EXCLUDE_STARLARK_FLAGS_FROM_EXEC,
)

def rustc_output_diagnostics_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    rust_library(
        name = "lib",
        srcs = ["lib.rs"],
        edition = "2021",
        tags = ["manual"],
    )

    _exec_crate(
        name = "exec_lib",
        crate = ":lib",
        tags = ["manual"],
    )

    rustc_output_in_exec_test(
        name = "rustc_output_in_exec_test",
        target_under_test = ":exec_lib",
        target_compatible_with = [] if _EXCLUDE_SUPPORTED else ["@platforms//:incompatible"],
    )

    error_format_in_exec_test(
        name = "error_format_in_exec_test",
        target_under_test = ":exec_lib",
        target_compatible_with = [] if _EXCLUDE_SUPPORTED else ["@platforms//:incompatible"],
    )

    native.test_suite(
        name = name,
        tests = [
            ":error_format_in_exec_test",
            ":rustc_output_in_exec_test",
        ],
    )
