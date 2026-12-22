"""Starlark tests for `//rust/settings:codegen_units`"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_library")

_EXPECTED_VALUE = 11

def _codegen_units_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").contains_at_least_args([
        "-Ccodegen-units={}".format(_EXPECTED_VALUE),
    ])

def _codegen_units_negative_value_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").argv().not_contains_predicate(
        matching.str_startswith("-Ccodegen-units"),
    )

def _define_lib(name):
    util.helper_target(
        write_file,
        name = name + "_src",
        out = name + "_lib.rs",
        content = [
            "#[allow(dead_code)]",
            "fn add() {}",
            "",
        ],
    )
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = [":" + name + "_lib.rs"],
        edition = "2021",
    )

def _define_bin(name):
    util.helper_target(
        write_file,
        name = name + "_src",
        out = name + "_bin.rs",
        content = [
            "fn main() {}",
            "",
        ],
    )
    util.helper_target(
        rust_binary,
        name = name + "_bin",
        srcs = [":" + name + "_bin.rs"],
        edition = "2021",
    )

def _codegen_units_lib_test(name):
    _define_lib(name)
    analysis_test(
        name = name,
        impl = _codegen_units_test_impl,
        target = ":" + name + "_lib",
        config_settings = {str(Label("//rust/settings:codegen_units")): _EXPECTED_VALUE},
    )

def _codegen_units_bin_test(name):
    _define_bin(name)
    analysis_test(
        name = name,
        impl = _codegen_units_test_impl,
        target = ":" + name + "_bin",
        config_settings = {str(Label("//rust/settings:codegen_units")): _EXPECTED_VALUE},
    )

def _codegen_units_negative_value_lib_test(name):
    _define_lib(name)
    analysis_test(
        name = name,
        impl = _codegen_units_negative_value_test_impl,
        target = ":" + name + "_lib",
        config_settings = {str(Label("//rust/settings:codegen_units")): -1},
    )

def _codegen_units_negative_value_bin_test(name):
    _define_bin(name)
    analysis_test(
        name = name,
        impl = _codegen_units_negative_value_test_impl,
        target = ":" + name + "_bin",
        config_settings = {str(Label("//rust/settings:codegen_units")): -1},
    )

def codegen_units_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _codegen_units_lib_test,
            _codegen_units_bin_test,
            _codegen_units_negative_value_lib_test,
            _codegen_units_negative_value_bin_test,
        ],
    )
