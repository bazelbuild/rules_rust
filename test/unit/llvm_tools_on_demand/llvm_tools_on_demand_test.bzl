"""The registered `rust_toolchain` takes llvm-tools only under `bazel coverage`
or `//rust/settings:always_include_llvm_tools`.

Only coverage reads `llvm-cov`, `llvm-profdata` and their libraries, so a
build without it must not depend on them, or Bazel fetches the llvm-tools
archive for every build.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_LlvmToolsInfo = provider(
    doc = "The llvm-tools of the resolved `rust_toolchain`.",
    fields = {
        "exec_system": "str: The system of the toolchain's execution triple, e.g. `linux`.",
        "llvm_cov": "File: `llvm-cov`, or `None`.",
        "llvm_lib": "list[File]: The libraries `llvm-cov` and `llvm-profdata` load.",
        "llvm_profdata": "File: `llvm-profdata`, or `None`.",
    },
)

def _llvm_tools_impl(ctx):
    toolchain = ctx.toolchains[Label("//rust:toolchain_type")]
    return [_LlvmToolsInfo(
        exec_system = toolchain.exec_triple.system,
        llvm_cov = toolchain.llvm_cov,
        llvm_lib = toolchain.llvm_lib,
        llvm_profdata = toolchain.llvm_profdata,
    )]

_llvm_tools = rule(
    doc = "Reports the llvm-tools of the resolved `rust_toolchain`.",
    implementation = _llvm_tools_impl,
    toolchains = [str(Label("//rust:toolchain_type"))],
)

def _no_llvm_tools_without_coverage_test_impl(ctx):
    env = analysistest.begin(ctx)
    tools = analysistest.target_under_test(env)[_LlvmToolsInfo]
    asserts.equals(env, None, tools.llvm_cov)
    asserts.equals(env, None, tools.llvm_profdata)
    asserts.equals(env, [], tools.llvm_lib)
    return analysistest.end(env)

no_llvm_tools_without_coverage_test = analysistest.make(
    _no_llvm_tools_without_coverage_test_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": False,
        str(Label("//rust/settings:always_include_llvm_tools")): False,
    },
)

def _llvm_tools_present_test_impl(ctx):
    env = analysistest.begin(ctx)
    tools = analysistest.target_under_test(env)[_LlvmToolsInfo]
    asserts.true(env, tools.llvm_cov != None, "`llvm_cov` must be set")
    asserts.true(env, tools.llvm_profdata != None, "`llvm_profdata` must be set")
    if tools.llvm_cov == None or tools.llvm_profdata == None:
        return analysistest.end(env)

    # A build without coverage must be able to skip the archive, so the tools
    # come from a repository of their own rather than the compiler's.
    repository = tools.llvm_cov.owner.repo_name
    asserts.equals(env, repository, tools.llvm_profdata.owner.repo_name)

    # Windows execution platforms hash repository names to stay under MAX_PATH.
    if tools.exec_system != "windows":
        asserts.true(
            env,
            repository.endswith("__llvm-tools"),
            "llvm-tools must come from a `__llvm-tools` repository, not {}".format(repository),
        )

    # On a Linux execution platform `llvm-cov` and `llvm-profdata` link `libLLVM`
    # dynamically.
    if tools.exec_system == "linux":
        asserts.true(env, len(tools.llvm_lib) > 0, "`llvm_lib` must hold `libLLVM`")
        for lib in tools.llvm_lib:
            asserts.equals(env, repository, lib.owner.repo_name)
    return analysistest.end(env)

llvm_tools_under_coverage_test = analysistest.make(
    _llvm_tools_present_test_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
        str(Label("//rust/settings:always_include_llvm_tools")): False,
    },
)

llvm_tools_with_always_include_test = analysistest.make(
    _llvm_tools_present_test_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": False,
        str(Label("//rust/settings:always_include_llvm_tools")): True,
    },
)

# Both conditions at once must not make the `select` ambiguous.
llvm_tools_under_coverage_with_always_include_test = analysistest.make(
    _llvm_tools_present_test_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
        str(Label("//rust/settings:always_include_llvm_tools")): True,
    },
)

def llvm_tools_on_demand_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    _llvm_tools(
        name = "llvm_tools",
        tags = ["manual"],
    )

    no_llvm_tools_without_coverage_test(
        name = "no_llvm_tools_without_coverage_test",
        target_under_test = ":llvm_tools",
    )

    llvm_tools_under_coverage_test(
        name = "llvm_tools_under_coverage_test",
        target_under_test = ":llvm_tools",
    )

    llvm_tools_with_always_include_test(
        name = "llvm_tools_with_always_include_test",
        target_under_test = ":llvm_tools",
    )

    llvm_tools_under_coverage_with_always_include_test(
        name = "llvm_tools_under_coverage_with_always_include_test",
        target_under_test = ":llvm_tools",
    )

    native.test_suite(
        name = name,
        tests = [
            ":llvm_tools_under_coverage_test",
            ":llvm_tools_under_coverage_with_always_include_test",
            ":llvm_tools_with_always_include_test",
            ":no_llvm_tools_without_coverage_test",
        ],
    )
