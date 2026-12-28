"""Analysis tests for `rust_toolchain.dlltool`."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_library")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

def _dlltool_used_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")

    dlltools = [f for f in action.actual.inputs.to_list() if f.basename == "mock_dlltool.exe"]
    env.expect.where(
        detail = "rust_toolchain.dlltool must be an input of the Rustc action",
    ).that_collection(dlltools).has_size(1)
    if dlltools:
        flags = [arg for arg in action.actual.argv if arg.startswith("--codegen=dlltool=")]
        env.expect.that_collection(flags).contains_exactly_predicates([
            matching.all(
                matching.str_startswith("--codegen=dlltool=bazel-out/"),
                matching.str_endswith(dlltools[0].short_path),
            ),
        ])

def _dlltool_not_used_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").argv().not_contains_predicate(
        matching.str_startswith("--codegen=dlltool="),
    )

def _define_shared_targets():
    native.constraint_setting(name = "abi")

    for abi in ["gnu", "msvc"]:
        native.constraint_value(
            name = abi,
            constraint_setting = ":abi",
        )

        native.platform(
            name = "windows_" + abi,
            constraint_values = [
                "@platforms//cpu:x86_64",
                "@platforms//os:windows",
                ":" + abi,
            ],
        )

        util.helper_target(
            rust_toolchain,
            name = "windows_{}_rust_toolchain".format(abi),
            binary_ext = ".exe",
            dlltool = ":mock_dlltool",
            dylib_ext = ".dll",
            exec_triple = "x86_64-unknown-linux-gnu",
            rust_doc = ":mock_rustdoc",
            rust_std = ":std_libs",
            rustc = ":mock_rustc",
            staticlib_ext = ".a" if abi == "gnu" else ".lib",
            stdlib_linkflags = [],
            target_triple = "x86_64-pc-windows-" + abi,
        )

        native.toolchain(
            name = "windows_{}_toolchain".format(abi),
            target_compatible_with = [":" + abi],
            toolchain = ":windows_{}_rust_toolchain".format(abi),
            toolchain_type = "@rules_rust//rust:toolchain",
        )

    util.helper_target(
        rust_stdlib_filegroup,
        name = "std_libs",
        srcs = [],
    )

    for tool in ["mock_dlltool", "mock_rustc", "mock_rustdoc"]:
        util.helper_target(
            write_file,
            name = tool,
            out = tool + ".exe",
            content = [],
            is_executable = True,
        )

def _dlltool_used_test(name):
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        edition = "2021",
    )
    analysis_test(
        name = name,
        impl = _dlltool_used_test_impl,
        target = ":" + name + "_lib",
        config_settings = {
            "//command_line_option:extra_toolchains": [str(Label(":windows_gnu_toolchain"))],
            "//command_line_option:platforms": str(Label(":windows_gnu")),
        },
    )

def _dlltool_not_used_msvc_test(name):
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        edition = "2021",
    )
    analysis_test(
        name = name,
        impl = _dlltool_not_used_test_impl,
        target = ":" + name + "_lib",
        config_settings = {
            "//command_line_option:extra_toolchains": [str(Label(":windows_msvc_toolchain"))],
            "//command_line_option:platforms": str(Label(":windows_msvc")),
        },
    )

def dlltool_test_suite(name):
    """Entry-point macro for `rust_toolchain.dlltool` tests.

    Args:
        name: test suite name
    """
    _define_shared_targets()

    test_suite(
        name = name,
        tests = [
            _dlltool_not_used_msvc_test,
            _dlltool_used_test,
        ],
    )
