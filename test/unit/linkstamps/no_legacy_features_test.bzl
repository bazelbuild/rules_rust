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
                ACTION_NAMES.linkstamp_compile,
                ACTION_NAMES.strip,
            ]
        ],
    )

_cc_config = rule(
    implementation = _cc_config_impl,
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

_linkstamp_compiled_test = analysistest.make(
    _linkstamp_compiled_test_impl,
    config_settings = {
        # The mock toolchain cannot execute, so coverage must not build the binary.
        "//command_line_option:collect_code_coverage": False,
        "//command_line_option:extra_toolchains": [str(Label(":no_legacy_features_cc_toolchain"))],
        "//command_line_option:platforms": str(Label(":no_legacy_features_platform")),
    },
)

def no_legacy_features_test_suite(name):
    """Entry-point macro for the tests.

    Args:
        name: test suite name
    """
    native.constraint_setting(name = "no_legacy_features_setting")
    native.constraint_value(
        name = "no_legacy_features",
        constraint_setting = ":no_legacy_features_setting",
    )
    native.platform(
        name = "no_legacy_features_platform",
        constraint_values = [":no_legacy_features"],
        parents = ["@platforms//host"],
    )

    _cc_config(name = "no_legacy_features_cc_config")
    native.filegroup(name = "no_legacy_features_empty")
    cc_toolchain(
        name = "no_legacy_features_cc_toolchain_impl",
        all_files = ":no_legacy_features_empty",
        compiler_files = ":no_legacy_features_empty",
        dwp_files = ":no_legacy_features_empty",
        linker_files = ":no_legacy_features_empty",
        objcopy_files = ":no_legacy_features_empty",
        strip_files = ":no_legacy_features_empty",
        supports_param_files = 0,
        toolchain_config = ":no_legacy_features_cc_config",
        toolchain_identifier = "no-legacy-features",
    )
    native.toolchain(
        name = "no_legacy_features_cc_toolchain",
        target_compatible_with = [":no_legacy_features"],
        toolchain = ":no_legacy_features_cc_toolchain_impl",
        toolchain_type = "@rules_cc//cc:toolchain_type",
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
        tags = ["manual"],
        deps = [":no_legacy_features_linkstamp"],
    )

    _linkstamp_compiled_test(
        name = "no_legacy_features_linkstamp_compiled_test",
        target_under_test = ":no_legacy_features_bin",
    )

    native.test_suite(
        name = name,
        tests = [":no_legacy_features_linkstamp_compiled_test"],
    )
