"""Unittests for the `lint_config` of `rust_wasm_bindgen_test`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_rust//rust:defs.bzl", "rust_common", "rust_lint_config")
load("//:defs.bzl", "rust_wasm_bindgen_test")

def _lint_config_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    asserts.true(env, rust_common.crate_info in target, "Expected `CrateInfo` in the providers of `{}`".format(target.label))

    argv = [action.argv for action in analysistest.target_actions(env) if action.mnemonic == "Rustc"][0]
    for flag in ["--allow=unknown_lints", "--check-cfg=cfg(bazel)"]:
        asserts.true(env, flag in argv, "Expected `{}` in {}".format(flag, argv))

    return analysistest.end(env)

_lint_config_test = analysistest.make(
    _lint_config_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("@rules_rust//rust/platform:wasm32")),
    },
)

def lint_config_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    rust_lint_config(
        name = "lints",
        rustc = {"unknown_lints": "allow"},
        rustc_check_cfg = {"bazel": []},
    )

    rust_wasm_bindgen_test(
        name = "wasm_test",
        lint_config = ":lints",
        tags = ["manual"],
        wasm = "//test:hello_world_bundler_wasm_bindgen",
    )

    _lint_config_test(
        name = "lint_config_test",
        target_under_test = ":wasm_test.bin",
    )

    native.test_suite(
        name = name,
        tests = [":lint_config_test"],
    )
