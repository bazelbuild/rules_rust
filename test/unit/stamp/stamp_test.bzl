"""Unittest to verify workspace status stamping is applied to environment files"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:defs.bzl", "cc_library")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_common", "rust_library", "rust_test")

_STAMP_ATTR_VALUES = (0, 1, -1)
_BUILD_FLAG_VALUES = ("true", "false")

# TODO: Fix pipeline compilation on windows
# https://github.com/bazelbuild/rules_rust/issues/3383
_NO_WINDOWS = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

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

def _is_running_on_linux(ctx):
    return ctx.target_platform_has_constraint(ctx.attr._linux[platform_common.ConstraintValueInfo])

def _assert_action_stamp(env, action, expected):
    input_basenames = [f.basename for f in action.actual.inputs.to_list()]
    verb = "Expected" if expected else "Expected no"

    for status_basename in (env.ctx.version_file.basename, env.ctx.info_file.basename):
        subject = env.expect.where(
            detail = "{} {} in {} inputs".format(verb, status_basename, action.actual.mnemonic),
        ).that_collection(input_basenames)
        if expected:
            subject.contains(status_basename)
        else:
            subject.not_contains(status_basename)
    for flag in ("--volatile-status-file", "--stable-status-file"):
        if expected:
            action.contains_at_least_args([flag])
        else:
            action.not_contains_arg(flag)

def _plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test_impl(env, target):
    rustc_action = env.expect.that_target(target).action_named("Rustc")
    actions = target.actions

    cpp_link_actions = [a for a in actions if a.mnemonic == "CppLink"]
    expected_cpp_link_count = 1 if env.ctx.attr.expect_cpp_link else 0
    env.expect.where(
        detail = "Expected {} CppLink action(s), found {}".format(expected_cpp_link_count, len(cpp_link_actions)),
    ).that_collection(cpp_link_actions).has_size(expected_cpp_link_count)

    # Verify CARGO_MANIFEST_DIR uses ${pwd}/... and does not trigger stamping.
    manifest_dir = rustc_action.actual.env.get("CARGO_MANIFEST_DIR", "")
    env.expect.where(
        detail = "Expected CARGO_MANIFEST_DIR to start with '${pwd}/', got: " + manifest_dir,
    ).that_bool(manifest_dir.startswith("${pwd}/")).equals(True)
    _assert_action_stamp(env, rustc_action, expected = False)

    # Native linkstamps are only supported on Linux.
    if _is_running_on_linux(env.ctx) and (env.ctx.attr.expect_cpp_link or env.ctx.attr.expect_linkstamp_in_rustc_inputs):
        linkstamp_actions = [a for a in actions if a.mnemonic == "CppLinkstampCompile"]
        env.expect.where(
            detail = "Expected at least 1 CppLinkstampCompile action on stamped rust_binary",
        ).that_bool(len(linkstamp_actions) >= 1).equals(True)
        if linkstamp_actions:
            linkstamp_out = linkstamp_actions[0].outputs.to_list()[0]
            if env.ctx.attr.expect_cpp_link and cpp_link_actions:
                env.expect.where(
                    detail = "Expected linkstamp output {} in CppLink inputs".format(linkstamp_out),
                ).that_collection(cpp_link_actions[0].inputs.to_list()).contains(linkstamp_out)
            elif env.ctx.attr.expect_linkstamp_in_rustc_inputs:
                env.expect.where(
                    detail = "Expected linkstamp output {} in Rustc inputs".format(linkstamp_out),
                ).that_collection(rustc_action.actual.inputs.to_list()).contains(linkstamp_out)

def _generated_root_omits_rustc_stamp_test_impl(env, target):
    rustc_action = env.expect.that_target(target).action_named("Rustc")

    rustc_action.env().contains_at_least({
        "CARGO_MANIFEST_DIR": "${pwd}/${cargo_manifest_dir}",
    })
    _assert_action_stamp(env, rustc_action, expected = False)

def _rustc_action_stamp_with_env_check_test_impl(env, target):
    rustc_action = env.expect.that_target(target).action_named("Rustc")
    if env.ctx.attr.expected_env:
        rustc_action.env().contains_at_least(env.ctx.attr.expected_env)
    _assert_action_stamp(env, rustc_action, expected = env.ctx.attr.expected_stamp)

def _rustc_action_stamp_test(
        name,
        target,
        expected_stamp,
        config_settings,
        expected_env = None):
    analysis_test(
        name = name,
        impl = _rustc_action_stamp_with_env_check_test_impl,
        target = target,
        config_settings = config_settings,
        attrs = {
            "expected_env": attr.string_dict(default = {}),
            "expected_stamp": attr.bool(mandatory = True),
        },
        attr_values = {
            "expected_env": expected_env or {},
            "expected_stamp": expected_stamp,
        },
    )

def _pipelined_stamp_test_impl(env, target):
    _assert_action_stamp(
        env,
        env.expect.that_target(target).action_named("Rustc"),
        expected = env.ctx.attr.expected_stamp,
    )
    _assert_action_stamp(
        env,
        env.expect.that_target(target).action_named("RustcMetadata"),
        expected = env.ctx.attr.expected_stamp,
    )

def _pipelined_stamp_test(name, target, expected_stamp):
    analysis_test(
        name = name,
        impl = _pipelined_stamp_test_impl,
        target = target,
        config_settings = {
            str(Label("//rust/settings:pipelined_compilation")): True,
        },
        attrs = {
            "expected_stamp": attr.bool(mandatory = True),
        },
        attr_values = {
            "expected_stamp": expected_stamp,
        },
    )

def _stamp_gate_tests():
    # Native linkstamps are only supported by the builtin Linux C++ toolchain.
    util.helper_target(
        cc_library,
        name = "stamp_gate_linkstamp_cc_lib",
        linkstamp = select({
            "//rust/platform:linux": "stamp_gate_linkstamp.cc",
            "//conditions:default": None,
        }),
    )

    util.helper_target(
        write_file,
        name = "stamp_gate_generated_main_rs",
        out = "stamp_gate_generated_main.rs",
        content = [
            "fn main() {}",
            "",
        ],
        newline = "unix",
    )

    util.helper_target(
        cargo_build_script,
        name = "stamp_gate_build_script",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_plain_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        link_deps = [":stamp_gate_linkstamp_cc_lib"],
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_generated_root_binary",
        srcs = [":stamp_gate_generated_main_rs"],
        edition = "2018",
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_known_subst_tokens_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "EXEC": "$${exec_root}/foo",
            "MANIFEST": "$${cargo_manifest_dir}/qux",
            "OUT_BASE": "$${output_base}/bar",
            "OUT_DIR": "$${out_dir}/baz",
            "PLAIN": "hello",
            "PWD": "$${pwd}/dir",
        },
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_rustc_env_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "BUILD_COMMIT": "{STABLE_GIT_COMMIT}",
        },
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_rustc_env_dollar_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "USER_VAR": "$${BUILD_USER}",
        },
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_rustc_env_files_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env_files = [":stamp.env"],
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_cargo_build_script_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        deps = [":stamp_gate_build_script"],
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_explicit_1_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "BUILD_COMMIT": "{STABLE_GIT_COMMIT}",
        },
        stamp = 1,
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_token_with_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "COMBINED": "$${pwd}/{BUILD_USER}",
        },
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_empty_braces_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "EMPTY": "{}",
        },
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_non_placeholder_braces_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "REVERSED": "}reversed{",
            "UNCLOSED": "unclosed{brace",
        },
    )

    util.helper_target(
        rust_binary,
        name = "stamp_gate_nested_token_splice_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "SPLICED": "$${cargo_manifest_$${pwd}dir}",
        },
    )

    util.helper_target(
        rust_library,
        name = "stamp_gate_pipelined_plain_lib",
        srcs = ["stamp_gate_lib.rs"],
        edition = "2018",
        stamp = 1,
        target_compatible_with = _NO_WINDOWS,
    )

    util.helper_target(
        rust_library,
        name = "stamp_gate_pipelined_placeholder_lib",
        srcs = ["stamp_gate_lib.rs"],
        edition = "2018",
        rustc_env = {
            "BUILD_USER_VAL": "{BUILD_USER}",
        },
        stamp = 1,
        target_compatible_with = _NO_WINDOWS,
    )

    analysis_test(
        name = "plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test",
        impl = _plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test_impl,
        target = ":stamp_gate_plain_binary",
        attrs = {
            "expect_cpp_link": attr.bool(default = True),
            "expect_linkstamp_in_rustc_inputs": attr.bool(default = False),
            "_linux": attr.label(default = Label("@platforms//os:linux")),
        },
        config_settings = {
            "//command_line_option:stamp": True,
            # Needed when `bazel coverage` links `target` under `cc_common.link`.
            str(Label("//rust/settings:experimental_use_allocator_libraries_with_mangled_symbols")): True,
            str(Label("//rust/settings:experimental_use_cc_common_link")): True,
        },
    )

    analysis_test(
        name = "plain_binary_without_cc_common_link_omits_rustc_stamp_and_keeps_linkstamp_test",
        impl = _plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test_impl,
        target = ":stamp_gate_plain_binary",
        attrs = {
            "expect_cpp_link": attr.bool(default = False),
            "expect_linkstamp_in_rustc_inputs": attr.bool(default = False),
            "_linux": attr.label(default = Label("@platforms//os:linux")),
        },
        attr_values = {
            "expect_linkstamp_in_rustc_inputs": hasattr(cc_common, "register_linkstamp_compile_action"),
        },
        config_settings = {
            "//command_line_option:stamp": True,
            str(Label("//rust/settings:experimental_use_cc_common_link")): False,
        },
    )

    analysis_test(
        name = "generated_root_omits_rustc_stamp_test",
        impl = _generated_root_omits_rustc_stamp_test_impl,
        target = ":stamp_gate_generated_root_binary",
        config_settings = {
            "//command_line_option:stamp": True,
        },
    )

    stamp_config = {"//command_line_option:stamp": True}
    nostamp_config = {"//command_line_option:stamp": False}

    _rustc_action_stamp_test(
        name = "known_subst_tokens_omit_rustc_stamp_test",
        target = ":stamp_gate_known_subst_tokens_binary",
        config_settings = stamp_config,
        expected_env = {
            "EXEC": "${exec_root}/foo",
            "MANIFEST": "${cargo_manifest_dir}/qux",
            "OUT_BASE": "${output_base}/bar",
            "OUT_DIR": "${out_dir}/baz",
            "PLAIN": "hello",
            "PWD": "${pwd}/dir",
        },
        expected_stamp = False,
    )

    _rustc_action_stamp_test(
        name = "rustc_env_placeholder_retains_stamp_test",
        target = ":stamp_gate_rustc_env_placeholder_binary",
        config_settings = stamp_config,
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "rustc_env_dollar_placeholder_retains_stamp_test",
        target = ":stamp_gate_rustc_env_dollar_placeholder_binary",
        config_settings = stamp_config,
        expected_env = {
            "USER_VAR": "${BUILD_USER}",
        },
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "rustc_env_files_retains_stamp_test",
        target = ":stamp_gate_rustc_env_files_binary",
        config_settings = stamp_config,
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "cargo_build_script_retains_stamp_test",
        target = ":stamp_gate_cargo_build_script_binary",
        config_settings = stamp_config,
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "nostamp_disables_stamp_even_with_placeholder_test",
        target = ":stamp_gate_rustc_env_placeholder_binary",
        config_settings = nostamp_config,
        expected_stamp = False,
    )

    _rustc_action_stamp_test(
        name = "stamp_1_with_placeholder_under_nostamp_retains_stamp_test",
        target = ":stamp_gate_explicit_1_placeholder_binary",
        config_settings = nostamp_config,
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "action_env_placeholder_retains_stamp_test",
        target = ":stamp_gate_plain_binary",
        config_settings = {
            "//command_line_option:action_env": ["STAMP_VAR={BUILD_USER}"],
            "//command_line_option:stamp": True,
        },
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "token_with_placeholder_retains_stamp_test",
        target = ":stamp_gate_token_with_placeholder_binary",
        config_settings = stamp_config,
        expected_env = {
            "COMBINED": "${pwd}/{BUILD_USER}",
        },
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "empty_braces_retains_stamp_test",
        target = ":stamp_gate_empty_braces_binary",
        config_settings = stamp_config,
        expected_env = {
            "EMPTY": "{}",
        },
        expected_stamp = True,
    )

    _rustc_action_stamp_test(
        name = "non_placeholder_braces_omit_stamp_test",
        target = ":stamp_gate_non_placeholder_braces_binary",
        config_settings = stamp_config,
        expected_env = {
            "REVERSED": "}reversed{",
            "UNCLOSED": "unclosed{brace",
        },
        expected_stamp = False,
    )

    _rustc_action_stamp_test(
        name = "nested_token_splice_retains_stamp_test",
        target = ":stamp_gate_nested_token_splice_binary",
        config_settings = stamp_config,
        expected_env = {
            "SPLICED": "${cargo_manifest_${pwd}dir}",
        },
        expected_stamp = True,
    )

    _pipelined_stamp_test(
        name = "pipelined_plain_lib_omits_stamp_test",
        target = ":stamp_gate_pipelined_plain_lib",
        expected_stamp = False,
    )

    _pipelined_stamp_test(
        name = "pipelined_placeholder_lib_retains_stamp_test",
        target = ":stamp_gate_pipelined_placeholder_lib",
        expected_stamp = True,
    )

    return [
        ":plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test",
        ":plain_binary_without_cc_common_link_omits_rustc_stamp_and_keeps_linkstamp_test",
        ":generated_root_omits_rustc_stamp_test",
        ":known_subst_tokens_omit_rustc_stamp_test",
        ":rustc_env_placeholder_retains_stamp_test",
        ":rustc_env_dollar_placeholder_retains_stamp_test",
        ":rustc_env_files_retains_stamp_test",
        ":cargo_build_script_retains_stamp_test",
        ":nostamp_disables_stamp_even_with_placeholder_test",
        ":stamp_1_with_placeholder_under_nostamp_retains_stamp_test",
        ":action_env_placeholder_retains_stamp_test",
        ":token_with_placeholder_retains_stamp_test",
        ":empty_braces_retains_stamp_test",
        ":non_placeholder_braces_omit_stamp_test",
        ":nested_token_splice_retains_stamp_test",
        ":pipelined_plain_lib_omits_stamp_test",
        ":pipelined_placeholder_lib_retains_stamp_test",
    ]

def stamp_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    tests = (
        _build_flag_tests() +
        _stamp_attribute_tests() +
        _process_wrapper_tests() +
        _stamp_gate_tests()
    )

    native.test_suite(
        name = name,
        tests = tests,
    )
