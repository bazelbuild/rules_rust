"""Tests that a crate has the same output hash in every configuration."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_common", "rust_library")

def _two_configurations_impl(_settings, _attr):
    return {
        mode: {"//command_line_option:compilation_mode": mode}
        for mode in ["fastbuild", "opt"]
    }

_two_configurations = transition(
    implementation = _two_configurations_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

def _output_hash_test_impl(ctx):
    env = unittest.begin(ctx)

    crates = [
        target[rust_common.crate_info]
        for target in ctx.split_attr.crate.values()
    ]
    roots = {crate.root.path: None for crate in crates}
    asserts.equals(env, 2, len(roots), "expected a crate root in each configuration: {}".format(roots.keys()))

    names = {crate.output.basename: None for crate in crates}
    asserts.equals(env, 1, len(names), "expected one file name in all configurations: {}".format(names.keys()))

    return unittest.end(env)

output_hash_test = unittest.make(
    _output_hash_test_impl,
    attrs = {
        "crate": attr.label(
            cfg = _two_configurations,
            providers = [rust_common.crate_info],
        ),
        "_allowlist_function_transition": attr.label(
            default = Label("@bazel_tools//tools/allowlists/function_transition_allowlist"),
        ),
    },
)

def output_hash_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    write_file(
        name = "generated_lib_rs",
        out = "generated_lib.rs",
        content = ["pub fn answer() -> i32 {", "    42", "}", ""],
    )

    rust_library(
        name = "generated_root",
        srcs = ["generated_lib.rs"],
        edition = "2021",
    )

    output_hash_test(
        name = "generated_root_output_hash_test",
        crate = ":generated_root",
    )

    native.test_suite(
        name = name,
        tests = [
            ":generated_root_output_hash_test",
        ],
    )
