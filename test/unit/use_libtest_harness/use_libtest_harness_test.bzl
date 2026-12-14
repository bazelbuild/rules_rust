"""Unittest to verify ordering of rust stdlib in rust_library() CcInfo"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_test")

def _has_adjacent(items, pair):
    return any([items[i:i + len(pair)] == pair for i in range(len(items) - len(pair) + 1)])

def _use_libtest_harness_rustc_flags_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.argv().contains("test/unit/use_libtest_harness/mytest.rs")
    action.argv().contains("--test")
    env.expect.where(
        detail = "Expected argv not to contain adjacent flags ['--cfg', 'test']",
    ).that_bool(_has_adjacent(action.actual.argv, ["--cfg", "test"])).equals(False)

def _use_libtest_harness_rustc_flags_test(name):
    util.helper_target(
        rust_test,
        name = name + "_target",
        srcs = ["mytest.rs"],
        edition = "2018",
    )

    analysis_test(
        name = name,
        impl = _use_libtest_harness_rustc_flags_test_impl,
        target = name + "_target",
    )

def _use_libtest_harness_rustc_noharness_flags_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.argv().contains("test/unit/use_libtest_harness/mytest_noharness.rs")
    action.argv().not_contains("--test")
    env.expect.where(
        detail = "Expected argv to contain adjacent flags ['--cfg', 'test']",
    ).that_bool(_has_adjacent(action.actual.argv, ["--cfg", "test"])).equals(True)

def _use_libtest_harness_rustc_noharness_flags_test(name):
    util.helper_target(
        rust_test,
        name = name + "_target",
        srcs = ["mytest_noharness.rs"],
        edition = "2018",
        use_libtest_harness = False,
    )

    analysis_test(
        name = name,
        impl = _use_libtest_harness_rustc_noharness_flags_test_impl,
        target = name + "_target",
    )

def _use_libtest_harness_rustc_noharness_main_flags_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.argv().contains("test/unit/use_libtest_harness/main.rs")
    action.argv().not_contains("--test")
    env.expect.where(
        detail = "Expected argv to contain adjacent flags ['--cfg', 'test']",
    ).that_bool(_has_adjacent(action.actual.argv, ["--cfg", "test"])).equals(True)

def _use_libtest_harness_rustc_noharness_main_flags_test(name):
    util.helper_target(
        rust_test,
        name = name + "_target",
        srcs = [
            "main.rs",
            "mytest.rs",
        ],
        edition = "2018",
        use_libtest_harness = False,
    )

    analysis_test(
        name = name,
        impl = _use_libtest_harness_rustc_noharness_main_flags_test_impl,
        target = name + "_target",
    )

def use_libtest_harness_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _use_libtest_harness_rustc_flags_test,
            _use_libtest_harness_rustc_noharness_flags_test,
            _use_libtest_harness_rustc_noharness_main_flags_test,
        ],
    )
