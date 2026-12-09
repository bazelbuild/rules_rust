"""Analysis tests for the `lib_name` attribute of library rules."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_dylib_library", "rust_shared_library", "rust_static_library")

def _rustc_action(target):
    return [action for action in target.actions if action.mnemonic == "Rustc"][0]

def _expect_library_name(env, target, extensions, expected_basenames):
    files = target[DefaultInfo].files.to_list()
    library = [f for f in files if f.extension in extensions][0]
    env.expect.that_collection(expected_basenames).contains(library.basename)
    env.expect.that_action(_rustc_action(target)).argv().contains_predicate(
        matching.custom(
            "--emit=link=.../" + library.basename,
            lambda arg: arg.startswith("--emit=link=") and arg.endswith("/" + library.basename),
        ),
    )

def _cdylib_lib_name_test_impl(env, target):
    _expect_library_name(env, target, ("so", "dylib", "dll"), [
        "libtest-cdylib.so",
        "libtest-cdylib.dylib",
        "test-cdylib.dll",
    ])

def _cdylib_lib_name_test(name):
    util.helper_target(
        rust_shared_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        edition = "2018",
        lib_name = "test-cdylib",
    )

    analysis_test(
        name = name,
        target = name + "_lib",
        impl = _cdylib_lib_name_test_impl,
    )

def _staticlib_lib_name_test_impl(env, target):
    _expect_library_name(env, target, ("a", "lib"), [
        "libtest-staticlib.a",
        "test-staticlib.lib",
    ])

def _staticlib_lib_name_test(name):
    util.helper_target(
        rust_static_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        edition = "2018",
        lib_name = "test-staticlib",
    )

    analysis_test(
        name = name,
        target = name + "_lib",
        impl = _staticlib_lib_name_test_impl,
    )

def _dylib_lib_name_test_impl(env, target):
    _expect_library_name(env, target, ("so", "dylib", "dll"), [
        "libtest-dylib.so",
        "libtest-dylib.dylib",
        "test-dylib.dll",
    ])
    env.expect.that_action(_rustc_action(target)).argv().contains_predicate(
        matching.str_startswith("--codegen=metadata=-"),
    )

def _dylib_lib_name_test(name):
    util.helper_target(
        rust_dylib_library,
        name = name + "_lib",
        srcs = ["dylib.rs"],
        edition = "2021",
        lib_name = "test-dylib",
    )

    analysis_test(
        name = name,
        target = name + "_lib",
        impl = _dylib_lib_name_test_impl,
    )

def _dylib_lib_name_metadata_test_impl(env, target):
    rmeta = target[OutputGroupInfo].build_metadata.to_list()[0]
    env.expect.that_str(rmeta.basename).contains(target.label.name + "-")
    env.expect.that_bool("test-dylib-metadata" in rmeta.basename).equals(False)

def _dylib_lib_name_metadata_test(name):
    util.helper_target(
        rust_dylib_library,
        name = name + "_lib",
        srcs = ["dylib.rs"],
        edition = "2021",
        lib_name = "test-dylib-metadata",
    )

    analysis_test(
        name = name,
        target = name + "_lib",
        impl = _dylib_lib_name_metadata_test_impl,
        config_settings = {
            str(Label("//rust/settings:always_enable_metadata_output_groups")): True,
        },
    )

def lib_name_test_suite(name):
    """Analysis tests for the `lib_name` attribute.

    Args:
        name: the test suite name
    """
    test_suite(
        name = name,
        tests = [
            _cdylib_lib_name_test,
            _dylib_lib_name_metadata_test,
            _dylib_lib_name_test,
            _staticlib_lib_name_test,
        ],
    )
