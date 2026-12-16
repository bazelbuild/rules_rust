"""Tests for Apple platform constraint mappings."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("//rust/platform:triple_mappings.bzl", "triple_to_constraint_set")

def _apple_platform_constraints_test_impl(env):
    aarch64_macabi_constraints = triple_to_constraint_set("aarch64-apple-ios-macabi")
    env.expect.where(
        detail = "aarch64-apple-ios-macabi should map to Mac Catalyst constraints",
    ).that_collection(aarch64_macabi_constraints).contains_exactly([
        "@platforms//cpu:aarch64",
        "@platforms//os:osx",
        "@apple_support//constraints:catalyst",
    ]).in_order()

    x86_64_macabi_constraints = triple_to_constraint_set("x86_64-apple-ios-macabi")
    env.expect.where(
        detail = "x86_64-apple-ios-macabi should map to Mac Catalyst constraints",
    ).that_collection(x86_64_macabi_constraints).contains_exactly([
        "@platforms//cpu:x86_64",
        "@platforms//os:osx",
        "@apple_support//constraints:catalyst",
    ]).in_order()

    x86_64_ios_constraints = triple_to_constraint_set("x86_64-apple-ios")
    env.expect.where(
        detail = "x86_64-apple-ios should remain mapped to iOS simulator constraints",
    ).that_collection(x86_64_ios_constraints).contains_exactly([
        "@platforms//cpu:x86_64",
        "@platforms//os:ios",
        "@apple_support//constraints:simulator",
    ]).in_order()

def _apple_platform_constraints_test(name):
    unit_test(
        name = name,
        impl = _apple_platform_constraints_test_impl,
    )

def apple_platform_test_suite(name, **kwargs):
    """Define a test suite for Apple platform constraint mappings.

    Args:
        name (str): The name of the test suite.
        **kwargs (dict): Additional keyword arguments for the test_suite.
    """
    test_suite(
        name = name,
        tests = [
            _apple_platform_constraints_test,
        ],
        **kwargs
    )
