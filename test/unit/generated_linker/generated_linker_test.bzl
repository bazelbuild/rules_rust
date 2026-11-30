"""Path mapping of a Rustc action whose cc_toolchain linker is a generated file."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "action_config", "tool")
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//rust:defs.bzl", "rust_binary")

_LINK_ACTIONS = [
    ACTION_NAMES.cpp_link_executable,
    ACTION_NAMES.cpp_link_dynamic_library,
    ACTION_NAMES.cpp_link_nodeps_dynamic_library,
]

def _generated_linker_cc_config_impl(ctx):
    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "generated-linker-cc-toolchain",
        host_system_name = "unknown",
        target_system_name = "unknown",
        target_cpu = "unknown",
        target_libc = "unknown",
        compiler = "unknown",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        action_configs = [
            action_config(action_name = name, tools = [tool(tool = ctx.file.linker)])
            for name in _LINK_ACTIONS
        ],
    )

_generated_linker_cc_config = rule(
    implementation = _generated_linker_cc_config_impl,
    attrs = {"linker": attr.label(allow_single_file = True)},
    provides = [CcToolchainConfigInfo],
)

def _with_extra_toolchain_transition_impl(_settings, attr):
    return {"//command_line_option:extra_toolchains": [attr.extra_toolchain]}

_with_extra_toolchain_transition = transition(
    implementation = _with_extra_toolchain_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:extra_toolchains"],
)

_ActionsInfo = provider(
    "The actions of the target built with the extra toolchain.",
    fields = {"actions": "List[Action]"},
)

def _with_extra_toolchain_impl(ctx):
    return [_ActionsInfo(actions = ctx.attr.target[0].actions)]

_with_extra_toolchain = rule(
    implementation = _with_extra_toolchain_impl,
    attrs = {
        "extra_toolchain": attr.label(),
        "target": attr.label(cfg = _with_extra_toolchain_transition),
    },
)

def _rustc_action(env, tut):
    for action in tut[_ActionsInfo].actions:
        if action.mnemonic == "Rustc":
            return action
    asserts.true(env, False, "no Rustc action found")
    return None

def _flag(action, prefix):
    for arg in action.argv:
        if arg.startswith(prefix):
            return arg[len(prefix):]
    return ""

# Under `--experimental_output_paths=strip`, an action that supports path
# mapping has every output path in its command line rewritten to
# `bazel-out/cfg/`, and one that does not keeps its configuration's directory.
_MAPPED = "bazel-out/cfg/"

def _mapped_linker_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env, analysistest.target_under_test(env))
    if action:
        out_dir = _flag(action, "--out-dir=")
        linker = _flag(action, "--codegen=linker=")
        asserts.true(env, out_dir.startswith(_MAPPED), "expected the Rustc action mapped, got --out-dir=" + out_dir)

        # The linker is mapped with the rest of the action: passed as a path
        # string it would still name the configuration's directory, which the
        # mapped action's sandbox does not have.
        asserts.true(env, linker.startswith(_MAPPED), "expected the generated linker mapped, got " + linker)
    return analysistest.end(env)

_mapped_linker_test = analysistest.make(
    _mapped_linker_test_impl,
    config_settings = {"//command_line_option:experimental_output_paths": "strip"},
)

def _unmapped_linker_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env, analysistest.target_under_test(env))
    if action:
        out_dir = _flag(action, "--out-dir=")
        linker = _flag(action, "--codegen=linker=")

        # A generated linker that is not among the toolchain's linker files can
        # only be passed as a path, so the action is left unmapped and the
        # linker's path stays valid.
        asserts.false(env, out_dir.startswith(_MAPPED), "expected the Rustc action unmapped, got --out-dir=" + out_dir)
        asserts.false(env, linker.startswith(_MAPPED), "expected the linker's own path, got " + linker)
    return analysistest.end(env)

_unmapped_linker_test = analysistest.make(
    _unmapped_linker_test_impl,
    config_settings = {"//command_line_option:experimental_output_paths": "strip"},
)

def _toolchain(name, linker, linker_files):
    _generated_linker_cc_config(
        name = name + "_config",
        linker = linker,
    )
    cc_toolchain(
        name = name + "_impl",
        all_files = linker_files,
        compiler_files = ":empty",
        dwp_files = ":empty",
        linker_files = linker_files,
        objcopy_files = ":empty",
        strip_files = ":empty",
        supports_param_files = 0,
        toolchain_config = ":" + name + "_config",
    )
    native.toolchain(
        name = name,
        toolchain = ":" + name + "_impl",
        toolchain_type = "@rules_cc//cc:toolchain_type",
    )

def generated_linker_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    native.filegroup(name = "empty")

    write_file(
        name = "generated_linker",
        out = "generated_linker.sh",
        content = ["#!/bin/sh", 'exec cc "$@"', ""],
        is_executable = True,
    )

    # The linker is among the toolchain's linker files, so it is passed as a
    # `File` and mapped with the rest of the action.
    _toolchain(
        name = "toolchain_with_linker_files",
        linker = ":generated_linker",
        linker_files = ":generated_linker",
    )

    # The linker is generated but missing from the toolchain's linker files, so
    # it can only be passed as a path, and the action must not be mapped.
    _toolchain(
        name = "toolchain_without_linker_files",
        linker = ":generated_linker",
        linker_files = ":empty",
    )

    rust_binary(
        name = "bin",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual", "nobuild"],
    )

    _with_extra_toolchain(
        name = "bin_with_linker_files",
        extra_toolchain = ":toolchain_with_linker_files",
        target = ":bin",
        tags = ["manual"],
    )

    _with_extra_toolchain(
        name = "bin_without_linker_files",
        extra_toolchain = ":toolchain_without_linker_files",
        target = ":bin",
        tags = ["manual"],
    )

    _mapped_linker_test(
        name = "generated_linker_is_mapped_test",
        target_under_test = ":bin_with_linker_files",
    )

    _unmapped_linker_test(
        name = "generated_linker_without_file_is_unmapped_test",
        target_under_test = ":bin_without_linker_files",
    )

    native.test_suite(
        name = name,
        tests = [
            ":generated_linker_is_mapped_test",
            ":generated_linker_without_file_is_unmapped_test",
        ],
    )
