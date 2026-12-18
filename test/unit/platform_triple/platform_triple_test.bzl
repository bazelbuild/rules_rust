"""Tests for the platform triple constructor"""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("//rust/platform:triple.bzl", "triple")
load("//rust/platform:triple_mappings.bzl", "SUPPORTED_PLATFORM_TRIPLES", "system_to_staticlib_ext")

def _construct_platform_triple_test_impl(env):
    imaginary_triple = triple("arch-vendor-system-abi")

    env.expect.that_str(imaginary_triple.arch).equals("arch")
    env.expect.that_str(imaginary_triple.vendor).equals("vendor")
    env.expect.that_str(imaginary_triple.system).equals("system")
    env.expect.that_str(imaginary_triple.abi).equals("abi")
    env.expect.that_str(imaginary_triple.str).equals("arch-vendor-system-abi")

def _construct_platform_triple_test(name):
    unit_test(
        name = name,
        impl = _construct_platform_triple_test_impl,
    )

def _construct_minimal_platform_triple_test_impl(env):
    imaginary_triple = triple("arch-vendor-system")

    env.expect.that_str(imaginary_triple.arch).equals("arch")
    env.expect.that_str(imaginary_triple.vendor).equals("vendor")
    env.expect.that_str(imaginary_triple.system).equals("system")
    env.expect.that_str(imaginary_triple.abi).equals(None)
    env.expect.that_str(imaginary_triple.str).equals("arch-vendor-system")

def _construct_minimal_platform_triple_test(name):
    unit_test(
        name = name,
        impl = _construct_minimal_platform_triple_test_impl,
    )

def _supported_platform_triples_test_impl(env):
    for supported_triple in SUPPORTED_PLATFORM_TRIPLES:
        env.expect.that_str(triple(supported_triple).str).equals(supported_triple)

def _supported_platform_triples_test(name):
    unit_test(
        name = name,
        impl = _supported_platform_triples_test_impl,
    )

def _assert_parts(env, parsed_triple, arch, vendor, system, abi):
    env.expect.where(
        detail = "{} did not parse arch correctly".format(parsed_triple.str),
    ).that_str(parsed_triple.arch).equals(arch)
    env.expect.where(
        detail = "{} did not parse vendor correctly".format(parsed_triple.str),
    ).that_str(parsed_triple.vendor).equals(vendor)
    env.expect.where(
        detail = "{} did not parse system correctly".format(parsed_triple.str),
    ).that_str(parsed_triple.system).equals(system)
    env.expect.where(
        detail = "{} did not parse abi correctly".format(parsed_triple.str),
    ).that_str(parsed_triple.abi).equals(abi)

def _construct_known_triples_test_impl(env):
    _assert_parts(env, triple("aarch64-apple-darwin"), "aarch64", "apple", "macos", None)
    _assert_parts(env, triple("aarch64-apple-ios-macabi"), "aarch64", "apple", "ios", "macabi")
    _assert_parts(env, triple("aarch64-fuchsia"), "aarch64", "unknown", "fuchsia", None)
    _assert_parts(env, triple("aarch64-unknown-linux-musl"), "aarch64", "unknown", "linux", "musl")
    _assert_parts(env, triple("thumbv7em-none-eabi"), "thumbv7em", None, "none", "eabi")
    _assert_parts(env, triple("thumbv7em-none-eabihf"), "thumbv7em", None, "none", "eabihf")
    _assert_parts(env, triple("thumbv8m.main-none-eabi"), "thumbv8m.main", None, "none", "eabi")

    # BPF targets
    _assert_parts(env, triple("bpfeb-unknown-none"), "bpfeb", "unknown", "none", None)
    _assert_parts(env, triple("bpfel-unknown-none"), "bpfel", "unknown", "none", None)

    # Test all WASM32 targets
    _assert_parts(env, triple("wasm32-unknown-unknown"), "wasm32", "unknown", "unknown", None)
    _assert_parts(env, triple("wasm32-unknown-emscripten"), "wasm32", "unknown", "emscripten", None)

    # WASI targets - backward compatibility
    _assert_parts(env, triple("wasm32-wasi"), "wasm32", "wasip1", "wasip1", None)

    # WASI Preview 1
    _assert_parts(env, triple("wasm32-wasip1"), "wasm32", "wasip1", "wasip1", None)
    _assert_parts(env, triple("wasm32-wasip1-threads"), "wasm32", "wasip1", "threads", None)

    # WASI Preview 2
    _assert_parts(env, triple("wasm32-wasip2"), "wasm32", "wasip2", "wasip2", None)

    # WebAssembly MVP target
    _assert_parts(env, triple("wasm32v1-none"), "wasm32", "v1", "none", None)

    # AVR bare-metal target
    _assert_parts(env, triple("avr-none"), "avr", None, "none", None)

    _assert_parts(env, triple("x86_64-fuchsia"), "x86_64", "unknown", "fuchsia", None)
    _assert_parts(env, triple("x86_64-apple-ios-macabi"), "x86_64", "apple", "ios", "macabi")

def _construct_known_triples_test(name):
    unit_test(
        name = name,
        impl = _construct_known_triples_test_impl,
    )

def _wasm_staticlib_ext_test_impl(env):
    for system in ["threads", "unknown", "wasi", "wasip1", "wasip2"]:
        env.expect.where(
            detail = "{} should use a static archive extension".format(system),
        ).that_str(system_to_staticlib_ext(system)).equals(".a")

def _wasm_staticlib_ext_test(name):
    unit_test(
        name = name,
        impl = _wasm_staticlib_ext_test_impl,
    )

def _windows_staticlib_ext_test_impl(env):
    env.expect.that_str(system_to_staticlib_ext("windows", "gnu")).equals(".a")
    env.expect.that_str(system_to_staticlib_ext("windows", "gnullvm")).equals(".a")
    env.expect.that_str(system_to_staticlib_ext("windows", "msvc")).equals(".lib")
    env.expect.that_str(system_to_staticlib_ext("windows")).equals(".lib")

def _windows_staticlib_ext_test(name):
    unit_test(
        name = name,
        impl = _windows_staticlib_ext_test_impl,
    )

def platform_triple_test_suite(name, **kwargs):
    """Define a test suite for testing the `triple` constructor

    Args:
        name (str): The name of the test suite.
        **kwargs (dict): Additional keyword arguments for the test_suite.
    """
    test_suite(
        name = name,
        tests = [
            _construct_platform_triple_test,
            _construct_minimal_platform_triple_test,
            _supported_platform_triples_test,
            _construct_known_triples_test,
            _wasm_staticlib_ext_test,
            _windows_staticlib_ext_test,
        ],
        **kwargs
    )
