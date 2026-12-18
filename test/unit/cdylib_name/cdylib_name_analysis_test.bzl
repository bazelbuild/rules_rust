"""Analysis tests for the name we assign to cdylib libraries."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_shared_library")

def _cdylib_name_test_impl(env, target):
    files = sorted([f.basename for f in target[DefaultInfo].files.to_list()])
    env.expect.that_collection([
        ["libcdylib_name_test_something.so"],
        ["libcdylib_name_test_something.dylib"],
        ["cdylib_name_test_something.dll", "cdylib_name_test_something.dll.lib"],
        ["cdylib_name_test_something.dll", "libcdylib_name_test_something.dll.a"],
    ]).contains(files)

def _windows_cdylib_name_test_impl(env, target):
    env.expect.that_collection([f.basename for f in target[DefaultInfo].files.to_list()]).contains_exactly([
        "cdylib_name_test_something.dll",
        env.ctx.attr.import_library,
    ])

def cdylib_name_analysis_test_suite(name):
    """Tests the outputs of a rust_shared_library on the host and Windows ABIs.

    Args:
        name: The name of the test suite.
    """
    util.helper_target(
        rust_shared_library,
        name = "cdylib_name_test_something",
        srcs = ["lib.rs"],
        edition = "2018",
    )

    analysis_test(
        name = "cdylib_name_test",
        target = ":cdylib_name_test_something",
        impl = _cdylib_name_test_impl,
    )

    tests = ["cdylib_name_test"]
    for abi, expected in {
        "gnu": "libcdylib_name_test_something.dll.a",
        "gnullvm": "libcdylib_name_test_something.dll.a",
        "msvc": "cdylib_name_test_something.dll.lib",
    }.items():
        test_name = "cdylib_name_{}_test".format(abi)
        analysis_test(
            name = test_name,
            target = ":cdylib_name_test_something",
            impl = _windows_cdylib_name_test_impl,
            attrs = {"import_library": attr.string()},
            attr_values = {"import_library": expected},
            config_settings = {
                "//command_line_option:extra_toolchains": [str(Label("//test/unit/dlltool:windows_{}_toolchain".format(abi)))],
                "//command_line_option:platforms": str(Label("//test/unit/dlltool:windows_" + abi)),
            },
        )
        tests.append(test_name)

    native.test_suite(name = name, tests = tests)
