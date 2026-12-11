"""Analysis tests for locating the Apple SDK with no C++ toolchain."""

load("@apple_support//xcode:xcode_config.bzl", "xcode_config")
load("@apple_support//xcode:xcode_version.bzl", "xcode_version")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_binary", "rust_library")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

_XCODE_ENV = ["APPLE_SDK_PLATFORM", "APPLE_SDK_VERSION_OVERRIDE", "XCODE_VERSION_OVERRIDE"]

def _rustc_action(env):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(actions))
    return actions[0]

def _xcode_env_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env)

    asserts.equals(env, ctx.attr.sdk_platform, action.env.get("APPLE_SDK_PLATFORM"))
    asserts.equals(env, ctx.attr.sdk_version, action.env.get("APPLE_SDK_VERSION_OVERRIDE"))
    asserts.equals(env, "16.2.0.16C5032a", action.env.get("XCODE_VERSION_OVERRIDE"))

    return analysistest.end(env)

def _no_xcode_env_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env)

    for key in _XCODE_ENV:
        asserts.false(env, key in action.env, "Unexpected {} in {}".format(key, action.env))

    return analysistest.end(env)

def _cc_common_link_required_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "is linked with `cc_common.link` but no C++ toolchain is available for it")
    return analysistest.end(env)

def _cc_common_link_not_required_test_impl(ctx):
    env = analysistest.begin(ctx)

    # The target analyzes and rustc is the one linking, if anything is.
    action = _rustc_action(env)
    asserts.equals(env, ctx.attr.links, bool([arg for arg in action.argv if arg.startswith("--codegen=linker=")]))

    return analysistest.end(env)

def _toolchain_requirements_test_impl(ctx):
    env = analysistest.begin(ctx)
    toolchain = analysistest.target_under_test(env)[platform_common.ToolchainInfo]

    # Starlark cannot read an action's execution requirements, so check what
    # the toolchain hands to the action instead.
    asserts.equals(
        env,
        ctx.attr.requires_xcode,
        "requires-darwin" in toolchain.xcode_execution_requirements,
    )
    asserts.equals(env, ctx.attr.requires_xcode, bool(toolchain.xcode_env))

    return analysistest.end(env)

_toolchain_requirements_test = analysistest.make(
    _toolchain_requirements_test_impl,
    attrs = {
        "requires_xcode": attr.bool(mandatory = True),
    },
)

def _config_settings(platform, **kwargs):
    return {
        # The mock toolchains cannot execute, so coverage must not build the targets.
        "//command_line_option:collect_code_coverage": False,
        "//command_line_option:extra_toolchains": [
            str(Label(":macos_toolchain")),
            str(Label(":ios_simulator_toolchain")),
            str(Label(":linux_exec_toolchain")),
        ],
        "//command_line_option:platforms": str(Label(platform)),
    } | kwargs

_XCODE_ENV_ATTRS = {
    "sdk_platform": attr.string(mandatory = True),
    "sdk_version": attr.string(mandatory = True),
}

_macos_xcode_env_test = analysistest.make(
    _xcode_env_test_impl,
    attrs = _XCODE_ENV_ATTRS,
    config_settings = _config_settings(":macos"),
)

_ios_simulator_xcode_env_test = analysistest.make(
    _xcode_env_test_impl,
    attrs = _XCODE_ENV_ATTRS,
    config_settings = _config_settings(":ios_simulator"),
)

# An rlib is not linked, so it needs no SDK.
_rlib_no_xcode_env_test = analysistest.make(
    _no_xcode_env_test_impl,
    config_settings = _config_settings(":macos"),
)

# An `SDKROOT` from `--action_env` means the user picked the SDK.
_user_sdkroot_no_xcode_env_test = analysistest.make(
    _no_xcode_env_test_impl,
    config_settings = _config_settings(":macos", **{
        "//command_line_option:action_env": ["SDKROOT=/some/sdk"],
    }),
)

# Xcode cannot run on Linux, so cross compiling to Apple must not require it.
_linux_exec_no_xcode_env_test = analysistest.make(
    _no_xcode_env_test_impl,
    config_settings = _config_settings(":macos_from_linux"),
)

# `cc_common.link` cannot link without a C++ toolchain, whether a target asks
# for it or the toolchain wide setting does.
_cc_common_link_attr_test = analysistest.make(
    _cc_common_link_required_test_impl,
    config_settings = _config_settings(":macos"),
    expect_failure = True,
)

_cc_common_link_setting_test = analysistest.make(
    _cc_common_link_required_test_impl,
    config_settings = _config_settings(":macos", **{
        str(Label("//rust/settings:experimental_use_cc_common_link")): True,
    }),
    expect_failure = True,
)

# The toolchain wide setting only reaches targets that would link with
# `cc_common.link`: a library has nothing to link and a target can opt out.
_cc_common_link_setting_not_required_test = analysistest.make(
    _cc_common_link_not_required_test_impl,
    attrs = {
        "links": attr.bool(mandatory = True),
    },
    config_settings = _config_settings(":macos", **{
        str(Label("//rust/settings:experimental_use_cc_common_link")): True,
    }),
)

