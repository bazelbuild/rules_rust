"""Analysis tests for `rust_toolchain.use_default_shell_env`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_library")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

_SENTINEL = "RULES_RUST_USE_DEFAULT_SHELL_ENV_TEST"

def _rustc_action(env):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(actions))
    return actions[0]

def _action_env_test_impl(ctx):
    env = analysistest.begin(ctx)
    action_env = _rustc_action(env).env

    if ctx.attr.expect_sentinel:
        asserts.equals(env, "1", action_env.get(_SENTINEL))
    else:
        asserts.false(env, _SENTINEL in action_env, "Unexpected {} in {}".format(_SENTINEL, action_env))

    return analysistest.end(env)

def _action_env_test(platform):
    return analysistest.make(
        _action_env_test_impl,
        attrs = {
            "expect_sentinel": attr.bool(mandatory = True),
        },
        config_settings = {
            "//command_line_option:action_env": ["{}=1".format(_SENTINEL)],
            # The mock toolchains cannot execute, so coverage must not build the targets.
            "//command_line_option:collect_code_coverage": False,
            "//command_line_option:extra_toolchains": [
                str(Label(":default_env_toolchain")),
                str(Label(":no_default_env_toolchain")),
            ],
            "//command_line_option:platforms": str(Label(platform)),
        },
    )

_default_env_test = _action_env_test(":default_env")
_no_default_env_test = _action_env_test(":no_default_env")

def _mock_toolchain(name, *, constraint, **kwargs):
    rust_toolchain(
        name = name + "_impl",
        allocator_library = "//rust/private/cc:empty",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-linux-gnu",
        global_allocator_library = "//rust/private/cc:empty",
        linker = ":mock_linker",
        linker_type = "direct",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "x86_64-unknown-linux-gnu",
        **kwargs
    )
    native.toolchain(
        name = name,
        target_compatible_with = [constraint],
        toolchain = name + "_impl",
        toolchain_type = "@rules_rust//rust:toolchain",
    )

def use_default_shell_env_test_suite(name):
    """Entry-point macro for the `use_default_shell_env` tests.

    Args:
        name: test suite name
    """

    # Each platform is matched by exactly one mock toolchain through a
    # constraint no other toolchain knows.
    native.constraint_setting(name = "mock")
    for platform in ["default_env", "no_default_env"]:
        native.constraint_value(name = platform + "_mock", constraint_setting = ":mock")
        native.platform(name = platform, constraint_values = [":{}_mock".format(platform)])

    _mock_toolchain(
        name = "default_env_toolchain",
        constraint = ":default_env_mock",
    )
    _mock_toolchain(
        name = "no_default_env_toolchain",
        constraint = ":no_default_env_mock",
        use_default_shell_env = False,
    )

    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for tool in ["mock_linker", "mock_rustc", "mock_rustdoc"]:
        write_file(name = tool, out = tool + ".exe", content = [], is_executable = True)

    rust_library(
        name = "lib",
        srcs = ["lib.rs"],
        edition = "2021",
        tags = ["manual"],
    )

    _default_env_test(
        name = "default_env_test",
        expect_sentinel = True,
        target_under_test = ":lib",
    )
    _no_default_env_test(
        name = "no_default_env_test",
        expect_sentinel = False,
        target_under_test = ":lib",
    )

    native.test_suite(
        name = name,
        tests = [
            ":default_env_test",
            ":no_default_env_test",
        ],
    )
