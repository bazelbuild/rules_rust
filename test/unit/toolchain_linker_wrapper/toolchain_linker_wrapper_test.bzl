"""Analysis tests for `//rust/settings:toolchain_linker_wrapper`."""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_binary")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

_TOOLCHAIN_TYPE = str(Label("//rust:toolchain_type"))

_WRAPPER_SETTINGS = {
    # The mock linker cannot execute, so coverage must not build :bin or its exec tools.
    "//command_line_option:collect_code_coverage": False,
    str(Label("//rust/settings:toolchain_linker_wrapper")): str(Label(":mock_linker_file")),
}

# Without `--incompatible_exclude_starlark_flags_from_exec_config` every Starlark flag reaches the
# exec configuration, so the exec test would pass without `scope = "universal"`.
_EXEC_SCOPE_TESTABLE = (
    bazel_features.toolchains.has_default_test_toolchain_type and
    bazel_features.rules.label_build_setting_has_scope
)

_ToolchainLinkerInfo = provider(
    doc = "The `linker` of the Rust toolchain resolved for a target.",
    fields = {"linker": "File: `ToolchainInfo.linker`."},
)

def _toolchain_linker_impl(ctx):
    return [_ToolchainLinkerInfo(linker = ctx.toolchains[_TOOLCHAIN_TYPE].linker)]

_toolchain_linker = rule(
    implementation = _toolchain_linker_impl,
    doc = "Exposes the `linker` of the Rust toolchain resolved in this configuration.",
    toolchains = [_TOOLCHAIN_TYPE],
)

def _exec_toolchain_linker_impl(ctx):
    return [ctx.attr.toolchain_linker[_ToolchainLinkerInfo]]

# `config_settings` only reach `target_under_test`, so the exec dependency has to hang off the
# target under test rather than off the test rule itself.
_exec_toolchain_linker = rule(
    implementation = _exec_toolchain_linker_impl,
    doc = "Forwards the `linker` of the Rust toolchain resolved in the exec configuration.",
    attrs = {
        "toolchain_linker": attr.label(
            cfg = "exec",
            mandatory = True,
            providers = [_ToolchainLinkerInfo],
        ),
    },
)

def _is_mock_linker(file):
    return file != None and file.basename == "mock_linker"

def _wrapper_used_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(actions))
    action = actions[0]

    wrappers = [f for f in action.inputs.to_list() if _is_mock_linker(f)]
    asserts.equals(env, 1, len(wrappers), "The linker wrapper must be an input of the Rustc action")
    if wrappers:
        linker_args = [arg for arg in action.argv if arg.startswith("--codegen=linker=")]
        mapped_path = "bazel-out/cfg/bin/" + wrappers[0].short_path
        asserts.true(
            env,
            # `--experimental_output_paths=strip` maps the path.
            linker_args in [["--codegen=linker=" + path] for path in [wrappers[0].path, mapped_path]],
            "Expected {} as the only linker, got {}".format(wrappers[0].path, linker_args),
        )

        # The wrapper's name tells rustc nothing, so it gets the flavor of the wrapped `rust-lld`.
        flavors = [arg for arg in action.argv if arg.startswith("--codegen=linker-flavor=")]
        asserts.equals(env, 1, len(flavors), "Expected one linker flavor, got {}".format(flavors))
        if flavors:
            asserts.true(
                env,
                flavors[0].removeprefix("--codegen=linker-flavor=") in ("ld.lld", "ld64.lld", "lld-link"),
                "Expected an lld flavor, got " + flavors[0],
            )

        # rustc runs the wrapper, so it has to be built for the exec platform.
        asserts.true(env, "-exec" in wrappers[0].root.path, "Expected an exec-configured wrapper, got " + wrappers[0].path)

    return analysistest.end(env)

def _wrapper_unset_flavor_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(actions))
    flavors = [arg for arg in actions[0].argv if arg.startswith("--codegen=linker-flavor=")]
    asserts.equals(env, [], flavors)
    return analysistest.end(env)

def _wrapper_exec_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(
        env,
        _is_mock_linker(target[_ToolchainLinkerInfo].linker),
        "The linker wrapper must also apply to the exec configuration",
    )
    return analysistest.end(env)

def _wrapper_unset_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.false(env, _is_mock_linker(target[_ToolchainLinkerInfo].linker))
    return analysistest.end(env)

wrapper_used_test = analysistest.make(
    _wrapper_used_test_impl,
    config_settings = _WRAPPER_SETTINGS,
)

wrapper_exec_test = analysistest.make(
    _wrapper_exec_test_impl,
    config_settings = _WRAPPER_SETTINGS | ({
        "//command_line_option:incompatible_exclude_starlark_flags_from_exec_config": True,
    } if _EXEC_SCOPE_TESTABLE else {}),
)

wrapper_unset_test = analysistest.make(_wrapper_unset_test_impl)

def _wrapper_cc_preference_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "prefers the cc linker")
    return analysistest.end(env)

wrapper_cc_preference_test = analysistest.make(
    _wrapper_cc_preference_test_impl,
    expect_failure = True,
    config_settings = _WRAPPER_SETTINGS | {
        str(Label("//rust/settings:toolchain_linker_preference")): "cc",
    },
)

wrapper_unset_flavor_test = analysistest.make(
    _wrapper_unset_flavor_test_impl,
    config_settings = {"//command_line_option:collect_code_coverage": False},
)

def toolchain_linker_wrapper_test_suite(name):
    """Entry-point macro for `toolchain_linker_wrapper` tests.

    Args:
        name: test suite name
    """
    write_file(
        name = "mock_linker_file",
        out = "mock_linker",
        content = [],
        is_executable = True,
    )

    rust_binary(
        name = "bin",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual"],
    )

    _toolchain_linker(
        name = "toolchain_linker",
        tags = ["manual"],
    )

    _exec_toolchain_linker(
        name = "exec_toolchain_linker",
        toolchain_linker = ":toolchain_linker",
        tags = ["manual"],
    )

    wrapper_used_test(
        name = "wrapper_used_test",
        target_under_test = ":bin",
    )

    wrapper_exec_test(
        name = "wrapper_exec_test",
        target_under_test = ":exec_toolchain_linker",
        target_compatible_with = [] if _EXEC_SCOPE_TESTABLE else ["@platforms//:incompatible"],
    )

    wrapper_unset_test(
        name = "wrapper_unset_test",
        target_under_test = ":toolchain_linker",
    )

    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for tool in ["mock_rust_lld", "mock_rustc", "mock_rustdoc"]:
        write_file(name = tool, out = tool, content = [], is_executable = True)

    rust_toolchain(
        name = "cc_preference_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-linux-gnu",
        linker = ":mock_rust_lld",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "x86_64-unknown-linux-gnu",
        tags = ["manual"],
    )

    wrapper_cc_preference_test(
        name = "wrapper_cc_preference_test",
        target_under_test = ":cc_preference_toolchain",
    )

    wrapper_unset_flavor_test(
        name = "wrapper_unset_flavor_test",
        target_under_test = ":bin",
    )

    native.test_suite(
        name = name,
        tests = [
            ":wrapper_cc_preference_test",
            ":wrapper_exec_test",
            ":wrapper_unset_flavor_test",
            ":wrapper_unset_test",
            ":wrapper_used_test",
        ],
    )
