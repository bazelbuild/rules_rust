"""Tests for toolchain channel transitions"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary")

def _channel_transition_test_impl(env, target, is_nightly):
    action = env.expect.that_target(target).action_named("Rustc")

    if is_nightly:
        action.contains_at_least_args(["-Zunstable-options"])
    else:
        action.not_contains_arg("-Zunstable-options")

def _nightly_transition_test_impl(env, target):
    _channel_transition_test_impl(env, target, True)

def _stable_transition_test_impl(env, target):
    _channel_transition_test_impl(env, target, False)

def _define_bin(name):
    util.helper_target(
        write_file,
        name = name + "_main_rs",
        out = name + "_main.rs",
        content = [
            "fn main() {}",
            "",
        ],
    )

    util.helper_target(
        rust_binary,
        name = name + "_bin",
        srcs = [":" + name + "_main.rs"],
        edition = "2018",
        rustc_flags = select({
            "@rules_rust//rust/toolchain/channel:nightly": ["-Zunstable-options"],
            "//conditions:default": [],
        }),
    )

def _nightly_transition_test(name):
    _define_bin(name)
    analysis_test(
        name = name,
        impl = _nightly_transition_test_impl,
        target = ":" + name + "_bin",
        config_settings = {
            str(Label("//rust/toolchain/channel:channel")): "nightly",
        },
    )

def _stable_transition_test(name):
    _define_bin(name)
    analysis_test(
        name = name,
        impl = _stable_transition_test_impl,
        target = ":" + name + "_bin",
        config_settings = {
            str(Label("//rust/toolchain/channel:channel")): "stable",
        },
    )

def channel_transitions_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _nightly_transition_test,
            _stable_transition_test,
        ],
    )
