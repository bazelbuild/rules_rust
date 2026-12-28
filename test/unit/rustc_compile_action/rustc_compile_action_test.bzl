"""Unittests for calling `rustc_compile_action` directly."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_library")
load(":rustc_compile_action_library.bzl", "rustc_compile_action_library")

def _struct_keyed_aliases_test_impl(env, target):
    rustc_action = [action for action in target.actions if action.mnemonic == "Rustc"][0]

    # A `struct(label = ...)` key renames the dependency like a `Target` does.
    env.expect.that_action(rustc_action).argv().contains_predicate(
        matching.str_startswith("--extern=renamed_dep="),
    )

def _struct_keyed_aliases_test(name):
    util.helper_target(
        rust_library,
        name = name + "_dep",
        srcs = ["dep.rs"],
        edition = "2021",
    )

    util.helper_target(
        rustc_compile_action_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        alias_key_kind = "struct",
        aliases = {
            ":" + name + "_dep": "renamed_dep",
        },
        deps = [":" + name + "_dep"],
    )

    analysis_test(
        name = name,
        target = ":" + name + "_lib",
        impl = _struct_keyed_aliases_test_impl,
    )

def rustc_compile_action_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _struct_keyed_aliases_test,
        ],
    )
