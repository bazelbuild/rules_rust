"""Starlark unit tests for the bootstrap process wrapper"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _rustc_action(target):
    return [action for action in target.actions if action.mnemonic == "Rustc"][0]

def _bootstrap_runs_rustc_directly_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(analysistest.target_under_test(env))

    executable = action.argv[0]
    asserts.true(
        env,
        executable.endswith(("/rustc", "/rustc.exe")),
        "Expected rustc to be run directly, got {}".format(executable),
    )

    # Nothing expands placeholders when rustc runs directly.
    for value in action.argv + action.env.values():
        asserts.false(env, "${" in value, "Unexpected placeholder in {}".format(value))

    asserts.true(env, "--cfg=bootstrap" in action.argv)

    return analysistest.end(env)

_bootstrap_runs_rustc_directly_test = analysistest.make(_bootstrap_runs_rustc_directly_test_impl)

def _bootstrap_ignores_cc_common_link_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    # A separate C++ link needs the Rust allocator libraries, and building
    # those needs the bootstrap process wrapper.
    mnemonics = [action.mnemonic for action in target.actions]
    asserts.true(env, "Rustc" in mnemonics, "Expected a Rustc action in {}".format(mnemonics))
    asserts.false(env, "CppLink" in mnemonics, "Unexpected C++ link in {}".format(mnemonics))

    return analysistest.end(env)

_bootstrap_ignores_cc_common_link_test = analysistest.make(
    _bootstrap_ignores_cc_common_link_test_impl,
    config_settings = {
        str(Label("//rust/settings:experimental_use_cc_common_link")): True,
    },
)

_ActionsInfo = provider(
    doc = "The actions of a target.",
    fields = {"actions": "list[Action]: The actions of the target."},
)

def _unbuilt_subject_impl(ctx):
    return [
        _ActionsInfo(actions = ctx.attr.target.actions),
        # The target can not be built in the configuration of the test, so
        # keep `bazel coverage` from collecting (and building) it through
        # `target`.
        coverage_common.instrumented_files_info(ctx),
    ]

_unbuilt_subject = rule(
    doc = "Exposes the actions of a target that is analyzed but never built.",
    implementation = _unbuilt_subject_impl,
    attrs = {
        "target": attr.label(
            mandatory = True,
        ),
    },
)

def _bootstrap_apple_env_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(analysistest.target_under_test(env)[_ActionsInfo])

    # Nothing can expand `${pwd}` in the environment. rustc ignores an
    # `SDKROOT` that is not absolute, so the linker gets the path instead.
    asserts.false(env, "SDKROOT" in action.env, "Unexpected SDKROOT in {}".format(action.env))
    link_args = [arg for arg in action.argv if arg.startswith("--codegen=link-arg=")]
    is_apple = any([arg.startswith("--target=") and "-apple-" in arg for arg in action.argv])
    if is_apple:
        asserts.equals(
            env,
            ["--codegen=link-arg=-isysroot", "--codegen=link-arg=some/sdk"],
            link_args[-2:],
        )
    else:
        asserts.false(env, "--codegen=link-arg=some/sdk" in link_args)

    # `xcrun` accepts a relative `DEVELOPER_DIR`.
    asserts.equals(env, "some/developer", action.env.get("DEVELOPER_DIR"))

    # Any other value is passed as it is.
    asserts.equals(env, "${pwd}/some/path", action.env.get("UNRELATED"))
    asserts.equals(env, "${output_base}/some/path", action.env.get("XCODE_UNRELATED"))

    return analysistest.end(env)

_bootstrap_apple_env_test = analysistest.make(
    _bootstrap_apple_env_test_impl,
    config_settings = {
        "//command_line_option:action_env": [
            "SDKROOT=${pwd}/some/sdk",
            "DEVELOPER_DIR=${pwd}/some/developer",
            "UNRELATED=${pwd}/some/path",
            "XCODE_UNRELATED=${output_base}/some/path",
        ],
    },
)

def _process_wrapper_uses_bootstrap_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(analysistest.target_under_test(env))

    executable = action.argv[0]
    asserts.true(
        env,
        executable.endswith(("/bootstrap_process_wrapper", "/bootstrap_process_wrapper.exe")),
        "Expected the bootstrap process wrapper to wrap rustc, got {}".format(executable),
    )

    return analysistest.end(env)

_process_wrapper_uses_bootstrap_test = analysistest.make(_process_wrapper_uses_bootstrap_test_impl)

def process_wrapper_bootstrap_test_suite(name, **kwargs):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
        **kwargs (dict): Additional keyword arguments.
    """

    _bootstrap_runs_rustc_directly_test(
        name = "bootstrap_runs_rustc_directly_test",
        target_under_test = Label("//util/process_wrapper:bootstrap_process_wrapper"),
    )

    _bootstrap_ignores_cc_common_link_test(
        name = "bootstrap_ignores_cc_common_link_test",
        target_under_test = Label("//util/process_wrapper:bootstrap_process_wrapper"),
    )

    # The SDK paths this test sets do not exist.
    _unbuilt_subject(
        name = "bootstrap_apple_env_subject",
        target = Label("//util/process_wrapper:bootstrap_process_wrapper"),
        tags = ["manual"],
    )
    _bootstrap_apple_env_test(
        name = "bootstrap_apple_env_test",
        target_under_test = ":bootstrap_apple_env_subject",
    )

    _process_wrapper_uses_bootstrap_test(
        name = "process_wrapper_uses_bootstrap_test",
        target_under_test = Label("//util/process_wrapper:process_wrapper"),
    )

    native.test_suite(
        name = name,
        tests = [
            ":bootstrap_apple_env_test",
            ":bootstrap_ignores_cc_common_link_test",
            ":bootstrap_runs_rustc_directly_test",
            ":process_wrapper_uses_bootstrap_test",
        ],
        **kwargs
    )
