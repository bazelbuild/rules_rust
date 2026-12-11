"""Starlark tests for `//rust/settings/lto`"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_library", "rust_proc_macro")

def _lto_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    lto_setting = env.ctx.attr.expected_lto_setting
    embed_bitcode = env.ctx.attr.expected_embed_bitcode
    linker_plugin = env.ctx.attr.expected_linker_plugin

    # Check if LTO is enabled.
    if lto_setting:
        action.contains_at_least_args(["-Clto={}".format(lto_setting)])
    else:
        action.argv().not_contains_predicate(matching.str_startswith("-Clto"))

    # Check if we should embed bitcode.
    if embed_bitcode:
        action.contains_at_least_args(["-Cembed-bitcode={}".format(embed_bitcode)])
    else:
        action.argv().not_contains_predicate(matching.str_startswith("-Cembed-bitcode"))

    # Check if we should use linker plugin LTO.
    if linker_plugin:
        action.contains_at_least_args(["-Clinker-plugin-lto"])
    else:
        action.not_contains_arg("-Clinker-plugin-lto")

def _lto_test(
        name,
        rule_fn,
        config_settings,
        expected_lto_setting = "",
        expected_embed_bitcode = "",
        expected_linker_plugin = False):
    util.helper_target(
        write_file,
        name = name + "_src",
        out = name + "_lib.rs",
        content = [
            "#[allow(dead_code)]",
            "fn add() {}",
            "",
        ],
    )
    util.helper_target(
        rule_fn,
        name = name + "_subject",
        srcs = [":" + name + "_lib.rs"],
        edition = "2021",
    )
    analysis_test(
        name = name,
        impl = _lto_test_impl,
        target = ":" + name + "_subject",
        config_settings = config_settings,
        attrs = {
            "expected_embed_bitcode": attr.string(default = ""),
            "expected_linker_plugin": attr.bool(default = False),
            "expected_lto_setting": attr.string(default = ""),
        },
        attr_values = {
            "expected_embed_bitcode": expected_embed_bitcode,
            "expected_linker_plugin": expected_linker_plugin,
            "expected_lto_setting": expected_lto_setting,
        },
    )

def _lto_level_default_test(name):
    _lto_test(
        name = name,
        rule_fn = rust_library,
        config_settings = {},
        expected_embed_bitcode = "no",
    )

def _lto_level_manual_test(name):
    _lto_test(
        name = name,
        rule_fn = rust_library,
        config_settings = {str(Label("//rust/settings:lto")): "manual"},
    )

def _lto_level_off_test(name):
    _lto_test(
        name = name,
        rule_fn = rust_library,
        config_settings = {str(Label("//rust/settings:lto")): "off"},
        expected_lto_setting = "off",
        expected_embed_bitcode = "no",
    )

def _lto_level_thin_test(name):
    _lto_test(
        name = name,
        rule_fn = rust_library,
        config_settings = {str(Label("//rust/settings:lto")): "thin"},
        expected_lto_setting = "thin",
        expected_linker_plugin = True,
    )

def _lto_level_fat_test(name):
    _lto_test(
        name = name,
        rule_fn = rust_library,
        config_settings = {str(Label("//rust/settings:lto")): "fat"},
        expected_lto_setting = "fat",
        expected_linker_plugin = True,
    )

def _lto_proc_macro_test(name):
    _lto_test(
        name = name,
        rule_fn = rust_proc_macro,
        config_settings = {str(Label("//rust/settings:lto")): "thin"},
        expected_embed_bitcode = "no",
    )

def lto_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _lto_level_default_test,
            _lto_level_manual_test,
            _lto_level_off_test,
            _lto_level_thin_test,
            _lto_level_fat_test,
            _lto_proc_macro_test,
        ],
    )
