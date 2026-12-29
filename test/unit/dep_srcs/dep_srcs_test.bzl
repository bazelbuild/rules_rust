"""Unittests for the transitive sources passed to rustc actions."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

# buildifier: disable=bzl-visibility
load("//cargo/private:cargo_dep_env.bzl", "cargo_dep_env")
load("//rust:defs.bzl", "rust_clippy_aspect", "rust_common", "rust_library", "rust_proc_macro")

_ENABLE_PIPELINING = {
    str(Label("//rust/settings:pipelined_compilation")): True,
}

_ENABLE_TRANSITIVE_SRCS = _ENABLE_PIPELINING | {
    str(Label("//rust/settings:transitive_srcs_in_inputs")): True,
}

_EXPECTED = ["dep_srcs/inner.rs", "dep_srcs/generated.rs"]

_NOT_EXPORTING = ["dep_srcs/outer.rs"]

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
        for unexpected in _NOT_EXPORTING:
            asserts.false(
                env,
                any([p.endswith(unexpected) for p in inputs]),
                "{} reads {}".format(action.mnemonic, unexpected),
            )
    return analysistest.end(env)

def _transitive_srcs_are_not_inputs_by_default_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = [a for a in tut.actions if a.mnemonic in ("Rustc", "RustcMetadata")]
    asserts.equals(env, ["Rustc", "RustcMetadata"], sorted([a.mnemonic for a in actions]))
    for action in actions:
        inputs = [f.short_path for f in action.inputs.to_list()]
        for unexpected in _EXPECTED + _NOT_EXPORTING:
            asserts.false(
                env,
                any([p.endswith(unexpected) for p in inputs]),
                "{} reads {}".format(action.mnemonic, unexpected),
            )
    return analysistest.end(env)

def _clippy_omits_transitive_srcs_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = [a for a in tut.actions if a.mnemonic == "Clippy"]
    asserts.equals(env, 1, len(actions))
    for action in actions:
        inputs = [f.short_path for f in action.inputs.to_list()]
        for unexpected in _EXPECTED:
            asserts.false(
                env,
                any([p.endswith(unexpected) for p in inputs]),
                "Clippy reads {}".format(unexpected),
            )
    return analysistest.end(env)

def _dep_env_has_transitive_srcs_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    asserts.equals(env, [], tut[rust_common.dep_info].transitive_srcs.to_list())
    return analysistest.end(env)

dep_env_has_transitive_srcs_test = analysistest.make(_dep_env_has_transitive_srcs_impl)

clippy_omits_transitive_srcs_test = analysistest.make(
    _clippy_omits_transitive_srcs_impl,
    config_settings = _ENABLE_TRANSITIVE_SRCS,
    extra_target_under_test_aspects = [rust_clippy_aspect],
)

transitive_srcs_are_inputs_test = analysistest.make(
    _transitive_srcs_are_inputs_impl,
    config_settings = _ENABLE_TRANSITIVE_SRCS,
)

transitive_srcs_are_not_inputs_by_default_test = analysistest.make(
    _transitive_srcs_are_not_inputs_by_default_impl,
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
        exports_macros = False,
        deps = [":inner"],
    )

    rust_proc_macro(
        name = "derive",
        srcs = ["derive.rs"],
        crate_name = "dep_srcs_derive",
        edition = "2021",
    )

    rust_library(
        name = "generated",
        srcs = ["generated.rs"],
        crate_name = "dep_srcs_generated",
        edition = "2021",
        exports_macros = False,
        proc_macro_deps = [":derive"],
    )

    rust_library(
        name = "user",
        srcs = ["user.rs"],
        crate_name = "dep_srcs_user",
        edition = "2021",
        deps = [":generated", ":outer"],
    )

    transitive_srcs_are_inputs_test(
        name = "transitive_srcs_are_inputs_test",
        target_under_test = ":user",
    )

    transitive_srcs_are_not_inputs_by_default_test(
        name = "transitive_srcs_are_not_inputs_by_default_test",
        target_under_test = ":user",
    )

    clippy_omits_transitive_srcs_test(
        name = "clippy_omits_transitive_srcs_test",
        target_under_test = ":user",
    )

    cargo_dep_env(
        name = "dep_env",
        src = "dep_env.txt",
    )

    dep_env_has_transitive_srcs_test(
        name = "dep_env_has_transitive_srcs_test",
        target_under_test = ":dep_env",
    )

    native.test_suite(
        name = name,
        tests = [
            ":clippy_omits_transitive_srcs_test",
            ":dep_env_has_transitive_srcs_test",
            ":transitive_srcs_are_inputs_test",
            ":transitive_srcs_are_not_inputs_by_default_test",
        ],
    )
