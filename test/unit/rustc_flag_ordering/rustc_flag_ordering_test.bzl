"""Unittest to verify rustc flag ordering"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_library", "rust_test")

def _rustc_flag_ordering_test_impl(env, target):
    action = target.actions[0]
    env.expect.that_action(action).mnemonic().equals("Rustc")

    # We expect:
    # 1. --edition=2018 (one of the flags added by default by construct_arguments)
    # 2. --test (added via rust_flags in rust_test, now moved right before authored flags)
    # 3. --cfg=my_authored_flag (added via rustc_flags attribute, added last in construct_arguments)
    env.expect.that_action(action).argv().contains_at_least([
        "--edition=2018",
        "--test",
        "--cfg=my_authored_flag",
    ]).in_order()

def _rustc_flag_ordering_test(name):
    util.helper_target(
        rust_test,
        name = name + "_test_target",
        srcs = ["lib.rs"],
        edition = "2018",
        rustc_flags = ["--cfg=my_authored_flag"],
    )

    analysis_test(
        name = name,
        target = ":" + name + "_test_target",
        impl = _rustc_flag_ordering_test_impl,
    )

_CAP_LINTS_SETTING = str(Label("//rust/settings:cap_lints_in_external_repositories"))
_EXTERNAL_LIBRARY = "@generated_inputs_in_external_repo//lib:generated_inputs_external_repo"

def _rustc_action(target):
    return [action for action in target.actions if action.mnemonic == "Rustc"][0]

def _capped_test_impl(env, target):
    env.expect.that_action(_rustc_action(target)).contains_at_least_args(["--cap-lints=allow"])

def _not_capped_test_impl(env, target):
    env.expect.that_action(_rustc_action(target)).not_contains_arg("--cap-lints=allow")

def _cap_lints_external_repository_test(name):
    # Lints of a crate outside the main repository are capped as Cargo caps
    # them for registry and git dependencies.
    analysis_test(
        name = name,
        target = _EXTERNAL_LIBRARY,
        impl = _capped_test_impl,
        config_settings = {_CAP_LINTS_SETTING: True},
    )

def _cap_lints_opt_in_test(name):
    analysis_test(
        name = name,
        target = _EXTERNAL_LIBRARY,
        impl = _not_capped_test_impl,
    )

def _cap_lints_main_repository_test(name):
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        edition = "2018",
    )

    analysis_test(
        name = name,
        target = ":" + name + "_lib",
        impl = _not_capped_test_impl,
        config_settings = {_CAP_LINTS_SETTING: True},
    )

def rustc_flag_ordering_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _rustc_flag_ordering_test,
            _cap_lints_external_repository_test,
            _cap_lints_opt_in_test,
            _cap_lints_main_repository_test,
        ],
    )
