"""Analysis tests for a `rust_prost_toolchain` without a `tonic_runtime`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_proto//proto:defs.bzl", "proto_library")
load("@rules_rust//rust:defs.bzl", "rust_binary", "rust_common", "rust_library")
load("//:defs.bzl", "rust_prost_library", "rust_prost_toolchain", "rust_prost_transform")

def _dep_names(env):
    tut = analysistest.target_under_test(env)
    crates = [dep.crate_info for dep in tut[rust_common.crate_group_info].dep_variant_infos.to_list()]
    asserts.equals(env, 1, len(crates))
    return [dep.crate_info.name for dep in crates[0].deps.to_list() if dep.crate_info]

def _without_transform_test_impl(ctx):
    env = analysistest.begin(ctx)
    names = _dep_names(env)
    asserts.true(env, "prost_runtime" in names, "expected prost_runtime in {}".format(names))
    asserts.false(env, "tonic_runtime" in names, "unexpected tonic_runtime in {}".format(names))
    return analysistest.end(env)

def _with_transform_test_impl(ctx):
    env = analysistest.begin(ctx)
    names = _dep_names(env)
    asserts.true(env, "prost_runtime" in names, "expected prost_runtime in {}".format(names))
    asserts.true(env, "tonic_runtime" in names, "expected tonic_runtime in {}".format(names))
    return analysistest.end(env)

_CONFIG = {
    "//command_line_option:extra_toolchains": [str(Label(":prost_toolchain"))],
}

without_transform_test = analysistest.make(_without_transform_test_impl, config_settings = _CONFIG)

with_transform_test = analysistest.make(_with_transform_test_impl, config_settings = _CONFIG)

def tonic_runtime_optional_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    rust_library(
        name = "prost_runtime",
        srcs = ["lib.rs"],
        edition = "2021",
    )

    rust_library(
        name = "tonic_runtime",
        srcs = ["lib.rs"],
        edition = "2021",
    )

    rust_binary(
        name = "protoc_gen_plugin",
        srcs = ["plugin.rs"],
        edition = "2021",
    )

    rust_prost_toolchain(
        name = "prost_toolchain_impl",
        prost_plugin = ":protoc_gen_plugin",
        prost_runtime = ":prost_runtime",
        prost_types = ":prost_runtime",
        tonic_plugin = ":protoc_gen_plugin",
    )

    native.toolchain(
        name = "prost_toolchain",
        toolchain = ":prost_toolchain_impl",
        toolchain_type = "//:toolchain_type",
    )

    rust_prost_transform(
        name = "tonic_transform",
        deps = [":tonic_runtime"],
    )

    proto_library(
        name = "msg_proto",
        srcs = ["msg.proto"],
    )

    proto_library(
        name = "svc_proto",
        srcs = ["svc.proto"],
        data = [":tonic_transform"],
    )

    rust_prost_library(
        name = "msg_rs",
        proto = ":msg_proto",
        tags = ["manual"],
    )

    rust_prost_library(
        name = "svc_rs",
        proto = ":svc_proto",
        tags = ["manual"],
    )

    without_transform_test(
        name = "without_transform_test",
        target_under_test = ":msg_rs",
    )

    with_transform_test(
        name = "with_transform_test",
        target_under_test = ":svc_rs",
    )

    native.test_suite(
        name = name,
        tests = [
            ":with_transform_test",
            ":without_transform_test",
        ],
    )
