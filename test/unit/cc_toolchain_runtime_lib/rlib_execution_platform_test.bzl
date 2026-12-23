"""Analysis tests for execution platform selection with and without a C++ toolchain."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_common", "rust_library")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")
load(":cc_toolchain_runtime_lib_test.bzl", "runtime_libs_cc_toolchain")

def _config_settings(with_cc):
    toolchains = [
        str(Label(":rust_only_toolchain")),
        str(Label(":rust_and_cc_toolchain")),
    ]
    if with_cc:
        toolchains.append(str(Label(":rust_and_cc/test_cc_toolchain")))
    return {
        "//command_line_option:extra_execution_platforms": [
            str(Label(":rust_only")),
            str(Label(":rust_and_cc")),
        ],
        "//command_line_option:extra_toolchains": toolchains,
        "//command_line_option:fission": ["yes"] if with_cc else ["no"],
        "//command_line_option:platforms": str(Label(":mock_target")),
        str(Label("//rust/settings:default_allocator_library")): str(Label("//rust/private/cc:empty")),
        str(Label("//rust/settings:skip_fission_for_rust")): False,
    }

def _rlib_execution_platform_test_impl(env, targets):
    rlib = env.expect.that_target(targets.rlib).action_named("Rustc")
    binary = env.expect.that_target(targets.binary).action_named("Rustc")

    rlib.argv().contains_predicate(matching.str_endswith("/rust_only_rustc.exe"))
    binary.argv().contains_predicate(matching.str_endswith("/rust_and_cc_rustc.exe"))
    binary.inputs().contains(targets.rlib[rust_common.crate_info].output)

def _rlib_execution_platform_test(name):
    analysis_test(
        name = name,
        impl = _rlib_execution_platform_test_impl,
        targets = {
            "binary": ":binary",
            "rlib": ":rlib",
        },
        config_settings = _config_settings(with_cc = True),
    )

def _binary_requires_cc_toolchain_test_impl(env, targets):
    env.expect.that_target(targets.rlib).failures().has_size(0)
    env.expect.that_target(targets.binary).failures().contains_predicate(
        matching.contains("requires a C++ toolchain because `linker_preference` is `cc`"),
    )

def _binary_requires_cc_toolchain_test(name):
    analysis_test(
        name = name,
        impl = _binary_requires_cc_toolchain_test_impl,
        targets = {
            "binary": ":binary",
            "rlib": ":rlib",
        },
        config_settings = _config_settings(with_cc = False),
        expect_failure = True,
    )

def _define_toolchains():
    native.constraint_setting(name = "role")
    for role in ["rust_only", "rust_and_cc", "mock_target"]:
        native.constraint_value(
            name = role + "_role",
            constraint_setting = ":role",
        )
        native.platform(
            name = role,
            constraint_values = [":" + role + "_role"],
            parents = [] if role == "mock_target" else ["@platforms//host"],
        )

    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for role in ["rust_only", "rust_and_cc"]:
        write_file(
            name = role + "_rustc",
            out = role + "_rustc.exe",
            content = [],
            is_executable = True,
        )
        util.helper_target(
            rust_toolchain,
            name = role + "_toolchain_impl",
            binary_ext = "",
            dylib_ext = ".so",
            exec_triple = "x86_64-unknown-linux-gnu",
            global_allocator_library = "//rust/private/cc:empty",
            linker = ":linker_file",
            linker_preference = "cc",
            rust_std = ":std_libs",
            rustc = ":" + role + "_rustc",
            staticlib_ext = ".a",
            stdlib_linkflags = [],
            target_triple = "x86_64-unknown-linux-gnu",
        )
        native.toolchain(
            name = role + "_toolchain",
            exec_compatible_with = [":" + role + "_role"],
            target_compatible_with = [":mock_target_role"],
            toolchain = ":" + role + "_toolchain_impl",
            toolchain_type = "//rust:toolchain_type",
        )
    runtime_libs_cc_toolchain(
        name = "rust_and_cc",
        exec_compatible_with = [":rust_and_cc_role"],
        target_compatible_with = [":mock_target_role"],
    )

def rlib_execution_platform_test_suite(name):
    """Tests platform selection for an rlib and the binary that links it.

    Args:
        name: The test suite name.
    """
    _define_toolchains()
    util.helper_target(
        rust_library,
        name = "rlib",
        srcs = ["lib.rs"],
        edition = "2021",
    )
    util.helper_target(
        rust_binary,
        name = "binary",
        srcs = ["lib.rs"],
        edition = "2021",
        experimental_use_cc_common_link = 0,
        deps = [":rlib"],
    )
    test_suite(
        name = name,
        tests = [
            _rlib_execution_platform_test,
            _binary_requires_cc_toolchain_test,
        ],
    )