def _mock_toolchain(name, *, exec_triple, target_triple, constraint):
    rust_toolchain(
        name = name + "_impl",
        allocator_library = "//rust/private/cc:empty",
        binary_ext = "",
        dylib_ext = ".dylib",
        exec_triple = exec_triple,
        global_allocator_library = "//rust/private/cc:empty",
        linker = ":mock_linker",
        linker_type = "direct",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = target_triple,
        xcode_config = ":xcode_config",
    )
    native.toolchain(
        name = name,
        target_compatible_with = [constraint],
        toolchain = name + "_impl",
        toolchain_type = "@rules_rust//rust:toolchain",
    )

def xcode_test_suite(name):
    """Entry-point macro for the Xcode tests.

    Args:
        name: test suite name
    """

    # Bazel 7 only has the native rules and later versions only the Starlark ones.
    xcode_version_rule = getattr(native, "xcode_version", xcode_version)
    xcode_config_rule = getattr(native, "xcode_config", xcode_config)

    xcode_version_rule(
        name = "xcode_16_2",
        default_ios_sdk_version = "18.2",
        default_macos_sdk_version = "15.2",
        version = "16.2.0.16C5032a",
    )
    xcode_config_rule(
        name = "xcode_config",
        default = ":xcode_16_2",
        versions = [":xcode_16_2"],
    )

    # Platforms no registered C++ toolchain matches, so the Rust toolchain is
    # the only source of the SDK. They have no `os` or `cpu` constraint
    # because the Apple C++ toolchains of a macOS host would match those.
    native.constraint_setting(name = "mock")
    for platform in ["macos", "ios_simulator", "macos_from_linux"]:
        native.constraint_value(name = platform + "_mock", constraint_setting = ":mock")
        native.platform(
            name = platform,
            constraint_values = [":{}_mock".format(platform)],
        )

    _mock_toolchain(
        name = "macos_toolchain",
        constraint = ":macos_mock",
        exec_triple = "aarch64-apple-darwin",
        target_triple = "aarch64-apple-darwin",
    )
    _mock_toolchain(
        name = "ios_simulator_toolchain",
        constraint = ":ios_simulator_mock",
        exec_triple = "aarch64-apple-darwin",
        target_triple = "aarch64-apple-ios-sim",
    )
    _mock_toolchain(
        name = "linux_exec_toolchain",
        constraint = ":macos_from_linux_mock",
        exec_triple = "x86_64-unknown-linux-gnu",
        target_triple = "aarch64-apple-darwin",
    )

    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for tool in ["mock_linker", "mock_rustc", "mock_rustdoc"]:
        write_file(name = tool, out = tool + ".exe", content = [], is_executable = True)

    rust_binary(
        name = "bin",
        srcs = ["main.rs"],
        edition = "2021",
        # There is no C++ toolchain for `cc_common.link` to use.
        experimental_use_cc_common_link = 0,
        tags = ["manual"],
    )
    rust_binary(
        name = "cc_common_link_bin",
        srcs = ["main.rs"],
        edition = "2021",
        experimental_use_cc_common_link = 1,
        tags = ["manual"],
    )
    rust_binary(
        name = "cc_common_link_default_bin",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual"],
    )
    rust_library(
        name = "lib",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual"],
    )

    _macos_xcode_env_test(
        name = "macos_xcode_env_test",
        sdk_platform = "MacOSX",
        sdk_version = "15.2",
        target_under_test = ":bin",
    )
    _ios_simulator_xcode_env_test(
        name = "ios_simulator_xcode_env_test",
        sdk_platform = "iPhoneSimulator",
        sdk_version = "18.2",
        target_under_test = ":bin",
    )
    _rlib_no_xcode_env_test(
        name = "rlib_no_xcode_env_test",
        target_under_test = ":lib",
    )
    _user_sdkroot_no_xcode_env_test(
        name = "user_sdkroot_no_xcode_env_test",
        target_under_test = ":bin",
    )
    _linux_exec_no_xcode_env_test(
        name = "linux_exec_no_xcode_env_test",
        target_under_test = ":bin",
    )

    _cc_common_link_attr_test(
        name = "cc_common_link_attr_test",
        target_under_test = ":cc_common_link_bin",
    )
    _cc_common_link_setting_test(
        name = "cc_common_link_setting_test",
        target_under_test = ":cc_common_link_default_bin",
    )

    _cc_common_link_setting_not_required_test(
        name = "cc_common_link_setting_lib_test",
        links = False,
        target_under_test = ":lib",
    )
    _cc_common_link_setting_not_required_test(
        name = "cc_common_link_setting_opt_out_test",
        links = True,
        target_under_test = ":bin",
    )

    _toolchain_requirements_test(
        name = "macos_toolchain_requirements_test",
        requires_xcode = True,
        target_under_test = ":macos_toolchain_impl",
    )
    _toolchain_requirements_test(
        name = "linux_exec_toolchain_requirements_test",
        requires_xcode = False,
        target_under_test = ":linux_exec_toolchain_impl",
    )

    native.test_suite(
        name = name,
        tests = [
            ":cc_common_link_attr_test",
            ":cc_common_link_setting_lib_test",
            ":cc_common_link_setting_opt_out_test",
            ":cc_common_link_setting_test",
            ":ios_simulator_xcode_env_test",
            ":linux_exec_no_xcode_env_test",
            ":linux_exec_toolchain_requirements_test",
            ":macos_toolchain_requirements_test",
            ":macos_xcode_env_test",
            ":rlib_no_xcode_env_test",
            ":user_sdkroot_no_xcode_env_test",
        ],
    )
