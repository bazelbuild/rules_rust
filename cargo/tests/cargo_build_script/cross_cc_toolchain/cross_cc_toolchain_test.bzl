"""Analysis tests for the cc-rs `HOST_*` and `TARGET_*` variables of `cargo_build_script`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "action_config", "feature", "flag_group", "flag_set", "tool")
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

def _cc_config_impl(ctx):
    prefix = "/fake/{}/".format(ctx.attr.kind)
    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "test-" + ctx.attr.kind,
        host_system_name = "unknown",
        target_system_name = "unknown",
        target_cpu = "unknown",
        target_libc = "unknown",
        compiler = "unknown",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        action_configs = [
            action_config(action_name = ACTION_NAMES.c_compile, tools = [tool(path = prefix + "cc")]),
            action_config(action_name = ACTION_NAMES.cpp_compile, tools = [tool(path = prefix + "c++")]),
            action_config(action_name = ACTION_NAMES.cpp_link_static_library, tools = [tool(path = prefix + "ar")]),
            action_config(action_name = ACTION_NAMES.cpp_link_executable, tools = [tool(path = prefix + "cc")]),
        ],
        features = [
            feature(
                name = "flags",
                enabled = True,
                flag_sets = [flag_set(
                    actions = [ACTION_NAMES.c_compile, ACTION_NAMES.cpp_compile],
                    flag_groups = [flag_group(flags = ["-D" + ctx.attr.kind.upper()])],
                )],
            ),
        ],
    )

_cc_config = rule(
    implementation = _cc_config_impl,
    attrs = {"kind": attr.string(mandatory = True)},
    provides = [CcToolchainConfigInfo],
)

def _find_cargo_action(env):
    for action in analysistest.target_under_test(env).actions:
        if action.mnemonic == "CargoBuildScriptRun":
            return action
    fail("Could not find CargoBuildScriptRun action")

def _cross_test_impl(ctx):
    env = analysistest.begin(ctx)
    action_env = _find_cargo_action(env).env
    expected = {
        "AR": "/fake/target/ar",
        "CC": "/fake/target/cc",
        "CXX": "/fake/target/c++",
        "HOST": "x86_64-unknown-linux-gnu",
        "HOST_AR": "/fake/exec/ar",
        "HOST_CC": "/fake/exec/cc",
        "HOST_CXX": "/fake/exec/c++",
        "TARGET": "aarch64-unknown-linux-gnu",
        "TARGET_AR": "/fake/target/ar",
        "TARGET_CC": "/fake/target/cc",
        "TARGET_CXX": "/fake/target/c++",
    }
    for name, value in expected.items():
        asserts.equals(env, value, action_env.get(name), name)
    for name in ("HOST_CFLAGS", "HOST_CXXFLAGS"):
        flags = action_env.get(name, "").split(" ")
        asserts.true(env, "-DEXEC" in flags, "{}: {}".format(name, flags))
        asserts.false(env, "-DTARGET" in flags, "{}: {}".format(name, flags))
    for name in ("CFLAGS", "CXXFLAGS"):
        flags = action_env[name].split(" ")
        asserts.true(env, "-DTARGET" in flags, "{}: {}".format(name, flags))
        asserts.false(env, "-DEXEC" in flags, "{}: {}".format(name, flags))
    return analysistest.end(env)

_CONFIG = {
    "//command_line_option:extra_toolchains": [
        str(Label(":rust_toolchain")),
        str(Label(":target_cc_toolchain")),
        str(Label(":exec_cc_toolchain")),
    ],
    "//command_line_option:platforms": str(Label(":cross_platform")),
}

_cross_test = analysistest.make(
    _cross_test_impl,
    config_settings = _CONFIG,
)

def _no_cc_test_impl(ctx):
    env = analysistest.begin(ctx)
    action_env = _find_cargo_action(env).env
    for var in ("AR", "CC", "CXX", "CFLAGS", "CXXFLAGS"):
        for prefix in ("HOST_", "TARGET_"):
            asserts.false(env, prefix + var in action_env, prefix + var)
    return analysistest.end(env)

_no_cc_test = analysistest.make(
    _no_cc_test_impl,
    config_settings = dict(
        _CONFIG,
        **{str(Label("//cargo/settings:use_cc_toolchain")): False}
    ),
)

def _cc_toolchain(kind, target_compatible_with):
    _cc_config(name = kind + "_cc_config", kind = kind)
    cc_toolchain(
        name = kind + "_cc_toolchain_impl",
        all_files = ":empty",
        compiler_files = ":empty",
        dwp_files = ":empty",
        linker_files = ":empty",
        objcopy_files = ":empty",
        strip_files = ":empty",
        supports_param_files = 0,
        toolchain_config = ":{}_cc_config".format(kind),
        toolchain_identifier = "test-" + kind,
    )
    native.toolchain(
        name = kind + "_cc_toolchain",
        target_compatible_with = target_compatible_with,
        toolchain = ":{}_cc_toolchain_impl".format(kind),
        toolchain_type = "@rules_cc//cc:toolchain_type",
    )

def cross_cc_toolchain_test_suite(name):
    """Entry-point macro for the cross cc toolchain tests.

    Args:
        name: test suite name
    """
    native.constraint_setting(name = "cross_setting", default_constraint_value = ":native")
    native.constraint_value(name = "cross", constraint_setting = ":cross_setting")
    native.constraint_value(name = "native", constraint_setting = ":cross_setting")
    native.platform(
        name = "cross_platform",
        constraint_values = [
            "@platforms//cpu:aarch64",
            "@platforms//os:linux",
            ":cross",
        ],
    )
    native.filegroup(name = "empty")

    _cc_toolchain("target", [":cross"])
    _cc_toolchain("exec", [":native"])

    rust_toolchain(
        name = "rust_toolchain_impl",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-linux-gnu",
        linker = ":mock_linker",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "aarch64-unknown-linux-gnu",
    )
    native.toolchain(
        name = "rust_toolchain",
        target_compatible_with = [":cross"],
        toolchain = ":rust_toolchain_impl",
        toolchain_type = "@rules_rust//rust:toolchain",
    )
    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for tool in ["mock_linker", "mock_rustc", "mock_rustdoc"]:
        write_file(name = tool, out = tool + ".sh", content = [], is_executable = True)

    cargo_build_script(
        name = "build_script",
        edition = "2018",
        srcs = ["build.rs"],
        tags = ["manual"],
    )

    _cross_test(name = "cross_test", target_under_test = ":build_script")
    _no_cc_test(name = "no_cc_test", target_under_test = ":build_script")

    native.test_suite(name = name, tests = [":cross_test", ":no_cc_test"])
