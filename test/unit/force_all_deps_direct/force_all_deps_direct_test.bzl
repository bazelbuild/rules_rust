"""Unittest to verify that we can treat all dependencies as direct dependencies"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_library")
load("//test/unit/force_all_deps_direct:generator.bzl", "generator")

def _force_all_deps_direct_rustc_flags_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.argv().contains_predicate(matching.str_startswith("--extern=transitive"))

def _force_all_deps_direct_rustc_flags_test(name):
    util.helper_target(
        rust_library,
        name = name + "_direct",
        srcs = ["direct.rs"],
        crate_name = "direct",
        edition = "2018",
        deps = [name + "_transitive"],
    )

    util.helper_target(
        rust_library,
        name = name + "_transitive",
        srcs = ["transitive.rs"],
        crate_name = "transitive",
        edition = "2018",
    )

    util.helper_target(
        generator,
        name = name + "_generate",
        deps = [name + "_direct"],
        tags = [
            "no-clippy",
            "no-unpretty",
        ],
    )

    analysis_test(
        name = name,
        impl = _force_all_deps_direct_rustc_flags_test_impl,
        target = name + "_generate",
    )

def force_all_deps_direct_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _force_all_deps_direct_rustc_flags_test,
        ],
    )
