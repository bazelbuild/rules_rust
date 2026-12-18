"""Tests for pipelined compilation with `-Zno-codegen`, which only nightly toolchains get."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("//rust:defs.bzl", "rust_binary", "rust_library", "rust_proc_macro")
load(
    "//test/unit:common.bzl",
    "assert_argv_contains",
    "assert_argv_contains_not",
    "assert_argv_contains_prefix_suffix",
    "assert_list_contains_adjacent_elements",
)

_PIPELINED_COMPILATION = str(Label("//rust/settings:pipelined_compilation"))
_NO_CODEGEN = str(Label("//rust/settings:experimental_use_no_codegen_for_pipelining"))
_CHANNEL = str(Label("//rust/toolchain/channel"))

_NO_CODEGEN_NIGHTLY = {
    _PIPELINED_COMPILATION: True,
    _NO_CODEGEN: True,
    _CHANNEL: "nightly",
}

_NO_CODEGEN_STABLE = {
    _PIPELINED_COMPILATION: True,
    _NO_CODEGEN: True,
    _CHANNEL: "stable",
}

_NIGHTLY = {
    _PIPELINED_COMPILATION: True,
    _NO_CODEGEN: False,
    _CHANNEL: "nightly",
}

def _pipelined_actions(env):
    actions = analysistest.target_under_test(env).actions
    full = [a for a in actions if a.mnemonic == "Rustc"]
    meta = [a for a in actions if a.mnemonic == "RustcMetadata"]
    asserts.equals(env, 1, len(full))
    asserts.equals(env, 1, len(meta))
    return full[0], meta[0]

def _no_codegen_nightly_test_impl(ctx):
    env = analysistest.begin(ctx)
    full, meta = _pipelined_actions(env)

    # rustc exits by itself, so nothing asks process_wrapper to kill it.
    assert_argv_contains(env, meta, "-Zno-codegen")
    assert_argv_contains_not(env, meta, "--rustc-quit-on-rmeta")
    assert_argv_contains_not(env, full, "-Zno-codegen")

    # The metadata-only `.rlib` rustc writes is kept away from the real one.
    assert_argv_contains_prefix_suffix(env, meta, "--emit=link=", ".rlib")
    assert_argv_contains(env, meta, "--emit=dep-info,metadata")
    hollow = [f for f in meta.outputs.to_list() if f.extension == "rlib"]
    asserts.equals(env, 1, len(hollow))
    asserts.true(env, "/_hollow/" in hollow[0].path, "expected the metadata-only rlib under _hollow: " + hollow[0].path)
    asserts.equals(env, 1, len([f for f in meta.outputs.to_list() if f.extension == "rmeta"]))
    asserts.equals(env, [], [f for f in full.outputs.to_list() if f in meta.outputs.to_list()])

    # Nothing but the flag differs, as the hash of the crate must not.
    asserts.equals(env, full.env, meta.env)
    return analysistest.end(env)

no_codegen_nightly_test = analysistest.make(_no_codegen_nightly_test_impl, config_settings = _NO_CODEGEN_NIGHTLY)

def _rustc_is_killed_test_impl(ctx):
    env = analysistest.begin(ctx)
    full, meta = _pipelined_actions(env)
    assert_list_contains_adjacent_elements(env, meta.argv, ["--rustc-quit-on-rmeta", "true"])
    for action in [full, meta]:
        assert_argv_contains_not(env, action, "-Zno-codegen")
    asserts.equals(env, [], [f for f in meta.outputs.to_list() if f.extension == "rlib"])
    return analysistest.end(env)

# A stable toolchain rejects the flag, and nightly does not get it unasked.
no_codegen_stable_test = analysistest.make(_rustc_is_killed_test_impl, config_settings = _NO_CODEGEN_STABLE)
nightly_without_no_codegen_test = analysistest.make(_rustc_is_killed_test_impl, config_settings = _NIGHTLY)

def _with_no_codegen_transition_impl(_settings, _attr):
    return _NO_CODEGEN_NIGHTLY

_with_no_codegen_transition = transition(
    implementation = _with_no_codegen_transition_impl,
    inputs = [],
    outputs = _NO_CODEGEN_NIGHTLY.keys(),
)

def _with_no_codegen_impl(ctx):
    return [DefaultInfo(files = depset(transitive = [t[DefaultInfo].files for t in ctx.attr.target]))]

with_no_codegen = rule(
    doc = "Builds `target` with a nightly toolchain, pipelined compilation and `-Zno-codegen`.",
    implementation = _with_no_codegen_impl,
    attrs = {
        "target": attr.label(cfg = _with_no_codegen_transition, mandatory = True),
    },
)

def no_codegen_pipelining_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    rust_proc_macro(
        name = "my_macro",
        edition = "2021",
        srcs = ["my_macro.rs"],
    )

    rust_library(
        name = "first",
        edition = "2021",
        srcs = ["first.rs"],
    )

    rust_library(
        name = "second",
        edition = "2021",
        srcs = ["second.rs"],
        deps = [":first"],
        proc_macro_deps = [":my_macro"],
    )

    rust_binary(
        name = "bin",
        edition = "2021",
        srcs = ["bin.rs"],
        deps = [":second"],
    )

    no_codegen_nightly_test(
        name = "no_codegen_nightly_test",
        target_under_test = ":second",
    )
    no_codegen_stable_test(
        name = "no_codegen_stable_test",
        target_under_test = ":second",
    )
    nightly_without_no_codegen_test(
        name = "nightly_without_no_codegen_test",
        target_under_test = ":second",
    )

    # The analysis tests above do not run rustc. This links `:bin` against libraries
    # which were compiled against the metadata of a `-Zno-codegen` action.
    with_no_codegen(
        name = "bin_no_codegen",
        target = ":bin",
    )
    build_test(
        name = "no_codegen_build_test",
        targets = [":bin_no_codegen"],
    )

    native.test_suite(
        name = name,
        tests = [
            ":no_codegen_nightly_test",
            ":no_codegen_stable_test",
            ":nightly_without_no_codegen_test",
            ":no_codegen_build_test",
        ],
    )
