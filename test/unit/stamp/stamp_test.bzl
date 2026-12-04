"""Unittest to verify workspace status stamping is applied to environment files"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:defs.bzl", "cc_library")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_common", "rust_library", "rust_test")
load(
    "//test/unit:common.bzl",
    "assert_action_mnemonic",
    "assert_argv_contains",
    "assert_argv_contains_not",
)

_STAMP_ATTR_VALUES = (0, 1, -1)
_BUILD_FLAG_VALUES = ("true", "false")

# TODO: Fix pipeline compilation on windows
# https://github.com/bazelbuild/rules_rust/issues/3383
_NO_WINDOWS = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

def _assert_stamped(env, action):
    assert_argv_contains(env, action, "--volatile-status-file")
    assert_argv_contains(env, action, "bazel-out/volatile-status.txt")

    assert_argv_contains(env, action, "--stable-status-file")
    assert_argv_contains(env, action, "bazel-out/stable-status.txt")

def _assert_not_stamped(env, action):
    assert_argv_contains_not(env, action, "--volatile-status-file")
    assert_argv_contains_not(env, action, "bazel-out/volatile-status.txt")

    assert_argv_contains_not(env, action, "--stable-status-file")
    assert_argv_contains_not(env, action, "bazel-out/stable-status.txt")

def _stamp_build_flag_test_impl(ctx, flag_value):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    action = target.actions[0]
    assert_action_mnemonic(env, action, "Rustc")

    is_test = target[rust_common.crate_info].is_test
    is_bin = target[rust_common.crate_info].type == "bin"

    # bazel build --stamp should lead to stamped rust binaries, but not
    # libraries and tests.
    if flag_value:
        if is_bin and not is_test:
            _assert_stamped(env, action)
        else:
            _assert_not_stamped(env, action)
    else:
        _assert_not_stamped(env, action)

    return analysistest.end(env)

def _stamp_build_flag_is_true_impl(ctx):
    return _stamp_build_flag_test_impl(ctx, True)

def _stamp_build_flag_is_false_impl(ctx):
    return _stamp_build_flag_test_impl(ctx, False)

stamp_build_flag_is_true_test = analysistest.make(
    _stamp_build_flag_is_true_impl,
    config_settings = {
        "//command_line_option:stamp": True,
    },
)

stamp_build_flag_is_false_test = analysistest.make(
    _stamp_build_flag_is_false_impl,
    config_settings = {
        "//command_line_option:stamp": False,
    },
)

def _build_flag_tests():
    tests = []
    for stamp_value in _BUILD_FLAG_VALUES:
        if stamp_value == "true":
            name = "default_with_build_flag_on"
            features = ["always_stamp"]
            build_flag_stamp_test = stamp_build_flag_is_true_test
        else:
            name = "default_with_build_flag_off"
            features = ["never_stamp"]
            build_flag_stamp_test = stamp_build_flag_is_false_test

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
            deps = ["{}_lib".format(name)],
            rustc_env_files = ["stamp.env"],
            crate_features = features,
        )

        rust_test(
            name = "{}_test".format(name),
            crate = "{}_lib".format(name),
            edition = "2018",
            rustc_env_files = ["stamp.env"],
            # Building with --stamp should not affect tests
            crate_features = ["never_stamp"],
        )

        build_flag_stamp_test(
            name = "lib_{}_test".format(name),
            target_under_test = "{}_lib".format(name),
        )
        build_flag_stamp_test(
            name = "bin_{}_test".format(name),
            target_under_test = "{}_bin".format(name),
        )

        build_flag_stamp_test(
            name = "test_{}_test".format(name),
            target_under_test = "{}_test".format(name),
        )

        tests.extend([
            "lib_{}_test".format(name),
            "bin_{}_test".format(name),
            "test_{}_test".format(name),
        ])
    return tests

def _attribute_stamp_test_impl(ctx, attribute_value, build_flag_value):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    action = target.actions[0]
    assert_action_mnemonic(env, action, "Rustc")

    if attribute_value == 1:
        _assert_stamped(env, action)
    elif attribute_value == 0:
        _assert_not_stamped(env, action)
    elif build_flag_value:
        _assert_stamped(env, action)
    else:
        _assert_not_stamped(env, action)

    return analysistest.end(env)

def _always_stamp_build_flag_is_true_test_impl(ctx):
    return _attribute_stamp_test_impl(ctx, attribute_value = 1, build_flag_value = True)

def _always_stamp_build_flag_is_false_test_impl(ctx):
    return _attribute_stamp_test_impl(ctx, attribute_value = 1, build_flag_value = False)

def _never_stamp_build_flag_is_true_test_impl(ctx):
    return _attribute_stamp_test_impl(ctx, attribute_value = 0, build_flag_value = True)

def _never_stamp_build_flag_is_false_test_impl(ctx):
    return _attribute_stamp_test_impl(ctx, attribute_value = 0, build_flag_value = False)

def _consult_build_flag_value_is_true_test_impl(ctx):
    return _attribute_stamp_test_impl(ctx, attribute_value = -1, build_flag_value = True)

def _consult_build_flag_value_is_false_test_impl(ctx):
    return _attribute_stamp_test_impl(ctx, attribute_value = -1, build_flag_value = False)

always_stamp_test_build_flag_is_true_test = analysistest.make(
    _always_stamp_build_flag_is_true_test_impl,
    config_settings = {
        "//command_line_option:stamp": True,
    },
)

always_stamp_test_build_flag_is_false_test = analysistest.make(
    _always_stamp_build_flag_is_false_test_impl,
    config_settings = {
        "//command_line_option:stamp": False,
    },
)

never_stamp_test_build_flag_is_true_test = analysistest.make(
    _never_stamp_build_flag_is_true_test_impl,
    config_settings = {
        "//command_line_option:stamp": True,
    },
)

never_stamp_test_build_flag_is_false_test = analysistest.make(
    _never_stamp_build_flag_is_false_test_impl,
    config_settings = {
        "//command_line_option:stamp": False,
    },
)

consult_build_flag_value_is_true_test = analysistest.make(
    _consult_build_flag_value_is_true_test_impl,
    config_settings = {
        "//command_line_option:stamp": True,
    },
)

consult_build_flag_value_is_false_test = analysistest.make(
    _consult_build_flag_value_is_false_test_impl,
    config_settings = {
        "//command_line_option:stamp": False,
    },
)

def _stamp_attribute_tests():
    tests = []

    for stamp_value in _STAMP_ATTR_VALUES:
        for flag_value in _BUILD_FLAG_VALUES:
            if stamp_value == 1:
                name = "always_stamp_build_flag_{}".format(flag_value)
                features = ["always_stamp_build_flag_{}".format(flag_value)]
                stamp_attr_test = always_stamp_test_build_flag_is_true_test if flag_value == "true" else always_stamp_test_build_flag_is_false_test
            elif stamp_value == 0:
                name = "never_stamp_build_flag_{}".format(flag_value)
                features = ["never_stamp_build_flag_{}".format(flag_value)]
                stamp_attr_test = never_stamp_test_build_flag_is_true_test if flag_value == "true" else never_stamp_test_build_flag_is_false_test
            else:
                name = "consult_cmdline_value_is_{}".format(flag_value)
                features = ["consult_cmdline_value_is_{}".format(flag_value)]
                stamp_attr_test = consult_build_flag_value_is_true_test if flag_value == "true" else consult_build_flag_value_is_false_test

            rust_library(
                name = "{}_lib".format(name),
                srcs = ["stamp.rs"],
                edition = "2018",
                rustc_env_files = [":stamp.env"],
                stamp = stamp_value,
                crate_features = features,
            )

            rust_test(
                name = "{}_unit_test".format(name),
                crate = ":{}_lib".format(name),
                edition = "2018",
                rustc_env_files = [":stamp.env"],
                stamp = stamp_value,
                crate_features = features,
                # We disable this test so that it doesn't try to run with bazel test //test/...
                # The reason for this is because then it is sensitive to the --stamp value which
                # we override in the unit test implementation.
                tags = ["manual"],
            )

            rust_binary(
                name = "{}_bin".format(name),
                srcs = ["stamp_main.rs"],
                edition = "2018",
                deps = [":{}_lib".format(name)],
                rustc_env_files = [":stamp.env"],
                stamp = stamp_value,
                crate_features = features,
            )

            stamp_attr_test(
                name = "lib_{}_test".format(name),
                target_under_test = "{}_lib".format(name),
            )
            stamp_attr_test(
                name = "bin_{}_test".format(name),
                target_under_test = "{}_bin".format(name),
            )

            stamp_attr_test(
                name = "test_{}_test".format(name),
                target_under_test = "{}_unit_test".format(name),
            )

            tests.extend([
                "lib_{}_test".format(name),
                "bin_{}_test".format(name),
                "test_{}_test".format(name),
            ])
    return tests

def _process_wrapper_with_stamp_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    action = target.actions[0]
    assert_action_mnemonic(env, action, "Rustc")

    _assert_not_stamped(env, action)

    return analysistest.end(env)

process_wrapper_with_stamp_test = analysistest.make(
    _process_wrapper_with_stamp_test_impl,
    config_settings = {
        "//command_line_option:stamp": True,
    },
)

def _process_wrapper_tests():
    process_wrapper_with_stamp_test(
        name = "test_process_wrapper_with_stamp_test",
        target_under_test = "//util/process_wrapper:process_wrapper",
    )

    return ["test_process_wrapper_with_stamp_test"]

def _is_running_on_linux(ctx):
    return ctx.target_platform_has_constraint(ctx.attr._linux[platform_common.ConstraintValueInfo])

def _extract_unique_action(env, actions, mnemonic):
    matching = [a for a in actions if a.mnemonic == mnemonic]
    asserts.equals(
        env,
        1,
        len(matching),
        "Expected exactly 1 %s action, found %d" % (mnemonic, len(matching)),
    )
    return matching[0]

def _assert_action_stamp(env, ctx, action, expected):
    input_basenames = [f.basename for f in action.inputs.to_list()]
    assert_fn = asserts.true if expected else asserts.false
    verb = "Expected" if expected else "Expected no"

    for status_basename in (ctx.version_file.basename, ctx.info_file.basename):
        assert_fn(
            env,
            status_basename in input_basenames,
            "%s %s in %s inputs" % (verb, status_basename, action.mnemonic),
        )
    for flag in ("--volatile-status-file", "--stable-status-file"):
        assert_fn(
            env,
            flag in action.argv,
            "%s %s in %s argv" % (verb, flag, action.mnemonic),
        )

def _plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    rustc_action = _extract_unique_action(env, actions, "Rustc")

    cpp_link_actions = [a for a in actions if a.mnemonic == "CppLink"]
    expected_cpp_link_count = 1 if ctx.attr.expect_cpp_link else 0
    asserts.equals(
        env,
        expected_cpp_link_count,
        len(cpp_link_actions),
        "Expected %d CppLink action(s), found %d" % (expected_cpp_link_count, len(cpp_link_actions)),
    )

    # Verify CARGO_MANIFEST_DIR uses ${pwd}/... and does not trigger stamping.
    manifest_dir = rustc_action.env.get("CARGO_MANIFEST_DIR", "")
    asserts.true(
        env,
        manifest_dir.startswith("${pwd}/"),
        "Expected CARGO_MANIFEST_DIR to start with '${pwd}/', got: %s" % manifest_dir,
    )
    _assert_action_stamp(env, ctx, rustc_action, expected = False)

    # Native linkstamps are only supported on Linux.
    if _is_running_on_linux(ctx) and (ctx.attr.expect_cpp_link or ctx.attr.expect_linkstamp_in_rustc_inputs):
        linkstamp_actions = [a for a in actions if a.mnemonic == "CppLinkstampCompile"]
        asserts.true(
            env,
            len(linkstamp_actions) >= 1,
            "Expected at least 1 CppLinkstampCompile action on stamped rust_binary",
        )
        if linkstamp_actions:
            linkstamp_out = linkstamp_actions[0].outputs.to_list()[0]
            if ctx.attr.expect_cpp_link and cpp_link_actions:
                asserts.true(
                    env,
                    linkstamp_out in cpp_link_actions[0].inputs.to_list(),
                    "Expected linkstamp output %s in CppLink inputs" % linkstamp_out,
                )
            elif ctx.attr.expect_linkstamp_in_rustc_inputs:
                asserts.true(
                    env,
                    linkstamp_out in rustc_action.inputs.to_list(),
                    "Expected linkstamp output %s in Rustc inputs" % linkstamp_out,
                )

    return analysistest.end(env)

_plain_binary_cc_common_link_omits_rustc_stamp_and_keeps_linkstamp_test = analysistest.make(
    _plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test_impl,
    attrs = {
        "expect_cpp_link": attr.bool(default = True),
        "expect_linkstamp_in_rustc_inputs": attr.bool(default = False),
        "_linux": attr.label(default = Label("@platforms//os:linux")),
    },
    config_settings = {
        "//command_line_option:stamp": True,
        # Needed when `bazel coverage` links `target_under_test` under `cc_common.link`.
        str(Label("//rust/settings:experimental_use_allocator_libraries_with_mangled_symbols")): True,
        str(Label("//rust/settings:experimental_use_cc_common_link")): True,
    },
)

_plain_binary_rustc_link_omits_rustc_stamp_and_keeps_linkstamp_test = analysistest.make(
    _plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test_impl,
    attrs = {
        "expect_cpp_link": attr.bool(default = False),
        "expect_linkstamp_in_rustc_inputs": attr.bool(default = False),
        "_linux": attr.label(default = Label("@platforms//os:linux")),
    },
    config_settings = {
        "//command_line_option:stamp": True,
        str(Label("//rust/settings:experimental_use_cc_common_link")): False,
    },
)

def _generated_root_omits_rustc_stamp_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    rustc_action = _extract_unique_action(env, actions, "Rustc")

    manifest_dir = rustc_action.env.get("CARGO_MANIFEST_DIR", "")
    asserts.equals(
        env,
        "${pwd}/${cargo_manifest_dir}",
        manifest_dir,
        "Expected generated crate root CARGO_MANIFEST_DIR to equal '${pwd}/${cargo_manifest_dir}', got: %s" % manifest_dir,
    )
    _assert_action_stamp(env, ctx, rustc_action, expected = False)

    return analysistest.end(env)

_generated_root_omits_rustc_stamp_test = analysistest.make(
    _generated_root_omits_rustc_stamp_test_impl,
    config_settings = {
        "//command_line_option:stamp": True,
    },
)

def _rustc_action_stamp_with_env_check_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    rustc_action = _extract_unique_action(env, actions, "Rustc")
    for key, expected_val in ctx.attr.expected_env.items():
        asserts.equals(
            env,
            expected_val,
            rustc_action.env.get(key, ""),
            "Expected env[%s] to equal '%s'" % (key, expected_val),
        )
    _assert_action_stamp(env, ctx, rustc_action, expected = ctx.attr.expected_stamp)
    return analysistest.end(env)

_rustc_action_stamp_under_stamp_test = analysistest.make(
    _rustc_action_stamp_with_env_check_test_impl,
    attrs = {
        "expected_env": attr.string_dict(default = {}),
        "expected_stamp": attr.bool(mandatory = True),
    },
    config_settings = {
        "//command_line_option:stamp": True,
    },
)

_rustc_action_stamp_under_nostamp_test = analysistest.make(
    _rustc_action_stamp_with_env_check_test_impl,
    attrs = {
        "expected_env": attr.string_dict(default = {}),
        "expected_stamp": attr.bool(mandatory = True),
    },
    config_settings = {
        "//command_line_option:stamp": False,
    },
)

_action_env_placeholder_has_stamp_test = analysistest.make(
    _rustc_action_stamp_with_env_check_test_impl,
    attrs = {
        "expected_env": attr.string_dict(default = {}),
        "expected_stamp": attr.bool(default = True),
    },
    config_settings = {
        "//command_line_option:action_env": ["STAMP_VAR={BUILD_USER}"],
        "//command_line_option:stamp": True,
    },
)

def _pipelined_stamp_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    _assert_action_stamp(env, ctx, _extract_unique_action(env, actions, "Rustc"), expected = ctx.attr.expected_stamp)
    _assert_action_stamp(env, ctx, _extract_unique_action(env, actions, "RustcMetadata"), expected = ctx.attr.expected_stamp)
    return analysistest.end(env)

_pipelined_stamp_test = analysistest.make(
    _pipelined_stamp_test_impl,
    attrs = {
        "expected_stamp": attr.bool(mandatory = True),
    },
    config_settings = {
        str(Label("//rust/settings:pipelined_compilation")): True,
    },
)

def _stamp_gate_tests():
    # Native linkstamps are only supported by the builtin Linux C++ toolchain.
    cc_library(
        name = "stamp_gate_linkstamp_cc_lib",
        linkstamp = select({
            "//rust/platform:linux": "stamp_gate_linkstamp.cc",
            "//conditions:default": None,
        }),
        tags = ["manual"],
    )

    write_file(
        name = "stamp_gate_generated_main_rs",
        out = "stamp_gate_generated_main.rs",
        content = [
            "fn main() {}",
            "",
        ],
        newline = "unix",
        tags = ["manual"],
    )

    cargo_build_script(
        name = "stamp_gate_build_script",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_plain_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        link_deps = [":stamp_gate_linkstamp_cc_lib"],
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_generated_root_binary",
        srcs = [":stamp_gate_generated_main_rs"],
        edition = "2018",
        tags = ["manual"],
    )

    rust_binary(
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
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_rustc_env_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "BUILD_COMMIT": "{STABLE_GIT_COMMIT}",
        },
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_rustc_env_dollar_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "USER_VAR": "$${BUILD_USER}",
        },
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_rustc_env_files_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env_files = [":stamp.env"],
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_cargo_build_script_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        deps = [":stamp_gate_build_script"],
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_explicit_1_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "BUILD_COMMIT": "{STABLE_GIT_COMMIT}",
        },
        stamp = 1,
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_token_with_placeholder_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "COMBINED": "$${pwd}/{BUILD_USER}",
        },
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_empty_braces_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "EMPTY": "{}",
        },
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_non_placeholder_braces_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "REVERSED": "}reversed{",
            "UNCLOSED": "unclosed{brace",
        },
        tags = ["manual"],
    )

    rust_binary(
        name = "stamp_gate_nested_token_splice_binary",
        srcs = ["stamp_gate_main.rs"],
        edition = "2018",
        rustc_env = {
            "SPLICED": "$${cargo_manifest_$${pwd}dir}",
        },
        tags = ["manual"],
    )

    rust_library(
        name = "stamp_gate_pipelined_plain_lib",
        srcs = ["stamp_gate_lib.rs"],
        edition = "2018",
        stamp = 1,
        tags = ["manual"],
    )

    rust_library(
        name = "stamp_gate_pipelined_placeholder_lib",
        srcs = ["stamp_gate_lib.rs"],
        edition = "2018",
        rustc_env = {
            "BUILD_USER_VAL": "{BUILD_USER}",
        },
        stamp = 1,
        tags = ["manual"],
    )

    _plain_binary_cc_common_link_omits_rustc_stamp_and_keeps_linkstamp_test(
        name = "plain_binary_omits_rustc_stamp_and_keeps_linkstamp_test",
        target_under_test = ":stamp_gate_plain_binary",
    )

    _plain_binary_rustc_link_omits_rustc_stamp_and_keeps_linkstamp_test(
        name = "plain_binary_without_cc_common_link_omits_rustc_stamp_and_keeps_linkstamp_test",
        expect_linkstamp_in_rustc_inputs = hasattr(cc_common, "register_linkstamp_compile_action"),
        target_under_test = ":stamp_gate_plain_binary",
    )

    _generated_root_omits_rustc_stamp_test(
        name = "generated_root_omits_rustc_stamp_test",
        target_under_test = ":stamp_gate_generated_root_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "known_subst_tokens_omit_rustc_stamp_test",
        expected_env = {
            "EXEC": "${exec_root}/foo",
            "MANIFEST": "${cargo_manifest_dir}/qux",
            "OUT_BASE": "${output_base}/bar",
            "OUT_DIR": "${out_dir}/baz",
            "PLAIN": "hello",
            "PWD": "${pwd}/dir",
        },
        expected_stamp = False,
        target_under_test = ":stamp_gate_known_subst_tokens_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "rustc_env_placeholder_retains_stamp_test",
        expected_stamp = True,
        target_under_test = ":stamp_gate_rustc_env_placeholder_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "rustc_env_dollar_placeholder_retains_stamp_test",
        expected_env = {
            "USER_VAR": "${BUILD_USER}",
        },
        expected_stamp = True,
        target_under_test = ":stamp_gate_rustc_env_dollar_placeholder_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "rustc_env_files_retains_stamp_test",
        expected_stamp = True,
        target_under_test = ":stamp_gate_rustc_env_files_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "cargo_build_script_retains_stamp_test",
        expected_stamp = True,
        target_under_test = ":stamp_gate_cargo_build_script_binary",
    )

    _rustc_action_stamp_under_nostamp_test(
        name = "nostamp_disables_stamp_even_with_placeholder_test",
        expected_stamp = False,
        target_under_test = ":stamp_gate_rustc_env_placeholder_binary",
    )

    _rustc_action_stamp_under_nostamp_test(
        name = "stamp_1_with_placeholder_under_nostamp_retains_stamp_test",
        expected_stamp = True,
        target_under_test = ":stamp_gate_explicit_1_placeholder_binary",
    )

    _action_env_placeholder_has_stamp_test(
        name = "action_env_placeholder_retains_stamp_test",
        target_under_test = ":stamp_gate_plain_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "token_with_placeholder_retains_stamp_test",
        expected_env = {
            "COMBINED": "${pwd}/{BUILD_USER}",
        },
        expected_stamp = True,
        target_under_test = ":stamp_gate_token_with_placeholder_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "empty_braces_retains_stamp_test",
        expected_env = {
            "EMPTY": "{}",
        },
        expected_stamp = True,
        target_under_test = ":stamp_gate_empty_braces_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "non_placeholder_braces_omit_stamp_test",
        expected_env = {
            "REVERSED": "}reversed{",
            "UNCLOSED": "unclosed{brace",
        },
        expected_stamp = False,
        target_under_test = ":stamp_gate_non_placeholder_braces_binary",
    )

    _rustc_action_stamp_under_stamp_test(
        name = "nested_token_splice_retains_stamp_test",
        expected_env = {
            "SPLICED": "${cargo_manifest_${pwd}dir}",
        },
        expected_stamp = True,
        target_under_test = ":stamp_gate_nested_token_splice_binary",
    )

    _pipelined_stamp_test(
        name = "pipelined_plain_lib_omits_stamp_test",
        expected_stamp = False,
        target_compatible_with = _NO_WINDOWS,
        target_under_test = ":stamp_gate_pipelined_plain_lib",
    )

    _pipelined_stamp_test(
        name = "pipelined_placeholder_lib_retains_stamp_test",
        expected_stamp = True,
        target_compatible_with = _NO_WINDOWS,
        target_under_test = ":stamp_gate_pipelined_placeholder_lib",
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
