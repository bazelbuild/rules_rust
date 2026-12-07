"""Unittests for the transitive sources passed to rustc actions."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//rust:defs.bzl", "rust_library")

_ENABLE_PIPELINING = {
    str(Label("//rust/settings:pipelined_compilation")): True,
}

_EXPECTED = ["dep_srcs/inner.rs", "dep_srcs/outer.rs"]

def _transitive_srcs_are_inputs_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = [a for a in tut.actions if a.mnemonic in ("Rustc", "RustcMetadata")]
    asserts.equals(env, ["Rustc", "RustcMetadata"], sorted([a.mnemonic for a in actions]))
    for action in actions:
        inputs = [f.short_path for f in action.inputs.to_list()]
        for expected in _EXPECTED:
            asserts.true(
                env,
                any([p.endswith(expected) for p in inputs]),
                "{} does not read {}".format(action.mnemonic, expected),
            )
    return analysistest.end(env)

transitive_srcs_are_inputs_test = analysistest.make(
    _transitive_srcs_are_inputs_impl,
    config_settings = _ENABLE_PIPELINING,
)

def dep_srcs_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    rust_library(
        name = "inner",
        srcs = ["inner.rs"],
        crate_name = "dep_srcs_inner",
        edition = "2021",
    )

    rust_library(
        name = "outer",
        srcs = ["outer.rs"],
        crate_name = "dep_srcs_outer",
        edition = "2021",
        deps = [":inner"],
    )

    rust_library(
        name = "user",
        srcs = ["user.rs"],
        crate_name = "dep_srcs_user",
        edition = "2021",
        deps = [":outer"],
    )

    transitive_srcs_are_inputs_test(
        name = "transitive_srcs_are_inputs_test",
        target_under_test = ":user",
    )

    native.test_suite(
        name = name,
        tests = [":transitive_srcs_are_inputs_test"],
    )
