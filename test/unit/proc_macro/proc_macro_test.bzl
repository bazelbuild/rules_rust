"""Unittest to verify proc-macro targets"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_proc_macro", "rust_test")

def _has_adjacent(items, pair):
    return any([items[i:i + len(pair)] == pair for i in range(len(items) - len(pair) + 1)])

def _unit_test_impl(env, target, edition, is_wrapper):
    action = env.expect.that_target(target).action_named("Rustc")

    if edition == "2015":
        # Edition 2015 does not use `--extern proc_macro` instead this
        # must be explicitly set in Rust code.
        env.expect.where(
            detail = "Expected argv not to contain adjacent flags ['--extern', 'proc_macro']",
        ).that_bool(_has_adjacent(action.actual.argv, ["--extern", "proc_macro"])).equals(False)
    elif edition == "2018":
        # `--extern proc_macro` is required to resolve build proc-macro
        env.expect.where(
            detail = "Expected argv to contain adjacent flags ['--extern', 'proc_macro']",
        ).that_bool(_has_adjacent(action.actual.argv, ["--extern", "proc_macro"])).equals(True)
        if not is_wrapper:
            action.argv().contains("--edition=2018")
    else:
        fail("Unexpected edition")

def _extern_flag_not_passed_when_compiling_macro_2015_impl(env, target):
    _unit_test_impl(env, target, "2015", False)

def _extern_flag_not_passed_when_compiling_macro_2015(name):
    analysis_test(
        name = name,
        impl = _extern_flag_not_passed_when_compiling_macro_2015_impl,
        target = ":proc_macro_2015",
    )

def _extern_flag_passed_when_compiling_macro_2018_impl(env, target):
    _unit_test_impl(env, target, "2018", False)

def _extern_flag_passed_when_compiling_macro_2018(name):
    analysis_test(
        name = name,
        impl = _extern_flag_passed_when_compiling_macro_2018_impl,
        target = ":proc_macro_2018",
    )

def _extern_flag_not_passed_when_compiling_macro_wrapper_rule_2015_impl(env, target):
    _unit_test_impl(env, target, "2015", True)

def _extern_flag_not_passed_when_compiling_macro_wrapper_rule_2015(name):
    util.helper_target(
        rust_test,
        name = name + "_wrapper",
        crate = ":proc_macro_2015",
        edition = "2015",
    )

    analysis_test(
        name = name,
        impl = _extern_flag_not_passed_when_compiling_macro_wrapper_rule_2015_impl,
        target = name + "_wrapper",
    )

def _extern_flag_passed_when_compiling_macro_wrapper_rule_2018_impl(env, target):
    _unit_test_impl(env, target, "2018", True)

def _extern_flag_passed_when_compiling_macro_wrapper_rule_2018(name):
    util.helper_target(
        rust_test,
        name = name + "_wrapper",
        crate = ":proc_macro_2018",
        edition = "2018",
    )

    analysis_test(
        name = name,
        impl = _extern_flag_passed_when_compiling_macro_wrapper_rule_2018_impl,
        target = name + "_wrapper",
    )

def proc_macro_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    for edition in ["2015", "2018"]:
        rust_proc_macro(
            name = "proc_macro_{}".format(edition),
            srcs = [
                "proc_macro_{}.rs".format(edition),
            ],
            edition = edition,
            visibility = ["//test:__subpackages__"],
        )

    test_suite(
        name = name,
        tests = [
            _extern_flag_not_passed_when_compiling_macro_2015,
            _extern_flag_passed_when_compiling_macro_2018,
            _extern_flag_not_passed_when_compiling_macro_wrapper_rule_2015,
            _extern_flag_passed_when_compiling_macro_wrapper_rule_2018,
        ],
    )
