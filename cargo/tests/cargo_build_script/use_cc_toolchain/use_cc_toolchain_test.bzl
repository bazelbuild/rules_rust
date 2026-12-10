"""Analysis tests for the `use_cc_toolchain` attribute of `cargo_build_script`.

Only the disabled paths are exercised; the enabled paths are already covered by
the pre-existing `cc_args_and_env` suite.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//cargo:defs.bzl", "cargo_build_script", "cargo_toolchain")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

_USE_CC_TOOLCHAIN_FLAG = str(Label("//cargo/settings:use_cc_toolchain"))

def _find_cargo_action(actions):
    """Return the `CargoBuildScriptRun` action from a target's action list.

    Args:
        actions (list[Action]): The actions registered by the target under test.

    Returns:
        Action: The `CargoBuildScriptRun` action. Fails if none is present.
    """
    for action in actions:
        if action.mnemonic == "CargoBuildScriptRun":
            return action
    fail("Could not find CargoBuildScriptRun action")

def _assert_cc_toolchain_absent_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)
    for var in ("CC", "CXX", "AR"):
        value = cargo_action.env.get(var)
        asserts.true(
            env,
            value != None,
            "expected env var {} to be set, but it was missing".format(var),
        )
        asserts.true(
            env,
            "no_" + var.lower() in value,
            "expected env var {} to point at the fallback tool, got: {}".format(var, value),
        )
    return analysistest.end(env)

_cc_toolchain_absent_with_flag_disabled_test = analysistest.make(
    impl = _assert_cc_toolchain_absent_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: False},
)

_cc_toolchain_absent_with_flag_enabled_test = analysistest.make(
    impl = _assert_cc_toolchain_absent_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: True},
)

_TOOLCHAIN_VERSION = "1.87.0"

_LINKERLESS_TOOLCHAINS = [
    str(Label(":linkerless_rust")),
    str(Label(":linkerless_cargo")),
]

_LINKERLESS_PLATFORM = str(Label(":linkerless_platform"))

def _linkerless_toolchains(name = "linkerless"):
    """Declares a `rust_toolchain` without a `linker` and a matching `cargo_toolchain`.

    The toolchains are only ever used for analysis, so empty executables and an
    arbitrary file standing in for the standard library are sufficient. Both
    are only compatible with a synthetic target platform, so the exec
    configuration (which builds the script itself) keeps the real toolchains.

    Args:
        name (str): The prefix of the declared targets.
    """
    native.constraint_setting(
        name = name + "_os",
    )

    native.constraint_value(
        name = name + "_os_value",
        constraint_setting = name + "_os",
    )

    native.platform(
        name = name + "_platform",
        constraint_values = [name + "_os_value"],
    )

    write_file(
        name = name + "_mock_tool",
        out = name + "/mock_tool.exe",
        content = [],
        is_executable = True,
    )

    rust_stdlib_filegroup(
        name = name + "_std_libs",
        srcs = [name + "_mock_tool"],
    )

    rust_toolchain(
        name = name + "_rust_toolchain",
        # The default allocator library needs a `cc_toolchain`, and none
        # targets the synthetic platform.
        allocator_library = "//rust/private/cc:empty",
        binary_ext = "",
        default_edition = "2021",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-linux-gnu",
        rust_doc = name + "_mock_tool",
        rust_std = name + "_std_libs",
        rustc = name + "_mock_tool",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "x86_64-unknown-linux-gnu",
        version = _TOOLCHAIN_VERSION,
    )

    native.toolchain(
        name = name + "_rust",
        target_compatible_with = [name + "_os_value"],
        toolchain = name + "_rust_toolchain",
        toolchain_type = "//rust:toolchain_type",
    )

    cargo_toolchain(
        name = name + "_cargo_toolchain",
        cargo = name + "_mock_tool",
        version = _TOOLCHAIN_VERSION,
    )

    native.toolchain(
        name = name + "_cargo",
        target_compatible_with = [name + "_os_value"],
        toolchain = name + "_cargo_toolchain",
        toolchain_type = "//cargo:toolchain_type",
    )

def _assert_linker_fallback_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)
    value = cargo_action.env.get("LD")
    asserts.true(
        env,
        value != None and "no_ld" in value,
        "expected env var LD to point at the fallback tool, got: {}".format(value),
    )
    return analysistest.end(env)

_linker_fallback_test = analysistest.make(
    impl = _assert_linker_fallback_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": _LINKERLESS_TOOLCHAINS,
        "//command_line_option:platforms": _LINKERLESS_PLATFORM,
    },
)

def use_cc_toolchain_test_suite(name):
    """Instantiates analysis tests covering `cargo_build_script.use_cc_toolchain`.

    Args:
        name (str): The name of the test suite.
    """
    cargo_build_script(
        name = "build_script_default",
        edition = "2018",
        srcs = ["build.rs"],
        tags = ["manual"],
    )

    cargo_build_script(
        name = "build_script_disabled",
        edition = "2018",
        srcs = ["build.rs"],
        use_cc_toolchain = False,
        tags = ["manual"],
    )

    # Attribute unset (`-1`) + flag flipped off => no toolchain.
    _cc_toolchain_absent_with_flag_disabled_test(
        name = "default_attr_follows_disabled_flag_test",
        target_under_test = ":build_script_default",
    )

    # Attribute explicitly disabled (`0`) wins over either flag value.
    _cc_toolchain_absent_with_flag_disabled_test(
        name = "disabled_attr_matches_disabled_flag_test",
        target_under_test = ":build_script_disabled",
    )
    _cc_toolchain_absent_with_flag_enabled_test(
        name = "disabled_attr_overrides_enabled_flag_test",
        target_under_test = ":build_script_disabled",
    )

    # Without a cc_toolchain the linker comes from the `rust_toolchain`, and
    # one which has none leaves the build script with a fallback tool.
    _linkerless_toolchains()
    _linker_fallback_test(
        name = "disabled_attr_without_a_rust_linker_test",
        target_under_test = ":build_script_disabled",
    )

    native.test_suite(
        name = name,
        tests = [
            ":disabled_attr_without_a_rust_linker_test",
            ":default_attr_follows_disabled_flag_test",
            ":disabled_attr_matches_disabled_flag_test",
            ":disabled_attr_overrides_enabled_flag_test",
        ],
    )
