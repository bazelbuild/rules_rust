"""Unittest to verify that we can treat all dependencies as direct dependencies"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//test/unit/consistent_crate_name:with_modified_crate_name.bzl", "with_modified_crate_name")

def _consistent_crate_name_env_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.env().contains_at_least({
        "CARGO_CRATE_NAME": target.label.name + "_my_custom_crate_suffix",
    })

def _consistent_crate_name_env_test(name):
    util.helper_target(
        with_modified_crate_name,
        name = name + "_lib",
        src = "lib.rs",
    )

    analysis_test(
        name = name,
        impl = _consistent_crate_name_env_test_impl,
        target = name + "_lib",
    )

def consistent_crate_name_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _consistent_crate_name_env_test,
        ],
    )
