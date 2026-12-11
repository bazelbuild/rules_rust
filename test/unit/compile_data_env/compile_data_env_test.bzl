"""Test that location expansion in `rustc_env` resolves `compile_data` targets in `rust_test`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_library", "rust_test")
load("//test/unit:common.bzl", "assert_env_value")

def _find_action(tut, mnemonic):
    for action in tut.actions:
        if action.mnemonic == mnemonic:
            return action
    return None

# ---------------------------------------------------------------------------
# Test: standalone rust_test with generated compile_data in rustc_env
# ---------------------------------------------------------------------------

def _standalone_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")
    if not action:
        fail("No Rustc action found")
    expected = "${pwd}/" + ctx.bin_dir.path + "/test/unit/compile_data_env/generated.txt"
    assert_env_value(env, action, "GENERATED_PATH", expected)
    return analysistest.end(env)

standalone_compile_data_env_test = analysistest.make(_standalone_test_impl)

# ---------------------------------------------------------------------------
# Test: rust_test wrapping a crate with source compile_data in rustc_env
# ---------------------------------------------------------------------------

def _crate_wrap_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")
    if not action:
        fail("No Rustc action found")
    assert_env_value(env, action, "DATA_PATH", "test/unit/compile_data_env/data.txt")
    return analysistest.end(env)

crate_wrap_compile_data_env_test = analysistest.make(_crate_wrap_test_impl)

# ---------------------------------------------------------------------------
# Subjects and test suite
# ---------------------------------------------------------------------------

def _test_subjects():
    write_file(
        name = "gen_file",
        out = "generated.txt",
        content = ["hello"],
        newline = "unix",
    )

    # Standalone test: compile_data with a generated file
    rust_test(
        name = "standalone_test",
        srcs = ["test.rs"],
        compile_data = [":gen_file"],
        edition = "2021",
        rustc_env = {
            "GENERATED_PATH": "$(execpath :gen_file)",
        },
    )

    # Crate-wrap test: compile_data with a source file (not generated,
    # to avoid triggering transform_sources which has a separate bug
    # with crate= + generated compile_data)
    rust_library(
        name = "mylib",
        srcs = ["lib.rs"],
        edition = "2021",
    )

    rust_test(
        name = "crate_wrap_test",
        crate = ":mylib",
        compile_data = ["data.txt"],
        edition = "2021",
        rustc_env = {
            "DATA_PATH": "$(rootpath data.txt)",
        },
    )

def compile_data_env_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    _test_subjects()

    standalone_compile_data_env_test(
        name = "standalone_compile_data_env_test",
        target_under_test = ":standalone_test",
    )

    crate_wrap_compile_data_env_test(
        name = "crate_wrap_compile_data_env_test",
        target_under_test = ":crate_wrap_test",
    )

    native.test_suite(
        name = name,
        tests = [
            ":standalone_compile_data_env_test",
            ":crate_wrap_compile_data_env_test",
        ],
    )
