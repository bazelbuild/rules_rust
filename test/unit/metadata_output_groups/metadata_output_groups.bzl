"""Unittests for rust rules."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_library", "rust_proc_macro", "rust_test")

_METADATA_CONFIG_SETTINGS = {
    str(Label("//rust/settings:always_enable_metadata_output_groups")): True,
    str(Label("//rust/settings:rustc_output_diagnostics")): True,
}

def _metadata_output_groups_present_test_impl(env, target):
    output_groups = target[OutputGroupInfo]
    build_metadata = [f.basename for f in output_groups.build_metadata.to_list()]
    rustc_rmeta_output = [f.basename for f in output_groups.rustc_rmeta_output.to_list()]

    env.expect.that_collection(build_metadata).contains_exactly_predicates([
        matching.str_endswith(".rmeta"),
    ])
    env.expect.that_collection(rustc_rmeta_output).contains_exactly_predicates([
        matching.str_endswith(".rustc-output"),
    ])

def _metadata_output_groups_missing_test_impl(env, target):
    output_groups = target[OutputGroupInfo]
    env.expect.where(
        detail = "Expected no build_metadata output group",
    ).that_bool(hasattr(output_groups, "build_metadata")).equals(False)
    env.expect.where(
        detail = "Expected no rustc_rmeta_output output group",
    ).that_bool(hasattr(output_groups, "rustc_rmeta_output")).equals(False)

def _metadata_output_groups_test(name, rule_fn, src, always_enable):
    util.helper_target(
        rule_fn,
        name = name + "_subject",
        srcs = [src],
        edition = "2021",
    )
    analysis_test(
        name = name,
        impl = (
            _metadata_output_groups_present_test_impl if always_enable else _metadata_output_groups_missing_test_impl
        ),
        target = ":" + name + "_subject",
        config_settings = _METADATA_CONFIG_SETTINGS if always_enable else {},
    )

def _bin_test_with_metadata(name):
    _metadata_output_groups_test(name, rust_binary, "bin.rs", always_enable = True)

def _lib_test_with_metadata(name):
    _metadata_output_groups_test(name, rust_library, "lib.rs", always_enable = True)

def _macro_test_with_metadata(name):
    _metadata_output_groups_test(name, rust_proc_macro, "macro.rs", always_enable = True)

def _unit_test_with_metadata(name):
    _metadata_output_groups_test(name, rust_test, "unit.rs", always_enable = True)

def _bin_test_without_metadata(name):
    _metadata_output_groups_test(name, rust_binary, "bin.rs", always_enable = False)

def _lib_test_without_metadata(name):
    _metadata_output_groups_test(name, rust_library, "lib.rs", always_enable = False)

def _macro_test_without_metadata(name):
    _metadata_output_groups_test(name, rust_proc_macro, "macro.rs", always_enable = False)

def _unit_test_without_metadata(name):
    _metadata_output_groups_test(name, rust_test, "unit.rs", always_enable = False)

def metadata_output_groups_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _bin_test_with_metadata,
            _lib_test_with_metadata,
            _macro_test_with_metadata,
            _unit_test_with_metadata,
            _bin_test_without_metadata,
            _lib_test_without_metadata,
            _macro_test_without_metadata,
            _unit_test_without_metadata,
        ],
    )
