"""Unit tests for crate names."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("//rust:defs.bzl", "rust_binary", "rust_library", "rust_shared_library", "rust_static_library", "rust_test", "rust_test_suite")

def _prefix_then_digit_matcher(prefix):
    return matching.custom(
        "starts with '{}' followed by a digit".format(prefix),
        lambda value: value.startswith(prefix) and len(value) > len(prefix) and value[len(prefix)].isdigit(),
    )

def _crate_name_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").contains_at_least_args([
        "--crate-name=" + env.ctx.attr.expected_crate_name,
    ])

def _slib_library_name_test_impl(env, target):
    """Regression test for extra-filename.

    Checks that the extra hash value appended to the library filename only
    contains one dash. Previously, the hash for `slib` was negative,
    resulting in an extra dash in the filename (--codegen_extra_filename=--NUM).

    Args:
      env: Test environment.
      target: Target under test.
    """
    action = env.expect.that_target(target).action_named("Rustc")
    action.argv().contains_predicate(_prefix_then_digit_matcher("--codegen=metadata=-"))
    action.argv().contains_predicate(_prefix_then_digit_matcher("--codegen=extra-filename=-"))

def _no_extra_filename_test_impl(env, target):
    """Check that no extra filename is used.

    Args:
      env: Test environment.
      target: Target under test.
    """
    action = env.expect.that_target(target).action_named("Rustc")
    action.argv().not_contains_predicate(matching.str_startswith("--codegen=metadata="))
    action.argv().not_contains_predicate(matching.str_startswith("--codegen=extra-filename="))

def _define_test_targets():
    rust_library(
        name = "default/crate-name-library",
        srcs = ["lib.rs"],
        edition = "2018",
    )

    rust_library(
        name = "custom-crate-name-library",
        crate_name = "custom_name",
        srcs = ["lib.rs"],
        edition = "2018",
    )

    rust_binary(
        name = "default/crate-name-binary",
        srcs = ["main.rs"],
        edition = "2018",
    )

    rust_binary(
        name = "custom-crate-name-binary",
        crate_name = "custom_name",
        srcs = ["main.rs"],
        edition = "2018",
    )

    rust_binary(
        name = "custom_bin_target_name",
        crate_name = "smain",
        srcs = [
            "smain.rs",
            "add.rs",
        ],
        edition = "2018",
    )

    rust_test(
        name = "default/crate-name-test",
        srcs = ["main.rs"],
        edition = "2018",
    )

    rust_test(
        name = "custom-crate-name-test",
        crate_name = "custom_name",
        srcs = ["main.rs"],
        edition = "2018",
    )

    rust_test(
        name = "custom_named_test",
        crate_name = "stest",
        srcs = [
            "stest.rs",
            "add.rs",
        ],
        edition = "2018",
    )

    rust_library(
        name = "slib",
        srcs = ["slib.rs"],
        edition = "2018",
    )

    rust_library(
        name = "custom_lib_target_name",
        crate_name = "slib",
        srcs = [
            "slib.rs",
            "add.rs",
        ],
        edition = "2018",
    )

    rust_shared_library(
        name = "shared_lib",
        srcs = ["lib.rs"],
        edition = "2018",
    )

    rust_static_library(
        name = "static_lib",
        srcs = ["lib.rs"],
        edition = "2018",
    )

    rust_test_suite(
        name = "default/crate-name-rust-test-suite",
        srcs = ["foo.bar.main.rs"],
        edition = "2018",
    )

def _crate_name_analysis_test(name, target, expected_crate_name):
    analysis_test(
        name = name,
        impl = _crate_name_test_impl,
        target = target,
        attrs = {
            "expected_crate_name": attr.string(mandatory = True),
        },
        attr_values = {
            "expected_crate_name": expected_crate_name,
        },
    )

def _default_crate_name_library_test(name):
    # Note: Hyphens in crate name converted to underscores.
    _crate_name_analysis_test(
        name = name,
        target = ":default/crate-name-library",
        expected_crate_name = "default_crate_name_library",
    )

def _custom_crate_name_library_test(name):
    _crate_name_analysis_test(
        name = name,
        target = ":custom-crate-name-library",
        expected_crate_name = "custom_name",
    )

def _default_crate_name_binary_test(name):
    # Note: Hyphens in crate name converted to underscores.
    _crate_name_analysis_test(
        name = name,
        target = ":default/crate-name-binary",
        expected_crate_name = "default_crate_name_binary",
    )

def _custom_crate_name_binary_test(name):
    _crate_name_analysis_test(
        name = name,
        target = ":custom-crate-name-binary",
        expected_crate_name = "custom_name",
    )

def _default_crate_name_test_test(name):
    # Note: Hyphens in crate name converted to underscores.
    _crate_name_analysis_test(
        name = name,
        target = ":default/crate-name-test",
        expected_crate_name = "default_crate_name_test",
    )

def _custom_crate_name_test_test(name):
    _crate_name_analysis_test(
        name = name,
        target = ":custom-crate-name-test",
        expected_crate_name = "custom_name",
    )

def _slib_library_name_test(name):
    analysis_test(
        name = name,
        impl = _slib_library_name_test_impl,
        target = ":slib",
    )

def _no_extra_filename_for_shared_library_test(name):
    analysis_test(
        name = name,
        impl = _no_extra_filename_test_impl,
        target = ":shared_lib",
    )

def _no_extra_filename_for_static_library_test(name):
    analysis_test(
        name = name,
        impl = _no_extra_filename_test_impl,
        target = ":static_lib",
    )

def _default_crate_name_rust_test_suite_test(name):
    # Note: Hyphens and Dots in crate name converted to underscores.
    _crate_name_analysis_test(
        name = name,
        target = ":default/crate-name-rust-test-suite_foo.bar.main_test",
        expected_crate_name = "default_crate_name_rust_test_suite_foo_bar_main_test",
    )

def crate_name_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    _define_test_targets()

    test_suite(
        name = name,
        tests = [
            _default_crate_name_library_test,
            _custom_crate_name_library_test,
            _default_crate_name_binary_test,
            _custom_crate_name_binary_test,
            _default_crate_name_test_test,
            _custom_crate_name_test_test,
            _slib_library_name_test,
            _no_extra_filename_for_shared_library_test,
            _no_extra_filename_for_static_library_test,
            _default_crate_name_rust_test_suite_test,
        ],
    )
