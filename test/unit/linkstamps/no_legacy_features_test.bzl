"""Linkstamp tests for C++ toolchains that opt out of legacy features."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "action_config", "feature", "tool")
load("@rules_cc//cc:defs.bzl", "cc_library", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//rust:defs.bzl", "rust_binary")

def _cc_config_impl(ctx):
    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "no-legacy-features",
        host_system_name = "unknown",
        target_system_name = "unknown",
        target_cpu = "unknown",
        target_libc = "unknown",
        compiler = "unknown",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        # Without legacy features there is no `linkstamps` feature. The
        # toolchain from `apple_support` is configured this way.
        features = [feature(name = "no_legacy_features")],
        action_configs = [
            action_config(
                action_name = action_name,
                enabled = True,
                tools = [tool(path = "/usr/bin/false")],
            )
            for action_name in [
                ACTION_NAMES.c_compile,
                ACTION_NAMES.cpp_compile,
                ACTION_NAMES.cpp_link_dynamic_library,
                ACTION_NAMES.cpp_link_executable,
                ACTION_NAMES.cpp_link_static_library,
                ACTION_NAMES.strip,
            ] + ([ACTION_NAMES.linkstamp_compile] if ctx.attr.linkstamp_compile else [])
        ],
    )

_cc_config = rule(
    implementation = _cc_config_impl,
    attrs = {
        "linkstamp_compile": attr.bool(
            doc = "Whether the toolchain has an action config for `linkstamp-compile`.",
            default = True,
        ),
    },
    provides = [CcToolchainConfigInfo],
)

def _linkstamp_compiled_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)

    linkstamps = [a for a in actions if a.mnemonic == "CppLinkstampCompile"]
    asserts.equals(env, 1, len(linkstamps))

    rustc = [a for a in actions if a.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(rustc))
    if linkstamps and rustc:
        linkstamp_out = linkstamps[0].outputs.to_list()[0]
        asserts.true(
            env,
            linkstamp_out in rustc[0].inputs.to_list(),
            "Expected {} to be an input of the Rustc action".format(linkstamp_out.path),
        )

    return analysistest.end(env)

def _linkstamp_skipped_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)

    # Without a `linkstamp-compile` action the linkstamp is left out instead
    # of failing in `cc_common.register_linkstamp_compile_action`.
    asserts.equals(env, 0, len([a for a in actions if a.mnemonic == "CppLinkstampCompile"]))
    asserts.equals(env, 1, len([a for a in actions if a.mnemonic == "Rustc"]))

    return analysistest.end(env)

def _config_settings(name):
    return {
        # The mock toolchain cannot execute, so coverage must not build the binary.
        "//command_line_option:collect_code_coverage": False,
        "//command_line_option:extra_toolchains": [str(Label(":{}_cc_toolchain".format(name)))],
        "//command_line_option:platforms": str(Label(":{}_platform".format(name))),
    }

_linkstamp_compiled_test = analysistest.make(
    _linkstamp_compiled_test_impl,
    config_settings = _config_settings("no_legacy_features"),
)

_linkstamp_skipped_test = analysistest.make(
    _linkstamp_skipped_test_impl,
    config_settings = _config_settings("no_linkstamp_compile"),
)

def _cc_toolchain(name, linkstamp_compile):
    """Defines a mock C++ toolchain without legacy features and a platform that selects it.

    Args:
        name: The prefix of the targets.
        linkstamp_compile: Whether the toolchain has an action config for `linkstamp-compile`.
    """
    native.constraint_setting(name = name + "_setting")
    native.constraint_value(
        name = name,
        constraint_setting = ":{}_setting".format(name),
    )
    native.platform(
        name = name + "_platform",
        constraint_values = [":" + name],
        parents = ["@platforms//host"],
    )

    _cc_config(
        name = name + "_cc_config",
        linkstamp_compile = linkstamp_compile,
    )
    native.filegroup(name = name + "_empty")
    cc_toolchain(
        name = name + "_cc_toolchain_impl",
        all_files = ":{}_empty".format(name),
        compiler_files = ":{}_empty".format(name),
        dwp_files = ":{}_empty".format(name),
        linker_files = ":{}_empty".format(name),
        objcopy_files = ":{}_empty".format(name),
        strip_files = ":{}_empty".format(name),
        supports_param_files = 0,
        toolchain_config = ":{}_cc_config".format(name),
        toolchain_identifier = "no-legacy-features",
    )
    native.toolchain(
        name = name + "_cc_toolchain",
        target_compatible_with = [":" + name],
        toolchain = ":{}_cc_toolchain_impl".format(name),
        toolchain_type = "@rules_cc//cc:toolchain_type",
    )

def no_legacy_features_test_suite(name):
    """Entry-point macro for the tests.

    Args:
        name: test suite name
    """
    _cc_toolchain(
        name = "no_legacy_features",
        linkstamp_compile = True,
    )
    _cc_toolchain(
        name = "no_linkstamp_compile",
        linkstamp_compile = False,
    )

    cc_library(
        name = "no_legacy_features_linkstamp",
        linkstamp = "linkstamp.cc",
        tags = ["manual"],
    )
    rust_binary(
        name = "no_legacy_features_bin",
        srcs = ["foo.rs"],
        edition = "2018",
        # The linkstamp is only an input of the Rustc action when rustc
        # drives the link.
        experimental_use_cc_common_link = 0,
        tags = ["manual"],
        deps = [":no_legacy_features_linkstamp"],
    )

    _linkstamp_compiled_test(
        name = "no_legacy_features_linkstamp_compiled_test",
        target_under_test = ":no_legacy_features_bin",
    )
    _linkstamp_skipped_test(
        name = "no_linkstamp_compile_linkstamp_skipped_test",
        target_under_test = ":no_legacy_features_bin",
    )

    native.test_suite(
        name = name,
        tests = [
            ":no_legacy_features_linkstamp_compiled_test",
            ":no_linkstamp_compile_linkstamp_skipped_test",
        ],
    )
