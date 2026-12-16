"""Analysis tests for getting the link name of a versioned library."""

load("@bazel_skylib//rules:copy_file.bzl", "copy_file")
load("@rules_cc//cc:defs.bzl", "cc_binary", "cc_import")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_shared_library")

LIBNAMES = ["sterling", "cheryl", "lana", "pam", "malory", "cyril"]

def _dylib_flag_matcher(version = ""):
    return matching.is_in(["-ldylib={}{}".format(name, version) for name in LIBNAMES])

def _no_version_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").argv().contains_predicate(
        _dylib_flag_matcher(),
    )

def _prefix_version_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").argv().contains_predicate(
        _dylib_flag_matcher("3.8"),
    )

def _linux_no_version_test(name):
    util.helper_target(
        cc_binary,
        name = "libsterling.so",
        srcs = ["b.c"],
        linkshared = True,
    )
    util.helper_target(
        cc_import,
        name = name + "_import_libsterling.so",
        shared_library = ":libsterling.so",
    )
    util.helper_target(
        rust_shared_library,
        name = name + "_lib",
        srcs = ["a.rs"],
        edition = "2018",
        deps = [":" + name + "_import_libsterling.so"],
        target_compatible_with = ["@platforms//os:linux"],
    )
    analysis_test(
        name = name,
        impl = _no_version_test_impl,
        target = ":" + name + "_lib",
    )

def _linux_suffix_version_test(name):
    util.helper_target(
        cc_binary,
        name = "libcheryl.so.3.8",
        srcs = ["b.c"],
        linkshared = True,
    )
    util.helper_target(
        copy_file,
        name = name + "_copy_unversioned",
        src = ":libcheryl.so.3.8",
        out = "libcheryl.so",
    )
    util.helper_target(
        cc_import,
        name = name + "_import_libcheryl.so.3.8",
        shared_library = ":libcheryl.so.3.8",
    )
    util.helper_target(
        cc_import,
        name = name + "_import_libcheryl.so",
        shared_library = ":libcheryl.so",
    )
    util.helper_target(
        rust_shared_library,
        name = name + "_lib",
        srcs = ["a.rs"],
        edition = "2018",
        deps = [
            ":" + name + "_import_libcheryl.so.3.8",
            ":" + name + "_import_libcheryl.so",
        ],
        target_compatible_with = ["@platforms//os:linux"],
    )
    analysis_test(
        name = name,
        impl = _no_version_test_impl,
        target = ":" + name + "_lib",
    )

def _macos_no_version_test(name):
    util.helper_target(
        cc_binary,
        name = "liblana.dylib",
        srcs = ["b.c"],
        linkshared = True,
    )
    util.helper_target(
        cc_import,
        name = name + "_import_liblana.dylib",
        shared_library = ":liblana.dylib",
    )
    util.helper_target(
        rust_shared_library,
        name = name + "_lib",
        srcs = ["a.rs"],
        edition = "2018",
        deps = [":" + name + "_import_liblana.dylib"],
        target_compatible_with = ["@platforms//os:macos"],
    )
    analysis_test(
        name = name,
        impl = _no_version_test_impl,
        target = ":" + name + "_lib",
    )

def _macos_prefix_version_test(name):
    util.helper_target(
        cc_binary,
        name = "libpam3.8.dylib",
        srcs = ["b.c"],
        linkshared = True,
    )
    util.helper_target(
        cc_import,
        name = name + "_import_libpam3.8.dylib",
        shared_library = ":libpam3.8.dylib",
    )
    util.helper_target(
        rust_shared_library,
        name = name + "_lib",
        srcs = ["a.rs"],
        edition = "2018",
        deps = [":" + name + "_import_libpam3.8.dylib"],
        target_compatible_with = ["@platforms//os:macos"],
    )
    analysis_test(
        name = name,
        impl = _prefix_version_test_impl,
        target = ":" + name + "_lib",
    )

def _windows_no_version_test(name):
    util.helper_target(
        cc_binary,
        name = "malory.dll",
        srcs = ["b.c"],
        linkshared = True,
    )
    util.helper_target(
        native.filegroup,
        name = name + "_malory_interface_lib",
        srcs = [":malory.dll"],
        output_group = "interface_library",
    )
    util.helper_target(
        copy_file,
        name = name + "_copy_malory_interface_lib",
        src = ":" + name + "_malory_interface_lib",
        out = "malory.lib",
    )
    util.helper_target(
        cc_import,
        name = name + "_import_malory.dll",
        interface_library = ":malory.lib",
        shared_library = ":malory.dll",
    )
    util.helper_target(
        rust_shared_library,
        name = name + "_lib",
        srcs = ["a.rs"],
        edition = "2018",
        deps = [":" + name + "_import_malory.dll"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _no_version_test_impl,
        target = ":" + name + "_lib",
    )

def _windows_prefix_version_test(name):
    util.helper_target(
        cc_binary,
        name = "cyril3.8.dll",
        srcs = ["b.c"],
        linkshared = True,
    )
    util.helper_target(
        native.filegroup,
        name = name + "_cyril_interface_lib",
        srcs = [":cyril3.8.dll"],
        output_group = "interface_library",
    )
    util.helper_target(
        copy_file,
        name = name + "_copy_cyril_interface_lib",
        src = ":" + name + "_cyril_interface_lib",
        out = "cyril3.8.lib",
    )
    util.helper_target(
        cc_import,
        name = name + "_import_cyril3.8.dll",
        interface_library = ":cyril3.8.lib",
        shared_library = ":cyril3.8.dll",
    )
    util.helper_target(
        rust_shared_library,
        name = name + "_lib",
        srcs = ["a.rs"],
        edition = "2018",
        deps = [":" + name + "_import_cyril3.8.dll"],
        target_compatible_with = ["@platforms//os:windows"],
    )
    analysis_test(
        name = name,
        impl = _prefix_version_test_impl,
        target = ":" + name + "_lib",
    )

def versioned_libs_analysis_test_suite(name):
    """Analysis tests for getting the link name of a versioned library.

    Args:
        name: the test suite name
    """
    test_suite(
        name = name,
        tests = [
            _linux_no_version_test,
            _linux_suffix_version_test,
            _macos_no_version_test,
            _macos_prefix_version_test,
            _windows_no_version_test,
            _windows_prefix_version_test,
        ],
    )
