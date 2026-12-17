"""Analysis tests for the crate specs `rust_analyzer_aspect` writes in each configuration.

The crate id of a spec carries the target the crate is compiled for, so the
specs of one crate built for two targets stay two rust-analyzer crates when
`gen_rust_project` consolidates them, each with the `cfg`s of its own build.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_rust//rust:defs.bzl", "rust_analyzer_aspect")

_WASM_TARGET = "wasm32-unknown-unknown"

def _crate_spec(env):
    """The decoded crate spec `rust_analyzer_aspect` wrote for the target under test."""
    target = analysistest.target_under_test(env)
    for action in target.actions:
        for output in action.outputs.to_list():
            if output.basename.endswith(".rust_analyzer_crate_spec.json"):
                return json.decode(action.content)
    fail("{} has no rust-analyzer crate spec action".format(target.label))

def _assert_spec_for_target(env, spec, target, feature):
    root = spec["root_module"].removeprefix("__WORKSPACE__/")
    asserts.equals(env, target, spec["target"])
    asserts.equals(env, "ID-{}-{}".format(target, root), spec["crate_id"])
    asserts.true(env, 'feature="{}"'.format(feature) in spec["cfg"], "cfg of the {} crate: {}".format(target, spec["cfg"]))
    for dep in spec["deps"]:
        asserts.true(env, dep.startswith("ID-{}-".format(target)), "dependency {} of the {} crate is compiled for another target".format(dep, target))

def _host_crate_spec_test_impl(ctx):
    env = analysistest.begin(ctx)
    spec = _crate_spec(env)
    asserts.true(env, spec["target"] != _WASM_TARGET, "the host build should not target {}".format(_WASM_TARGET))
    _assert_spec_for_target(env, spec, spec["target"], "native")
    return analysistest.end(env)

def _wasm_crate_spec_test_impl(ctx):
    env = analysistest.begin(ctx)
    _assert_spec_for_target(env, _crate_spec(env), _WASM_TARGET, "wasm")
    return analysistest.end(env)

host_crate_spec_test = analysistest.make(
    _host_crate_spec_test_impl,
    extra_target_under_test_aspects = [rust_analyzer_aspect],
)

wasm_crate_spec_test = analysistest.make(
    _wasm_crate_spec_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("@rules_rust//rust/platform:wasm32")),
    },
    extra_target_under_test_aspects = [rust_analyzer_aspect],
)

def multi_config_analysis_test_suite(name):
    """Test suite for the crate specs of one crate in two configurations.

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
