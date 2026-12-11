"""Starlark unit tests for the bootstrap process wrapper"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")

def _enable_sh_toolchain_test_impl(env, target):
    expected_mnemonic = "ExecutableSymlink" if env.ctx.attr.expected_ext == ".bat" else "TemplateExpand"
    env.expect.that_action(target.actions[0]).mnemonic().equals(expected_mnemonic)

def _disable_sh_toolchain_test_impl(env, target):
    env.expect.that_action(target.actions[0]).mnemonic().equals("ExecutableSymlink")

def _enable_sh_toolchain_test(name):
    analysis_test(
        name = name,
        impl = _enable_sh_toolchain_test_impl,
        target = Label("//util/process_wrapper:bootstrap_process_wrapper"),
        config_settings = {
            str(Label("//rust/settings:experimental_use_sh_toolchain_for_bootstrap_process_wrapper")): True,
        },
        attrs = {
            "expected_ext": attr.string(
                doc = "The expected extension for the bootstrap script.",
                mandatory = True,
                values = [
                    ".bat",
                    ".sh",
                ],
            ),
        },
        attr_values = {
            "expected_ext": select({
                "@platforms//os:windows": ".bat",
                "//conditions:default": ".sh",
            }),
        },
    )

def _disable_sh_toolchain_test(name):
    analysis_test(
        name = name,
        impl = _disable_sh_toolchain_test_impl,
        target = Label("//util/process_wrapper:bootstrap_process_wrapper"),
        config_settings = {
            str(Label("//rust/settings:experimental_use_sh_toolchain_for_bootstrap_process_wrapper")): False,
        },
    )

def process_wrapper_bootstrap_test_suite(name, **kwargs):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
        **kwargs (dict): Additional keyword arguments.
    """
    _enable_sh_toolchain_test(name = "enable_sh_toolchain_test")
    _disable_sh_toolchain_test(name = "disable_sh_toolchain_test")

    native.test_suite(
        name = name,
        tests = [
            ":disable_sh_toolchain_test",
            ":enable_sh_toolchain_test",
        ],
        **kwargs
    )
