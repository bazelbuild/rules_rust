"""Unittest to verify workspace status stamping is applied to environment files"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_common", "rust_library", "rust_test")

_STAMP_ATTR_VALUES = (0, 1, -1)
_BUILD_FLAG_VALUES = ("true", "false")

def _assert_stamped(action):
    action.contains_at_least_args([
        "--volatile-status-file",
        "bazel-out/volatile-status.txt",
        "--stable-status-file",
        "bazel-out/stable-status.txt",
    ])

def _assert_not_stamped(action):
    action.not_contains_arg("--volatile-status-file")
    action.not_contains_arg("bazel-out/volatile-status.txt")
    action.not_contains_arg("--stable-status-file")
    action.not_contains_arg("bazel-out/stable-status.txt")

def _stamp_build_flag_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    flag_value = env.ctx.attr.flag_value

    is_test = target[rust_common.crate_info].is_test
    is_bin = target[rust_common.crate_info].type == "bin"

    # bazel build --stamp should lead to stamped rust binaries, but not
    # libraries and tests.
    if flag_value and is_bin and not is_test:
        _assert_stamped(action)
    else:
        _assert_not_stamped(action)

def _build_flag_stamp_test(name, target, flag_value):
    analysis_test(
        name = name,
        impl = _stamp_build_flag_test_impl,
        target = target,
        config_settings = {
            "//command_line_option:stamp": flag_value,
        },
        attrs = {
            "flag_value": attr.bool(mandatory = True),
        },
        attr_values = {
            "flag_value": flag_value,
        },
    )

def _build_flag_tests():
    tests = []
    for stamp_value in _BUILD_FLAG_VALUES:
        flag_bool = stamp_value == "true"
        if flag_bool:
            name = "default_with_build_flag_on"
            features = ["always_stamp"]
        else:
            name = "default_with_build_flag_off"
            features = ["never_stamp"]

        rust_library(
            name = "{}_lib".format(name),
            srcs = ["stamp.rs"],
            rustc_env_files = ["stamp.env"],
            edition = "2018",
            # Building with --stamp should not affect rust libraries
            crate_features = ["never_stamp"],
        )

        rust_binary(
            name = "{}_bin".format(name),
            srcs = ["stamp_main.rs"],
            edition = "2018",
            deps = [":{}_lib".format(name)],
            rustc_env_files = ["stamp.env"],
            crate_features = features,
        )

        rust_test(
            name = "{}_test".format(name),
            crate = ":{}_lib".format(name),
            edition = "2018",
            rustc_env_files = ["stamp.env"],
            # Building with --stamp should not affect tests
            crate_features = ["never_stamp"],
        )

        _build_flag_stamp_test(
            name = "lib_{}_test".format(name),
            target = ":{}_lib".format(name),
            flag_value = flag_bool,
        )
        _build_flag_stamp_test(
            name = "bin_{}_test".format(name),
            target = ":{}_bin".format(name),
            flag_value = flag_bool,
        )
        _build_flag_stamp_test(
            name = "test_{}_test".format(name),
            target = ":{}_test".format(name),
            flag_value = flag_bool,
        )

        tests.extend([
            ":lib_{}_test".format(name),
            ":bin_{}_test".format(name),
            ":test_{}_test".format(name),
        ])
    return tests

def _attribute_stamp_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    attribute_value = env.ctx.attr.attribute_value
    build_flag_value = env.ctx.attr.build_flag_value

    if attribute_value == 1:
        _assert_stamped(action)
    elif attribute_value == 0:
        _assert_not_stamped(action)
    elif build_flag_value:
        _assert_stamped(action)
    else:
        _assert_not_stamped(action)

def _stamp_attribute_test(name, target, attribute_value, build_flag_value):
    analysis_test(
        name = name,
        impl = _attribute_stamp_test_impl,
        target = target,
        config_settings = {
            "//command_line_option:stamp": build_flag_value,
        },
        attrs = {
            "attribute_value": attr.int(mandatory = True),
            "build_flag_value": attr.bool(mandatory = True),
        },
        attr_values = {
            "attribute_value": attribute_value,
            "build_flag_value": build_flag_value,
        },
    )

def _stamp_attribute_tests():
    tests = []

    for stamp_value in _STAMP_ATTR_VALUES:
        for flag_value in _BUILD_FLAG_VALUES:
            flag_bool = flag_value == "true"
            if stamp_value == 1:
                name = "always_stamp_build_flag_{}".format(flag_value)
            elif stamp_value == 0:
                name = "never_stamp_build_flag_{}".format(flag_value)
            else:
                name = "consult_cmdline_value_is_{}".format(flag_value)
            features = [name]

            util.helper_target(
                rust_library,
                name = "{}_lib".format(name),
                srcs = ["stamp.rs"],
                edition = "2018",
                rustc_env_files = [":stamp.env"],
                stamp = stamp_value,
                crate_features = features,
            )

            # Manual so it doesn't try to run with `bazel test //test/...`,
            # since it is sensitive to the `--stamp` value overridden in the
            # analysis test.
            util.helper_target(
                rust_test,
                name = "{}_unit_test".format(name),
                crate = ":{}_lib".format(name),
                edition = "2018",
                rustc_env_files = [":stamp.env"],
                stamp = stamp_value,
                crate_features = features,
            )

            util.helper_target(
                rust_binary,
                name = "{}_bin".format(name),
                srcs = ["stamp_main.rs"],
                edition = "2018",
                deps = [":{}_lib".format(name)],
                rustc_env_files = [":stamp.env"],
                stamp = stamp_value,
                crate_features = features,
            )

            _stamp_attribute_test(
                name = "lib_{}_test".format(name),
                target = ":{}_lib".format(name),
                attribute_value = stamp_value,
                build_flag_value = flag_bool,
            )
            _stamp_attribute_test(
                name = "bin_{}_test".format(name),
                target = ":{}_bin".format(name),
                attribute_value = stamp_value,
                build_flag_value = flag_bool,
            )
            _stamp_attribute_test(
                name = "test_{}_test".format(name),
                target = ":{}_unit_test".format(name),
                attribute_value = stamp_value,
                build_flag_value = flag_bool,
            )

            tests.extend([
                ":lib_{}_test".format(name),
                ":bin_{}_test".format(name),
                ":test_{}_test".format(name),
            ])
    return tests

def _process_wrapper_with_stamp_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    _assert_not_stamped(action)

def _process_wrapper_tests():
    analysis_test(
        name = "test_process_wrapper_with_stamp_test",
        impl = _process_wrapper_with_stamp_test_impl,
        target = "//util/process_wrapper:process_wrapper",
        config_settings = {
            "//command_line_option:stamp": True,
        },
    )

    return [":test_process_wrapper_with_stamp_test"]

def stamp_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    tests = _build_flag_tests() + _stamp_attribute_tests() + _process_wrapper_tests()

    native.test_suite(
        name = name,
        tests = tests,
    )
