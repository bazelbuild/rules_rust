"""Test that location expansion in `rustc_env` resolves `compile_data` targets in `rust_test`."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_library", "rust_test")

# ---------------------------------------------------------------------------
# Test: standalone rust_test with generated compile_data in rustc_env
# ---------------------------------------------------------------------------

def _standalone_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    expected = "${pwd}/" + env.ctx.bin_dir.path + "/test/unit/compile_data_env/generated.txt"
    action.env().contains_at_least({"GENERATED_PATH": expected})

def _standalone_compile_data_env_test(name):
    util.helper_target(
        write_file,
        name = name + "_gen_file",
        out = "generated.txt",
        content = ["hello"],
        newline = "unix",
    )

    # Standalone test: compile_data with a generated file
    util.helper_target(
        rust_test,
        name = name + "_target",
        srcs = ["test.rs"],
        compile_data = [name + "_gen_file"],
        edition = "2021",
        rustc_env = {
            "GENERATED_PATH": "$(execpath :{}_gen_file)".format(name),
        },
    )

    analysis_test(
        name = name,
        impl = _standalone_test_impl,
        target = name + "_target",
    )

# ---------------------------------------------------------------------------
# Test: rust_test wrapping a crate with source compile_data in rustc_env
# ---------------------------------------------------------------------------

def _crate_wrap_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.env().contains_at_least({"DATA_PATH": "test/unit/compile_data_env/data.txt"})

def _crate_wrap_compile_data_env_test(name):
    # Crate-wrap test: compile_data with a source file (not generated,
    # to avoid triggering transform_sources which has a separate bug
    # with crate= + generated compile_data)
    util.helper_target(
        rust_library,
        name = name + "_mylib",
        srcs = ["lib.rs"],
        edition = "2021",
    )

    util.helper_target(
        rust_test,
        name = name + "_target",
        crate = name + "_mylib",
        compile_data = ["data.txt"],
        edition = "2021",
        rustc_env = {
            "DATA_PATH": "$(rootpath data.txt)",
        },
    )

    analysis_test(
        name = name,
        impl = _crate_wrap_test_impl,
        target = name + "_target",
    )

# ---------------------------------------------------------------------------
# Test suite
# ---------------------------------------------------------------------------

def compile_data_env_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _standalone_compile_data_env_test,
            _crate_wrap_compile_data_env_test,
        ],
    )
