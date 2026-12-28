"""Unittests for mapped paths in the `RustWasmBindgen` action."""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//:defs.bzl", "RustWasmBindgenInfo", "rust_wasm_bindgen")

# Only some versions of Bazel let an analysis test set the flag.
_FORCE_STRIP = bazel_features.rules.analysis_tests_can_transition_on_experimental_incompatible_flags

def _path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[RustWasmBindgenInfo]
    argv = [action.argv for action in analysistest.target_actions(env) if action.mnemonic == "RustWasmBindgen"][0]

    bin_dir = "bazel-out/cfg/bin" if _FORCE_STRIP else info.wasm.root.path
    directory = "{}/{}".format(bin_dir, info.wasm.short_path.rpartition("/")[0])

    if _FORCE_STRIP:
        asserts.true(env, argv[1].startswith("bazel-out/cfg/bin/"), argv[1])
    asserts.equals(env, directory + "/snippets", argv[2])
    asserts.equals(env, directory, argv[argv.index("--out-dir") + 1])

    return analysistest.end(env)

_path_mapping_test = analysistest.make(
    _path_mapping_test_impl,
    config_settings = {
        "//command_line_option:experimental_output_paths": "strip",
    } if _FORCE_STRIP else {},
)

def path_mapping_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    rust_wasm_bindgen(
        name = "bindings",
        out_name = "custom",
        tags = ["manual"],
        wasm_file = "//test:hello_world_bin_wasm",
    )

    _path_mapping_test(
        name = "path_mapping_test",
        target_under_test = ":bindings",
    )

    native.test_suite(
        name = name,
        tests = [":path_mapping_test"],
    )
