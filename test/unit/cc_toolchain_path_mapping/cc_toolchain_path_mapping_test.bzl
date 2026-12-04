"""Tests the C++ toolchain linker and link arguments of a Rustc action under path mapping."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "action_config", "env_entry", "env_set", "feature", "flag_group", "flag_set", "tool")
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//rust:defs.bzl", "rust_binary")
load("//test/unit:common.bzl", "assert_argv_contains")

def _cc_toolchain_config_impl(ctx):
    files = []
    linker_tool = tool(path = "/usr/bin/not-a-generated-linker")
    flags = ["-Wl,--as-needed"]
    env_sets = []
    if ctx.attr.generated_inputs:
        # The script path and the `LIB` directory are plain strings because
        # Bazel 7 does not expand `%{path:...}`. They need that form to be
        # path mapped.
        linker = ctx.actions.declare_file(ctx.label.name + "/linker")
        script = ctx.actions.declare_file(ctx.label.name + "/linker.ld")
        ctx.actions.write(linker, "", is_executable = True)
        ctx.actions.write(script, "SECTIONS {}")
        files = [linker, script]
        linker_tool = tool(tool = linker)
        flags = ["-Wl,-T," + script.path] + flags
        env_sets = [env_set(
            actions = [ACTION_NAMES.cpp_link_executable],
            env_entries = [env_entry(
                key = "LIB",
                value = script.dirname,
            )],
        )]

    return [
        DefaultInfo(files = depset(files)),
        cc_common.create_cc_toolchain_config_info(
            ctx = ctx,
            action_configs = [action_config(
                action_name = ACTION_NAMES.cpp_link_executable,
                enabled = True,
                tools = [linker_tool],
            )],
            features = [feature(
                name = "link_inputs",
                enabled = True,
                flag_sets = [flag_set(
                    actions = [ACTION_NAMES.cpp_link_executable],
                    flag_groups = [flag_group(flags = flags)],
                )],
                env_sets = env_sets,
            )],
            toolchain_identifier = "path-mapping-test-toolchain",
            host_system_name = "unknown",
            target_system_name = "unknown",
            target_cpu = "unknown",
            target_libc = "unknown",
            compiler = "unknown",
            abi_version = "unknown",
            abi_libc_version = "unknown",
        ),
    ]

_cc_toolchain_config = rule(
    implementation = _cc_toolchain_config_impl,
    attrs = {
        "generated_inputs": attr.bool(
            doc = "Whether the linker, a linker script and the `LIB` directory are generated files.",
        ),
    },
    provides = [CcToolchainConfigInfo],
)

def _extra_toolchain_transition_impl(_settings, attr):
    return {"//command_line_option:extra_toolchains": [attr.extra_toolchain]}

_extra_toolchain_transition = transition(
    implementation = _extra_toolchain_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:extra_toolchains"],
)

_RustcActionsInfo = provider(
    doc = "The actions of a `rust_binary` built with the test C++ toolchain.",
    fields = {"actions": "list[Action]: The actions of the target."},
)

def _subject_impl(ctx):
    return [
        _RustcActionsInfo(actions = ctx.attr.target[0].actions),
        # The binary can not be built with the test C++ toolchain, so keep
        # `bazel coverage` from collecting (and building) it through `target`.
        coverage_common.instrumented_files_info(ctx),
    ]

_subject = rule(
    implementation = _subject_impl,
    attrs = {
        "extra_toolchain": attr.string(),
        "target": attr.label(cfg = _extra_toolchain_transition),
    },
)

def _assert_generated_path(env, action, prefix, suffix, mapped):
    """Asserts that an argument names a generated file and whether it is path mapped."""
    paths = [
        arg[len(prefix):]
        for arg in action.argv
        if arg.startswith(prefix + "bazel-out/") and arg.endswith(suffix)
    ]
    asserts.equals(env, 1, len(paths), "Expected one `{}...{}` in {}".format(prefix, suffix, action.argv))
    for path in paths:
        asserts.equals(env, mapped, path.split("/")[1] == "cfg", path)

def _binary(ctx):
    """The suffixes of the path of `:binary`, which is `binary.exe` on Windows."""
    return (ctx.label.package + "/binary", ctx.label.package + "/binary.exe")

def _rustc_action(env):
    target = analysistest.target_under_test(env)
    return [action for action in target[_RustcActionsInfo].actions if action.mnemonic == "Rustc"][0]

def _generated_cc_linker_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env)

    # The generated paths the C++ toolchain adds are strings that Bazel does
    # not path map, so the action must not be mapped at all. This holds with
    # and without `--experimental_output_paths=strip` until Bazel includes
    # https://github.com/bazelbuild/bazel/pull/30789.
    package = ctx.label.package
    _assert_generated_path(env, action, "--emit=link=", _binary(ctx), False)
    _assert_generated_path(env, action, "--codegen=linker=", package + "/generated_cc_toolchain_config/linker", False)
    _assert_generated_path(env, action, "--codegen=link-arg=-Wl,-T,", package + "/generated_cc_toolchain_config/linker.ld", False)
    _assert_generated_path(env, action, "--codegen=link-arg=-LIBPATH:", package + "/generated_cc_toolchain_config", False)
    assert_argv_contains(env, action, "--codegen=link-arg=-Wl,--as-needed")
    return analysistest.end(env)

def _generated_cc_linker_mapped_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env)

    # `cc_common_supports_path_mapping` keeps the action mapped. Whether the
    # paths from the C++ toolchain are mapped too depends on Bazel, so only
    # the output is checked.
    _assert_generated_path(env, action, "--emit=link=", _binary(ctx), ctx.attr.strip)
    return analysistest.end(env)

def _source_cc_linker_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env)

    # Nothing from the C++ toolchain is generated, so the action stays mapped.
    _assert_generated_path(env, action, "--emit=link=", _binary(ctx), ctx.attr.strip)
    assert_argv_contains(env, action, "--codegen=linker=/usr/bin/not-a-generated-linker")
    assert_argv_contains(env, action, "--codegen=link-arg=-Wl,--as-needed")
    return analysistest.end(env)

def _rust_linker_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env)

    # `rust_toolchain.linker` is a generated `File`, which Bazel does map.
    _assert_generated_path(env, action, "--emit=link=", _binary(ctx), ctx.attr.strip)
    _assert_generated_path(env, action, "--codegen=linker=", "", ctx.attr.strip)
    return analysistest.end(env)

_generated_cc_linker_test = analysistest.make(
    _generated_cc_linker_test_impl,
    config_settings = {
        str(Label("//rust/settings:toolchain_linker_preference")): "cc",
    },
)

_generated_cc_linker_mapped_test = analysistest.make(
    _generated_cc_linker_mapped_test_impl,
    attrs = {"strip": attr.bool()},
    config_settings = {
        str(Label("//rust/settings:cc_common_supports_path_mapping")): True,
        str(Label("//rust/settings:toolchain_linker_preference")): "cc",
    },
)

_source_cc_linker_test = analysistest.make(
    _source_cc_linker_test_impl,
    attrs = {"strip": attr.bool()},
    config_settings = {
        str(Label("//rust/settings:toolchain_linker_preference")): "cc",
    },
)

_rust_linker_test = analysistest.make(
    _rust_linker_test_impl,
    attrs = {"strip": attr.bool()},
    config_settings = {
        str(Label("//rust/settings:toolchain_linker_preference")): "rust",
    },
)

def _cc_toolchain(name, generated_inputs):
    _cc_toolchain_config(
        name = name + "_config",
        generated_inputs = generated_inputs,
    )
    cc_toolchain(
        name = name + "_impl",
        all_files = name + "_config",
        compiler_files = name + "_config",
        dwp_files = name + "_config",
        linker_files = name + "_config",
        objcopy_files = name + "_config",
        strip_files = name + "_config",
        toolchain_config = name + "_config",
        toolchain_identifier = "path-mapping-test-toolchain",
    )
    native.toolchain(
        name = name,
        toolchain = name + "_impl",
        toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
    )

def cc_toolchain_path_mapping_test_suite(name):
    """Registers tests for which Rustc actions that link are path mapped.

    Args:
        name (str): The name of the test suite.
    """
    _cc_toolchain(
        name = "generated_cc_toolchain",
        generated_inputs = True,
    )
    _cc_toolchain(
        name = "source_cc_toolchain",
        generated_inputs = False,
    )
    rust_binary(
        name = "binary",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual", "nobuild"],
    )
    for toolchain in ["generated_cc_toolchain", "source_cc_toolchain"]:
        _subject(
            name = toolchain + "_subject",
            extra_toolchain = "//{}:{}".format(native.package_name(), toolchain),
            target = ":binary",
            tags = ["manual"],
        )
    native.config_setting(
        name = "strip_output_paths",
        values = {"experimental_output_paths": "strip"},
    )
    strip = select({
        ":strip_output_paths": True,
        "//conditions:default": False,
    })

    _generated_cc_linker_test(
        name = "generated_cc_linker_test",
        target_under_test = ":generated_cc_toolchain_subject",
    )
    _generated_cc_linker_mapped_test(
        name = "generated_cc_linker_mapped_test",
        strip = strip,
        target_under_test = ":generated_cc_toolchain_subject",
    )
    _source_cc_linker_test(
        name = "source_cc_linker_test",
        strip = strip,
        target_under_test = ":source_cc_toolchain_subject",
    )
    _rust_linker_test(
        name = "rust_linker_test",
        strip = strip,
        target_under_test = ":source_cc_toolchain_subject",
    )

    native.test_suite(
        name = name,
        tests = [
            ":generated_cc_linker_test",
            ":generated_cc_linker_mapped_test",
            ":source_cc_linker_test",
            ":rust_linker_test",
        ],
    )
