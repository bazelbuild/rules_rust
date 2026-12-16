"""Tests for WASI platform constraint mappings"""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("//rust/platform:triple_mappings.bzl", "triple_to_constraint_set")

def _wasi_platform_constraints_test_impl(env):
    # Test WASI Preview 1 targets
    wasm32_wasip1_constraints = triple_to_constraint_set("wasm32-wasip1")
    env.expect.where(
        detail = "wasm32-wasip1 should map to WASI preview 1 constraints",
    ).that_collection(wasm32_wasip1_constraints).contains_exactly([
        "@platforms//cpu:wasm32",
        "@platforms//os:wasi",
        "@rules_rust//rust/platform:wasi_preview_1",
    ]).in_order()

    # Test backward compatibility
    wasm32_wasi_constraints = triple_to_constraint_set("wasm32-wasi")
    env.expect.where(
        detail = "wasm32-wasi should map to WASI preview 1 for backward compatibility",
    ).that_collection(wasm32_wasi_constraints).contains_exactly([
        "@platforms//cpu:wasm32",
        "@platforms//os:wasi",
        "@rules_rust//rust/platform:wasi_preview_1",
    ]).in_order()

    # Test WASI Preview 1 with threads
    wasm32_wasip1_threads_constraints = triple_to_constraint_set("wasm32-wasip1-threads")
    env.expect.where(
        detail = "wasm32-wasip1-threads should map to WASI preview 1 constraints",
    ).that_collection(wasm32_wasip1_threads_constraints).contains_exactly([
        "@platforms//cpu:wasm32",
        "@platforms//os:wasi",
        "@rules_rust//rust/platform:wasi_preview_1",
    ]).in_order()

    # Test WASI Preview 2
    wasm32_wasip2_constraints = triple_to_constraint_set("wasm32-wasip2")
    env.expect.where(
        detail = "wasm32-wasip2 should map to WASI preview 2 constraints",
    ).that_collection(wasm32_wasip2_constraints).contains_exactly([
        "@platforms//cpu:wasm32",
        "@platforms//os:wasi",
        "@rules_rust//rust/platform:wasi_preview_2",
    ]).in_order()

    # Test non-WASI wasm targets
    wasm32_unknown_constraints = triple_to_constraint_set("wasm32-unknown-unknown")
    env.expect.where(
        detail = "wasm32-unknown-unknown should not have WASI constraints",
    ).that_collection(wasm32_unknown_constraints).contains_exactly([
        "@platforms//cpu:wasm32",
        "@platforms//os:none",
    ]).in_order()

    wasm32_emscripten_constraints = triple_to_constraint_set("wasm32-unknown-emscripten")
    env.expect.where(
        detail = "wasm32-unknown-emscripten should map to emscripten OS",
    ).that_collection(wasm32_emscripten_constraints).contains_exactly([
        "@platforms//cpu:wasm32",
        "@platforms//os:emscripten",
    ]).in_order()

    # Test wasm64
    wasm64_unknown_constraints = triple_to_constraint_set("wasm64-unknown-unknown")
    env.expect.where(
        detail = "wasm64-unknown-unknown should map to wasm64 CPU",
    ).that_collection(wasm64_unknown_constraints).contains_exactly([
        "@platforms//cpu:wasm64",
        "@platforms//os:none",
    ]).in_order()

def _wasi_platform_constraints_test(name):
    unit_test(
        name = name,
        impl = _wasi_platform_constraints_test_impl,
    )

def wasi_platform_test_suite(name, **kwargs):
    """Define a test suite for WASI platform constraint mappings

    Args:
        name (str): The name of the test suite.
        **kwargs (dict): Additional keyword arguments for the test_suite.
    """
    test_suite(
        name = name,
        tests = [
            _wasi_platform_constraints_test,
        ],
        **kwargs
    )
