"""Analysis tests for the `use_cc_toolchain` attribute of `cargo_build_script`.

The disabled paths check that no cc toolchain is used. The enabled path checks
that the target toolchain is exposed to cc-rs as `TARGET_*`. `HOST_*` is
covered by the `cross_cc_toolchain` suite.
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

def _linkerless_toolchains(name = "linkerless"):
    """Declares a `rust_toolchain` without a `linker` and a matching `cargo_toolchain`.

    The toolchains are only ever used for analysis, so empty executables and an
    arbitrary file standing in for the standard library are sufficient.

    Args:
        name (str): The prefix of the declared targets.
    """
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
    },
)

def _assert_host_and_target_tools_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)
    for var in ("CC", "CXX", "AR"):
        # The runner drops a libtool `AR`, so no `TARGET_AR` is set for it.
        expect_set = not (var == "AR" and "libtool" in cargo_action.env.get("AR", ""))
        asserts.equals(
            env,
            expect_set,
            cargo_action.env.get("TARGET_" + var, "") != "",
            "expected env var TARGET_{} to be {}".format(var, "set" if expect_set else "unset"),
        )
        asserts.false(
            env,
            "HOST_" + var in cargo_action.env,
            "expected env var HOST_{} to be unset when HOST == TARGET".format(var),
        )
    return analysistest.end(env)

_host_and_target_tools_test = analysistest.make(
    impl = _assert_host_and_target_tools_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: True},
)

def _assert_host_and_target_tools_absent_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)
    for var in ("CC", "CXX", "AR"):
        for prefix in ("HOST_", "TARGET_"):
            asserts.false(
                env,
                prefix + var in cargo_action.env,
                "expected env var {}{} to be unset".format(prefix, var),
            )
    return analysistest.end(env)

_host_and_target_tools_absent_test = analysistest.make(
    impl = _assert_host_and_target_tools_absent_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: False},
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
    _host_and_target_tools_test(
        name = "host_and_target_tools_test",
        target_under_test = ":build_script_default",
    )
    _host_and_target_tools_absent_test(
        name = "host_and_target_tools_absent_test",
        target_under_test = ":build_script_disabled",
    )

    native.test_suite(
        name = name,
        tests = [
            ":disabled_attr_without_a_rust_linker_test",
            ":default_attr_follows_disabled_flag_test",
            ":disabled_attr_matches_disabled_flag_test",
            ":disabled_attr_overrides_enabled_flag_test",
            ":host_and_target_tools_test",
            ":host_and_target_tools_absent_test",
        ],
    )
