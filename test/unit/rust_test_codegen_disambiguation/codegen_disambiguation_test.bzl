"""Tests that rust_test targets receive codegen disambiguation flags.

rust_test targets pass --codegen=metadata and --codegen=extra-filename to rustc
so that intermediate compilation artifacts (.o, .d files) get unique names. This
prevents collisions with rust_binary or rust_library targets that share the same
crate name, which would otherwise cause link failures on non-sandboxed builds
(e.g. Windows or --spawn_strategy=standalone). See
https://github.com/bazelbuild/rules_rust/pull/1434 for the original issue.

rustc flag documentation:
  https://doc.rust-lang.org/rustc/codegen-options/index.html#metadata
  https://doc.rust-lang.org/rustc/codegen-options/index.html#extra-filename
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_library", "rust_test")

def _codegen_disambiguation_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.argv().contains_predicate(matching.str_startswith("--codegen=metadata=-"))
    action.argv().contains_predicate(matching.str_startswith("--codegen=extra-filename=-"))

def _rust_test_srcs_codegen_disambiguation_test(name):
    util.helper_target(
        rust_test,
        name = name + "_target",
        srcs = ["foo.rs"],
        edition = "2018",
    )

    analysis_test(
        name = name,
        impl = _codegen_disambiguation_test_impl,
        target = name + "_target",
    )

def _rust_test_crate_from_bin_codegen_disambiguation_test(name):
    util.helper_target(
        rust_binary,
        name = name + "_binary",
        srcs = ["foo.rs"],
        edition = "2018",
    )

    util.helper_target(
        rust_test,
        name = name + "_target",
        crate = name + "_binary",
        edition = "2018",
    )

    analysis_test(
        name = name,
        impl = _codegen_disambiguation_test_impl,
        target = name + "_target",
    )

def _rust_test_crate_from_lib_codegen_disambiguation_test(name):
    util.helper_target(
        rust_library,
        name = name + "_library",
        srcs = ["foo.rs"],
        edition = "2018",
    )

    util.helper_target(
        rust_test,
        name = name + "_target",
        crate = name + "_library",
        edition = "2018",
    )

    analysis_test(
        name = name,
        impl = _codegen_disambiguation_test_impl,
        target = name + "_target",
    )

def codegen_disambiguation_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _rust_test_srcs_codegen_disambiguation_test,
            _rust_test_crate_from_bin_codegen_disambiguation_test,
            _rust_test_crate_from_lib_codegen_disambiguation_test,
        ],
    )
