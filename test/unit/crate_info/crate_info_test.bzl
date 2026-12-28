"""Unittests for rust rules."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load(
    "//rust:defs.bzl",
    "rust_common",
    "rust_library",
    "rust_proc_macro",
    "rust_shared_library",
    "rust_static_library",
)

# Sentinel injected via `--action_env` (see config_settings below). It enters
# `ctx.configuration.default_shell_env` of the target under test; if the leak
# regresses, it will surface inside `CrateInfo.rustc_env`.
_LEAK_CANARY_KEY = "RULES_RUST_CRATE_INFO_LEAK_CANARY"
_LEAK_CANARY_VALUE = "leaked"

_LEAK_CANARY_CONFIG_SETTINGS = {
    "//command_line_option:action_env": [
        "{}={}".format(_LEAK_CANARY_KEY, _LEAK_CANARY_VALUE),
    ],
}

def _rule_provides_crate_info_test_impl(env, target):
    env.expect.where(
        detail = "{} should provide CrateInfo".format(target.label.name),
    ).that_bool(rust_common.crate_info in target).equals(True)

def _rule_does_not_provide_crate_info_test_impl(env, target):
    env.expect.where(
        detail = "{} should not provide CrateInfo".format(target.label.name),
    ).that_bool(rust_common.crate_info in target).equals(False)
    env.expect.where(
        detail = "{} should provide a TestCrateInfo".format(target.label.name),
    ).that_bool(rust_common.test_crate_info in target).equals(True)

def _crate_info_does_not_leak_default_shell_env_test_impl(env, target):
    crate_info = target[rust_common.crate_info]

    # Note: a structural "no key from default_shell_env appears in rustc_env"
    # check would false-positive on Windows, where `env_from_args` legitimately
    # carries cc_toolchain link_env values (PATH, ...) for crates that emit a
    # dylib (e.g. proc_macro). The canary is unambiguous: nothing except an
    # explicit --action_env produces it, so its presence proves a leak.
    env.expect.where(
        detail = (
            "CrateInfo.rustc_env leaked default_shell_env: found key '{key}'. " +
            "See bazelbuild/rules_rust#3989."
        ).format(key = _LEAK_CANARY_KEY),
    ).that_dict(crate_info.rustc_env).keys().not_contains(_LEAK_CANARY_KEY)

def _rlib_provides_crate_info_test(name):
    util.helper_target(
        rust_library,
        name = name + "_rlib",
        srcs = ["lib.rs"],
        edition = "2018",
    )
    analysis_test(
        name = name,
        impl = _rule_provides_crate_info_test_impl,
        target = ":" + name + "_rlib",
    )

def _proc_macro_provides_crate_info_test(name):
    util.helper_target(
        rust_proc_macro,
        name = name + "_proc_macro",
        srcs = ["lib.rs"],
        edition = "2018",
    )
    analysis_test(
        name = name,
        impl = _rule_provides_crate_info_test_impl,
        target = ":" + name + "_proc_macro",
    )

def _cdylib_does_not_provide_crate_info_test(name):
    util.helper_target(
        rust_shared_library,
        name = name + "_cdylib",
        srcs = ["lib.rs"],
        edition = "2018",
    )
    analysis_test(
        name = name,
        impl = _rule_does_not_provide_crate_info_test_impl,
        target = ":" + name + "_cdylib",
    )

def _staticlib_does_not_provide_crate_info_test(name):
    util.helper_target(
        rust_static_library,
        name = name + "_staticlib",
        srcs = ["lib.rs"],
        edition = "2018",
    )
    analysis_test(
        name = name,
        impl = _rule_does_not_provide_crate_info_test_impl,
        target = ":" + name + "_staticlib",
    )

def _rlib_crate_info_does_not_leak_default_shell_env_test(name):
    util.helper_target(
        rust_library,
        name = name + "_rlib",
        srcs = ["lib.rs"],
        edition = "2018",
    )
    analysis_test(
        name = name,
        impl = _crate_info_does_not_leak_default_shell_env_test_impl,
        target = ":" + name + "_rlib",
        config_settings = _LEAK_CANARY_CONFIG_SETTINGS,
    )

def _proc_macro_crate_info_does_not_leak_default_shell_env_test(name):
    util.helper_target(
        rust_proc_macro,
        name = name + "_proc_macro",
        srcs = ["lib.rs"],
        edition = "2018",
    )
    analysis_test(
        name = name,
        impl = _crate_info_does_not_leak_default_shell_env_test_impl,
        target = ":" + name + "_proc_macro",
        config_settings = _LEAK_CANARY_CONFIG_SETTINGS,
    )

def crate_info_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _rlib_provides_crate_info_test,
            _proc_macro_provides_crate_info_test,
            _cdylib_does_not_provide_crate_info_test,
            _staticlib_does_not_provide_crate_info_test,
            _rlib_crate_info_does_not_leak_default_shell_env_test,
            _proc_macro_crate_info_does_not_leak_default_shell_env_test,
        ],
    )
