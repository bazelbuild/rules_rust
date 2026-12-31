"""Unittests for the inputs of the action that runs a cargo build script."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//cargo:defs.bzl", "cargo_build_script")

def _find_action(tut, mnemonic):
    for action in tut.actions:
        if action.mnemonic == mnemonic:
            return action
    fail("Could not find {} action".format(mnemonic))

def _target_selected_tool_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "CargoBuildScriptRun")
    inputs = [f.short_path for f in action.inputs.to_list()]
    asserts.true(
        env,
        "cargo/tests/cargo_build_script/tools_target_select/tool.sh" in inputs,
        "The tool selected for the target platform is not an input of the build script action: {}".format(inputs),
    )
    return analysistest.end(env)

# The build script binary is built for the exec platform, so a `select` in
# `tools` that only matches the target platform drops the tool from the
# binary's runfiles. The action that runs the script must still get it.
target_selected_tool_test = analysistest.make(
    _target_selected_tool_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label(":target_with_tool")),
    },
)

def tools_target_select_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    native.constraint_setting(name = "tool_side")

    native.constraint_value(
        name = "with_tool",
        constraint_setting = ":tool_side",
    )

    native.platform(
        name = "target_with_tool",
        constraint_values = [":with_tool"],
        parents = ["@bazel_tools//tools:host_platform"],
    )

    native.config_setting(
        name = "target_has_tool",
        constraint_values = [":with_tool"],
    )

    write_file(
        name = "tool",
        out = "tool.sh",
        content = ["#!/bin/sh", ""],
        is_executable = True,
    )

    cargo_build_script(
        name = "build_script",
        srcs = ["build.rs"],
        edition = "2021",
        tags = ["manual"],
        tools = select({
            ":target_has_tool": [":tool"],
            "//conditions:default": [],
        }),
    )

    target_selected_tool_test(
        name = "target_selected_tool_test",
        target_under_test = ":build_script",
    )

    native.test_suite(
        name = name,
        tests = [":target_selected_tool_test"],
    )
