"""Tests for which Rustc actions take cargo_build_script `data` files as inputs.

The `data` of a build script acts as compile data of the crate the script
belongs to, and is an input of every action which links that crate. An rlib
which only depends on the crate compiles without it.

See https://github.com/bazelbuild/rules_rust/issues/3609 for context."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_library")

def _cbs_data_in_rustc_inputs_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")

    # cargo_build_script `data` flows into BuildInfo.compile_data via
    # script_data. It is an input of the crate the build script belongs to
    # and of the actions which link it, and of no other action.
    action.inputs().contains_predicate(
        matching.file_basename_contains("cbs_data_dep.txt"),
    )

def _cbs_data_not_in_rustc_inputs_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.inputs().not_contains_predicate(
        matching.file_basename_contains("cbs_data_dep.txt"),
    )

def _define_lib_targets(name):
    util.helper_target(
        write_file,
        name = name + "_cbs_data_dep_file",
        out = name + "_cbs_data_dep.txt",
        content = ["data for build script", ""],
        newline = "unix",
    )

    util.helper_target(
        write_file,
        name = name + "_build_rs_src",
        out = name + "_build.rs",
        content = ["fn main() {}", ""],
        newline = "unix",
    )

    util.helper_target(
        cargo_build_script,
        name = name + "_build_script",
        srcs = [name + "_build.rs"],
        data = [name + "_cbs_data_dep.txt"],
        edition = "2021",
    )

    util.helper_target(
        write_file,
        name = name + "_lib_src",
        out = name + "_lib.rs",
        content = ["pub fn hello() {}", ""],
        newline = "unix",
    )

    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = [name + "_lib.rs"],
        crate_name = "lib",
        deps = [name + "_build_script"],
        edition = "2021",
    )

def _define_dependent_lib_targets(name):
    _define_lib_targets(name)

    util.helper_target(
        write_file,
        name = name + "_dependent_lib_src",
        out = name + "_dependent_lib.rs",
        content = ["extern crate lib;", ""],
        newline = "unix",
    )

    util.helper_target(
        rust_library,
        name = name + "_dependent_lib",
        srcs = [name + "_dependent_lib.rs"],
        crate_name = "dependent_lib",
        deps = [name + "_lib"],
        edition = "2021",
    )

def _cbs_data_in_lib_compile_inputs_test(name):
    _define_lib_targets(name)

    analysis_test(
        name = name,
        impl = _cbs_data_in_rustc_inputs_impl,
        target = name + "_lib",
    )

def _cbs_data_not_in_dependent_lib_compile_inputs_test(name):
    _define_dependent_lib_targets(name)

    analysis_test(
        name = name,
        impl = _cbs_data_not_in_rustc_inputs_impl,
        target = name + "_dependent_lib",
    )

def _cbs_data_in_dependent_lib_compile_inputs_legacy_test(name):
    _define_dependent_lib_targets(name)

    # With the incompatible flag flipped off every dependent takes the data.
    analysis_test(
        name = name,
        impl = _cbs_data_in_rustc_inputs_impl,
        target = name + "_dependent_lib",
        config_settings = {
            str(Label("//rust/settings:incompatible_do_not_include_link_inputs_in_rlib_compile_inputs")): False,
        },
    )

def _cbs_data_in_bin_compile_inputs_test(name):
    _define_dependent_lib_targets(name)

    util.helper_target(
        write_file,
        name = name + "_bin_src",
        out = name + "_bin.rs",
        content = ["extern crate dependent_lib;", "fn main() {}", ""],
        newline = "unix",
    )

    util.helper_target(
        rust_binary,
        name = name + "_bin",
        srcs = [name + "_bin.rs"],
        deps = [name + "_dependent_lib"],
        edition = "2021",
    )

    analysis_test(
        name = name,
        impl = _cbs_data_in_rustc_inputs_impl,
        target = name + "_bin",
    )

def transitive_cbs_data_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _cbs_data_in_lib_compile_inputs_test,
            _cbs_data_not_in_dependent_lib_compile_inputs_test,
            _cbs_data_in_dependent_lib_compile_inputs_legacy_test,
            _cbs_data_in_bin_compile_inputs_test,
        ],
    )
