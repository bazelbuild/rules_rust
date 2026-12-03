"""Tests documenting that cargo_build_script `data` files currently act as both
compile_data and runtime data -- they appear in Rustc compile action inputs for
both the direct library and transitive dependents.

See https://github.com/bazelbuild/rules_rust/issues/3609 for context."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_library")

def _cbs_data_in_rustc_inputs_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")

    # cargo_build_script `data` currently flows into BuildInfo.compile_data
    # via script_data, so it appears in Rustc action inputs for both the
    # direct dependent and transitive dependents. This documents that
    # CBS `data` effectively acts as both compile_data and data today.
    action.inputs().contains_predicate(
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

def _cbs_data_in_lib_compile_inputs_test(name):
    _define_lib_targets(name)

    analysis_test(
        name = name,
        impl = _cbs_data_in_rustc_inputs_impl,
        target = name + "_lib",
    )

def _cbs_data_in_bin_compile_inputs_test(name):
    _define_lib_targets(name)

    util.helper_target(
        write_file,
        name = name + "_bin_src",
        out = name + "_bin.rs",
        content = ["extern crate lib;", ""],
        newline = "unix",
    )

    util.helper_target(
        rust_library,
        name = name + "_bin",
        srcs = [name + "_bin.rs"],
        deps = [name + "_lib"],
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
            _cbs_data_in_bin_compile_inputs_test,
        ],
    )
