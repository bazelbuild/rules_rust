"""Tests for which Rustc actions take cargo_build_script `data` files as inputs.

The `data` of a build script acts as compile data of the crate the script
belongs to, and is an input of every action which links that crate. An rlib
which only depends on the crate compiles without it.

See https://github.com/bazelbuild/rules_rust/issues/3609 for context."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_library")

def _cbs_data_in_rustc_inputs_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    rustc_action = None
    for action in target.actions:
        if action.mnemonic == "Rustc":
            rustc_action = action
            break

    asserts.false(env, rustc_action == None, "Expected a Rustc action")

    # cargo_build_script `data` flows into BuildInfo.compile_data via
    # script_data. It is an input of the crate the build script belongs to
    # and of the actions which link it, and of no other action.
    data_inputs = [i for i in rustc_action.inputs.to_list() if "cbs_data_dep.txt" in i.path]
    asserts.equals(
        env,
        ctx.attr.expect_data,
        len(data_inputs) > 0,
        "Unexpected presence of the CBS data file in the Rustc action inputs",
    )

    return analysistest.end(env)

cbs_data_in_rustc_inputs_test = analysistest.make(
    _cbs_data_in_rustc_inputs_impl,
    attrs = {
        "expect_data": attr.bool(default = True),
    },
)

# With the incompatible flag flipped off every dependent takes the data.
cbs_data_in_rustc_inputs_legacy_test = analysistest.make(
    _cbs_data_in_rustc_inputs_impl,
    attrs = {
        "expect_data": attr.bool(default = True),
    },
    config_settings = {
        str(Label("//rust/settings:incompatible_do_not_include_link_inputs_in_rlib_compile_inputs")): False,
    },
)

def _define_test_targets():
    write_file(
        name = "cbs_data_dep_file",
        out = "cbs_data_dep.txt",
        content = ["data for build script", ""],
        newline = "unix",
    )

    write_file(
        name = "build_rs_src",
        out = "build.rs",
        content = ["fn main() {}", ""],
        newline = "unix",
    )

    cargo_build_script(
        name = "build_script",
        srcs = [":build.rs"],
        data = [":cbs_data_dep.txt"],
        edition = "2021",
    )

    write_file(
        name = "lib_src",
        out = "lib.rs",
        content = ["pub fn hello() {}", ""],
        newline = "unix",
    )

    rust_library(
        name = "lib",
        srcs = [":lib.rs"],
        deps = [":build_script"],
        edition = "2021",
    )

    write_file(
        name = "dependent_lib_src",
        out = "dependent_lib.rs",
        content = ["extern crate lib;", ""],
        newline = "unix",
    )

    rust_library(
        name = "dependent_lib",
        srcs = [":dependent_lib.rs"],
        deps = [":lib"],
        edition = "2021",
    )

    write_file(
        name = "bin_src",
        out = "bin.rs",
        content = ["extern crate dependent_lib;", "fn main() {}", ""],
        newline = "unix",
    )

    rust_binary(
        name = "bin",
        srcs = [":bin.rs"],
        deps = [":dependent_lib"],
        edition = "2021",
    )

def transitive_cbs_data_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    _define_test_targets()

    cbs_data_in_rustc_inputs_test(
        name = "cbs_data_in_lib_compile_inputs_test",
        target_under_test = ":lib",
    )

    cbs_data_in_rustc_inputs_test(
        name = "cbs_data_not_in_dependent_lib_compile_inputs_test",
        target_under_test = ":dependent_lib",
        expect_data = False,
    )

    cbs_data_in_rustc_inputs_legacy_test(
        name = "cbs_data_in_dependent_lib_compile_inputs_legacy_test",
        target_under_test = ":dependent_lib",
    )

    cbs_data_in_rustc_inputs_test(
        name = "cbs_data_in_bin_compile_inputs_test",
        target_under_test = ":bin",
    )

    native.test_suite(
        name = name,
        tests = [
            ":cbs_data_in_lib_compile_inputs_test",
            ":cbs_data_not_in_dependent_lib_compile_inputs_test",
            ":cbs_data_in_dependent_lib_compile_inputs_legacy_test",
            ":cbs_data_in_bin_compile_inputs_test",
        ],
    )
