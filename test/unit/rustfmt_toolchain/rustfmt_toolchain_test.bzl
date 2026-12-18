"""Tests that `rustfmt_toolchain` analyzes for a platform without a Rust toolchain."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:rustfmt_toolchain.bzl", "rustfmt_toolchain")

def _rustfmt_toolchain_without_rust_toolchain_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, "rustfmt", target[platform_common.ToolchainInfo].rustfmt.basename)
    return analysistest.end(env)

rustfmt_toolchain_without_rust_toolchain_test = analysistest.make(
    _rustfmt_toolchain_without_rust_toolchain_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label(":no_rust_toolchain")),
    },
)

def rustfmt_toolchain_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """

    # No Rust toolchain registered in this workspace targets riscv64 bare metal.
    native.platform(
        name = "no_rust_toolchain",
        constraint_values = [
            "@platforms//cpu:riscv64",
            "@platforms//os:none",
        ],
    )

    write_file(
        name = "fake_rustfmt",
        out = "rustfmt",
        content = [],
        is_executable = True,
    )

    rustfmt_toolchain(
        name = "rustfmt_only",
        rustfmt = ":fake_rustfmt",
        tags = ["manual"],
    )

    rustfmt_toolchain_without_rust_toolchain_test(
        name = "rustfmt_toolchain_without_rust_toolchain_test",
        target_under_test = ":rustfmt_only",
    )

    native.test_suite(
        name = name,
        tests = [
            ":rustfmt_toolchain_without_rust_toolchain_test",
        ],
    )
