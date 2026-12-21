"""Analysis tests for the `RustAnalyzerInfo` a crate provides in each configuration.

The crate id carries the target the crate is compiled for, so the entries of
one crate built for two targets stay two rust-analyzer crates when
`gen_rust_project` consolidates them, each with the `cfg`s of its own build.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

# buildifier: disable=bzl-visibility
load("@rules_rust//rust/private:providers.bzl", "RustAnalyzerInfo")

_WASM_TARGET = "wasm32-unknown-unknown"

def _assert_spec_for_target(env, spec, target, feature):
    root = spec["root_module"].removeprefix("__WORKSPACE__/")
    asserts.equals(env, target, spec["target"])
    asserts.equals(env, "ID-{}-{}".format(target, root), spec["crate_id"])
    asserts.true(env, 'feature="{}"'.format(feature) in spec["cfg"], "cfg of the {} crate: {}".format(target, spec["cfg"]))
    for dep in spec["deps"]:
        asserts.true(env, dep.startswith("ID-{}-".format(target)), "dependency {} of the {} crate is compiled for another target".format(dep, target))

def _host_crate_spec_test_impl(ctx):
    env = analysistest.begin(ctx)
    spec = analysistest.target_under_test(env)[RustAnalyzerInfo].spec
    asserts.true(env, spec["target"] != _WASM_TARGET, "the host build should not target {}".format(_WASM_TARGET))
    _assert_spec_for_target(env, spec, spec["target"], "native")
    return analysistest.end(env)

def _wasm_crate_spec_test_impl(ctx):
    env = analysistest.begin(ctx)
    spec = analysistest.target_under_test(env)[RustAnalyzerInfo].spec
    _assert_spec_for_target(env, spec, _WASM_TARGET, "wasm")
    return analysistest.end(env)

host_crate_spec_test = analysistest.make(_host_crate_spec_test_impl)

wasm_crate_spec_test = analysistest.make(
    _wasm_crate_spec_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("@rules_rust//rust/platform:wasm32")),
    },
)

def multi_config_analysis_test_suite(name):
    """Test suite for the descriptions of one crate in two configurations.

    Args:
        name: Name of the test suite.
    """
    host_crate_spec_test(
        name = "host_crate_spec_test",
        target_under_test = ":mylib",
    )

    wasm_crate_spec_test(
        name = "wasm_crate_spec_test",
        target_under_test = ":mylib",
    )

    native.test_suite(
        name = name,
        tests = [
            ":host_crate_spec_test",
            ":wasm_crate_spec_test",
        ],
    )
