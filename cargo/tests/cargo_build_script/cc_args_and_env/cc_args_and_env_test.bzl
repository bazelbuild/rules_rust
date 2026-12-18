"""
Tests for the cargo_build_script processing of underlying cc args and env variables.

We need control over the underlying cc_toolchain args. This is provided by
cargo_build_script_with_extra_cc_compile_flags().

To verify the processed cargo cc_args, we use cc_args_and_env_analysis_test().
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES", "ACTION_NAME_GROUPS")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "action_config", "env_entry", "env_set", "feature", "feature_set", "flag_group", "flag_set", "tool", "tool_path")
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//cargo:defs.bzl", "cargo_build_script")

_EXPECTED_CC_TOOLCHAIN_TOOLS = {
    "AR": "/usr/fake/ar",
    "CC": "/usr/fake/gcc",
    "CXX": "/usr/fake/g++",
}

def _test_cc_config_impl(ctx):
    features = [
        feature(
            name = "default_compiler_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = ACTION_NAME_GROUPS.all_cc_compile_actions,
                    flag_groups = ([
                        flag_group(
                            flags = ctx.attr.extra_cc_compile_flags,
                        ),
                    ]),
                ),
            ],
            env_sets = [
                env_set(
                    actions = ACTION_NAME_GROUPS.all_cc_compile_actions,
                    env_entries = [
                        env_entry(
                            key = "INCLUDE",
                            value = ctx.attr.extra_include_paths,
                        ),
                    ],
                ),
            ] if ctx.attr.extra_include_paths else [],
        ),
        feature(
            name = "default_cpp_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = ACTION_NAME_GROUPS.all_cpp_compile_actions,
                    flag_groups = ([
                        flag_group(
                            flags = ctx.attr.extra_cxx_compile_flags,
                        ),
                    ]),
                ),
            ],
        ),
        feature(
            name = "default_ar_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = [ACTION_NAMES.cpp_link_static_library],
                    flag_groups = ([
                        flag_group(
                            # Simulate a case where a toolchain always passes
                            # rcsD to `ar`.
                            flags = ["rcsD"],
                        ),
                    ]),
                ),
                flag_set(
                    actions = [ACTION_NAMES.cpp_link_static_library],
                    flag_groups = ([
                        flag_group(
                            flags = ctx.attr.extra_ar_flags,
                        ),
                    ]),
                ),
            ],
        ),
        # Mirrors the coverage features of real toolchains (e.g. apple_support).
        # Bazel requests these under `--collect_code_coverage`; the build
        # script must never pick up their flags.
        feature(
            name = "coverage",
            flag_sets = [
                flag_set(
                    actions = ACTION_NAME_GROUPS.all_cc_compile_actions + ACTION_NAME_GROUPS.all_cc_link_actions,
                    flag_groups = [flag_group(flags = ["--coverage"])],
                ),
            ],
        ),
        feature(
            name = "gcc_coverage_map_format",
            flag_sets = [
                flag_set(
                    actions = ACTION_NAME_GROUPS.all_cc_compile_actions,
                    flag_groups = [flag_group(flags = ["-fprofile-arcs", "-ftest-coverage"])],
                ),
            ],
            requires = [feature_set(features = ["coverage"])],
        ),
        feature(
            name = "llvm_coverage_map_format",
            flag_sets = [
                flag_set(
                    actions = ACTION_NAME_GROUPS.all_cc_compile_actions + ACTION_NAME_GROUPS.all_cc_link_actions,
                    flag_groups = [flag_group(flags = ["-fprofile-instr-generate", "-fcoverage-mapping"])],
                ),
            ],
            requires = [feature_set(features = ["coverage"])],
        ),
    ]

    tool_paths = []
    action_configs = []
    if ctx.attr.legacy_cc_toolchain:
        tool_paths = [
            tool_path(
                name = "gcc",
                path = _EXPECTED_CC_TOOLCHAIN_TOOLS["CC"],
            ),
            tool_path(
                name = "cpp",
                path = _EXPECTED_CC_TOOLCHAIN_TOOLS["CXX"],
            ),
            tool_path(
                name = "ar",
                path = _EXPECTED_CC_TOOLCHAIN_TOOLS["AR"],
            ),
            # These need to be set to something to create a toolchain, but
            # is not tested here.
            tool_path(
                name = "ld",
                path = "/usr/ignored/false",
            ),
            tool_path(
                name = "nm",
                path = "/usr/ignored/false",
            ),
            tool_path(
                name = "objdump",
                path = "/usr/ignored/false",
            ),
            tool_path(
                name = "strip",
                path = "/usr/ignored/false",
            ),
        ]
    else:
        action_configs = (
            action_config(
                action_name = ACTION_NAMES.c_compile,
                tools = [
                    tool(path = _EXPECTED_CC_TOOLCHAIN_TOOLS["CC"]),
                ],
            ),
            action_config(
                action_name = ACTION_NAMES.cpp_compile,
                tools = [
                    tool(path = _EXPECTED_CC_TOOLCHAIN_TOOLS["CXX"]),
                ],
            ),
            action_config(
                action_name = ACTION_NAMES.cpp_link_static_library,
                tools = [
                    tool(path = _EXPECTED_CC_TOOLCHAIN_TOOLS["AR"]),
                ],
            ),
        )

    config_info = cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        action_configs = action_configs,
        toolchain_identifier = "test-cc-toolchain",
        host_system_name = "unknown",
        target_system_name = "unknown",
        target_cpu = "unknown",
        target_libc = "unknown",
        compiler = "unknown",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        features = features,
        tool_paths = tool_paths,
    )
    return config_info

test_cc_config = rule(
    implementation = _test_cc_config_impl,
    attrs = {
        "extra_ar_flags": attr.string_list(),
        "extra_cc_compile_flags": attr.string_list(),
        "extra_cxx_compile_flags": attr.string_list(),
        "extra_include_paths": attr.string(default = ""),
        "legacy_cc_toolchain": attr.bool(default = False),
    },
    provides = [CcToolchainConfigInfo],
)

def _with_extra_toolchains_transition_impl(_settings, attr):
    return {
        "//command_line_option:collect_code_coverage": attr.collect_code_coverage,
        "//command_line_option:extra_toolchains": attr.extra_toolchains,
    }

with_extra_toolchains_transition = transition(
    implementation = _with_extra_toolchains_transition_impl,
    inputs = [],
    outputs = [
        "//command_line_option:collect_code_coverage",
        "//command_line_option:extra_toolchains",
    ],
)

DepActionsInfo = provider(
    "Contains information about dependencies actions.",
    fields = {"actions": "List[Action]"},
)

def _with_extra_toolchains_impl(ctx):
    return [
        DepActionsInfo(actions = ctx.attr.target[0].actions),
    ]

with_extra_toolchains = rule(
    implementation = _with_extra_toolchains_impl,
    attrs = {
        "collect_code_coverage": attr.bool(default = False),
        "extra_toolchains": attr.string_list(),
        "target": attr.label(cfg = with_extra_toolchains_transition),
    },
)

def _cc_args_and_env_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    cargo_action = tut[DepActionsInfo].actions[0]

    for env_var, expected_path in _EXPECTED_CC_TOOLCHAIN_TOOLS.items():
        if ctx.attr.legacy_cc_toolchain and env_var == "CXX":
            # When using the legacy tool_path toolchain configuration approach,
            # the CXX tool is forced to be the same as the the CC tool.
            # See: https://github.com/bazelbuild/bazel/blob/14840856986f21b54330e352b83d687825648889/src/main/starlark/builtins_bzl/common/cc/toolchain_config/legacy_features.bzl#L1296-L1304
            expected_path = _EXPECTED_CC_TOOLCHAIN_TOOLS["CC"]

        actual_path = cargo_action.env.get(env_var)
        asserts.false(
            env,
            actual_path == None,
            "error: '{}' tool unset".format(env_var),
        )
        asserts.equals(
            env,
            expected_path,
            actual_path,
            "error: '{}' tool path '{}' does not match expected '{}'".format(
                env_var,
                actual_path,
                expected_path,
            ),
        )

    _ENV_VAR_TO_EXPECTED_ARGS = {
        "CFLAGS": ctx.attr.expected_cflags,
        "CXXFLAGS": ctx.attr.expected_cxxflags,
    }

    for env_var, expected_flags in _ENV_VAR_TO_EXPECTED_ARGS.items():
        actual_flags = cargo_action.env[env_var].split(" ")
        for flag in expected_flags:
            asserts.true(
                env,
                flag in actual_flags,
                "error: expected '{}' to be in cargo {}: '{}'".format(flag, env_var, actual_flags),
            )

    for env_var in ["CFLAGS", "CXXFLAGS", "LDFLAGS"]:
        actual_flags = cargo_action.env[env_var].split(" ")
        for flag in ctx.attr.unexpected_flags:
            asserts.false(
                env,
                flag in actual_flags,
                "error: expected '{}' not to be in cargo {}: '{}'".format(flag, env_var, actual_flags),
            )

    arflags = cargo_action.env["ARFLAGS"]
    asserts.equals(
        env,
        [],
        arflags.split(" ") if arflags else [],
        "ARFLAGS is intentionally always empty. cc-rs tightly controls the " +
        "archiver flags in such a way that forwarding standard flags as " +
        "set up by most Bazel C/C++ toolchains is extremely error-prone.",
    )

    if ctx.attr.expected_include:
        actual_include = cargo_action.env.get("INCLUDE")
        asserts.equals(
            env,
            ctx.attr.expected_include,
            actual_include,
            "error: expected INCLUDE '{}' but got '{}'".format(ctx.attr.expected_include, actual_include),
        )

    return analysistest.end(env)

cc_args_and_env_analysis_test = analysistest.make(
    impl = _cc_args_and_env_analysis_test_impl,
    doc = """An analysistest to examine the custom cargo flags of an cargo_build_script target.""",
    attrs = {
        "expected_cflags": attr.string_list(default = ["-Wall"]),
        "expected_cxxflags": attr.string_list(default = ["-fno-rtti"]),
        "expected_include": attr.string(default = ""),
        "legacy_cc_toolchain": attr.bool(default = False),
        "unexpected_flags": attr.string_list(),
    },
)

def cargo_build_script_with_extra_cc_compile_flags(
        *,
        name,
        extra_cc_compile_flags = ["-Wall"],
        extra_cxx_compile_flags = ["-fno-rtti"],
        extra_ar_flags = ["-x"],
        extra_include_paths = "",
        legacy_cc_toolchain = False,
        collect_code_coverage = False):
    """Produces a test cargo_build_script target that's set up to use a custom cc_toolchain with the extra_cc_compile_flags.

    This is achieved by creating a cascade of targets:
    1. We generate a cc_toolchain target configured with the extra_cc_compile_flags.
    2. We use a custom rule to transition to a build configuration that uses
    this cc_toolchain and use a custom provider to collect the target actions,
    which contain the cargo_build_script action with the processed cc args.

    Args:
      name: The name of the test target.
      extra_cc_compile_flags: Extra C/C++ args for the cc_toolchain.
      extra_cxx_compile_flags: Extra C++-specific args for the cc_toolchain.
      extra_ar_flags: Extra archiver args for the cc_toolchain.
      extra_include_paths: INCLUDE environment variable value for the cc_toolchain.
      legacy_cc_toolchain: Enables legacy tool_path configuration of the cc
        cc toolchain.
      collect_code_coverage: Analyzes the target with `--collect_code_coverage`.
    """

    test_cc_config(
        name = "%s/cc_toolchain_config" % name,
        extra_cc_compile_flags = extra_cc_compile_flags,
        extra_cxx_compile_flags = extra_cxx_compile_flags,
        extra_ar_flags = extra_ar_flags,
        extra_include_paths = extra_include_paths,
        legacy_cc_toolchain = legacy_cc_toolchain,
    )
    cc_toolchain(
        name = "%s/test_cc_toolchain_impl" % name,
        all_files = ":empty",
        compiler_files = ":empty",
        dwp_files = ":empty",
        linker_files = ":empty",
        objcopy_files = ":empty",
        strip_files = ":empty",
        supports_param_files = 0,
        toolchain_config = ":%s/cc_toolchain_config" % name,
        toolchain_identifier = "dummy_wasm32_cc",
    )
    native.toolchain(
        name = "%s/test_cc_toolchain" % name,
        toolchain = ":%s/test_cc_toolchain_impl" % name,
        toolchain_type = "@rules_cc//cc:toolchain_type",
    )
    cargo_build_script(
        name = "%s/cargo_build_script_impl" % name,
        edition = "2018",
        srcs = ["build.rs"],
        tags = ["manual", "nobuild"],
    )
    with_extra_toolchains(
        name = name,
        collect_code_coverage = collect_code_coverage,
        extra_toolchains = ["//%s:%s/test_cc_toolchain" % (native.package_name(), name)],
        target = "%s/cargo_build_script_impl" % name,
        tags = ["manual"],
    )

def sysroot_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = [
            "--sysroot=test/relative/sysroot",
            "--sysroot",
            "test/relative/sysroot2",
            "-isysroot",
            "test/relative/sysroot3",
        ],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = [
            "--sysroot=${pwd}/test/relative/sysroot",
            "--sysroot",
            "${pwd}/test/relative/sysroot2",
            "-isysroot",
            "${pwd}/test/relative/sysroot3",
        ],
    )

def sysroot_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = [
            "--sysroot=/test/absolute/sysroot",
            "--sysroot",
            "/test/absolute/sysroot2",
            "-isysroot",
            "/test/absolute/sysroot3",
        ],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = [
            "--sysroot=/test/absolute/sysroot",
            "--sysroot",
            "/test/absolute/sysroot2",
            "-isysroot",
            "/test/absolute/sysroot3",
        ],
    )

def sysroot_next_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["--sysroot=/test/absolute/sysroot", "test/relative/another"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["--sysroot=/test/absolute/sysroot", "test/relative/another"],
    )

def sysroot_bazel_placeholder_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = [
            "-isysroot",
            "__BAZEL_XCODE_SDKROOT__",
            "--sysroot",
            "__BAZEL_XCODE_SDKROOT__/nested",
            "--sysroot=__BAZEL_XCODE_DEVELOPER_DIR__/nested",
        ],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = [
            "-isysroot",
            "__BAZEL_XCODE_SDKROOT__",
            "--sysroot",
            "__BAZEL_XCODE_SDKROOT__/nested",
            "--sysroot=__BAZEL_XCODE_DEVELOPER_DIR__/nested",
        ],
    )

def xclang_isystem_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-Xclang", "-internal-isystem", "-Xclang", "test/relative/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-Xclang", "-internal-isystem", "-Xclang", "${pwd}/test/relative/path"],
    )

def xclang_isystem_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-Xclang", "-internal-isystem", "-Xclang", "/test/absolute/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-Xclang", "-internal-isystem", "-Xclang", "/test/absolute/path"],
    )

def clang_cl_paths_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = [
            "/imsvctest/relative/include",
            "/imsvc",
            "test/relative/include2",
            "/clang:-isystem",
            "/clang:test/relative/include3",
            "/clang:-resource-dir=test/relative/resources",
            "/clang:-ivfsoverlay",
            "/clang:test/relative/headers.yaml",
            "/clang:/vfsoverlay:test/relative/libraries.yaml",
            "/clang:/LIBPATH:test/relative/lib",
        ],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = [
            "/imsvc${pwd}/test/relative/include",
            "/imsvc",
            "${pwd}/test/relative/include2",
            "/clang:-isystem",
            "/clang:${pwd}/test/relative/include3",
            "/clang:-resource-dir=${pwd}/test/relative/resources",
            "/clang:-ivfsoverlay",
            "/clang:${pwd}/test/relative/headers.yaml",
            "/clang:/vfsoverlay:${pwd}/test/relative/libraries.yaml",
            "/clang:/LIBPATH:${pwd}/test/relative/lib",
        ],
    )

def clang_cl_paths_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = [
            "/imsvc/test/absolute/include",
            "/clang:-ivfsoverlay",
            "/clang:/test/absolute/headers.yaml",
            "/clang:/vfsoverlay:/test/absolute/libraries.yaml",
            "/clang:/LIBPATH:/test/absolute/lib",
        ],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = [
            "/imsvc/test/absolute/include",
            "/clang:-ivfsoverlay",
            "/clang:/test/absolute/headers.yaml",
            "/clang:/vfsoverlay:/test/absolute/libraries.yaml",
            "/clang:/LIBPATH:/test/absolute/lib",
        ],
    )

def isystem_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-isystem", "test/relative/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-isystem", "${pwd}/test/relative/path"],
    )

def isystem_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-isystem", "/test/absolute/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-isystem", "/test/absolute/path"],
    )

def isystem_after_relative_test(name):
    """Regression test: a longer flag spelling must win over a shorter prefix."""
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-isystem-after", "test/relative/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-isystem-after", "${pwd}/test/relative/path"],
    )

def idirafter_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-idirafter", "test/relative/path", "-idiraftertest/relative/joined"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-idirafter", "${pwd}/test/relative/path", "-idirafter${pwd}/test/relative/joined"],
    )

def idirafter_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-idirafter", "/test/absolute/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-idirafter", "/test/absolute/path"],
    )

def include_dirs_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-Itest/relative/include", "-I", "test/relative/include2", "-iquote", "test/relative/quote", "-iquotetest/relative/quote2", "-iframework", "test/relative/frameworks"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-I${pwd}/test/relative/include", "-I", "${pwd}/test/relative/include2", "-iquote", "${pwd}/test/relative/quote", "-iquote${pwd}/test/relative/quote2", "-iframework", "${pwd}/test/relative/frameworks"],
    )

def include_dirs_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-I/test/absolute/include", "-I", "/test/absolute/include2", "-iquote", "/test/absolute/quote", "-iframework", "/test/absolute/frameworks"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-I/test/absolute/include", "-I", "/test/absolute/include2", "-iquote", "/test/absolute/quote", "-iframework", "/test/absolute/frameworks"],
    )

def iframeworkwithsysroot_test(name):
    """Regression test: `-iframeworkwithsysroot` must not be matched as `-iframework` + `withsysroot`."""
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-iframeworkwithsysroot", "/System/Library/Frameworks", "-iframeworkwithsysroot/System/Library/Frameworks"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-iframeworkwithsysroot", "/System/Library/Frameworks", "-iframeworkwithsysroot/System/Library/Frameworks"],
    )

def module_map_file_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-fmodule-map-file=test/relative/module.modulemap"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-fmodule-map-file=${pwd}/test/relative/module.modulemap"],
    )

def module_map_file_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-fmodule-map-file=/test/absolute/module.modulemap"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-fmodule-map-file=/test/absolute/module.modulemap"],
    )

def gcc_toolchain_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["--gcc-toolchain=test/relative/gcc", "--gcc-install-dir=test/relative/gcc/lib/gcc/x86_64-linux-gnu/13"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["--gcc-toolchain=${pwd}/test/relative/gcc", "--gcc-install-dir=${pwd}/test/relative/gcc/lib/gcc/x86_64-linux-gnu/13"],
    )

def gcc_toolchain_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["--gcc-toolchain=/test/absolute/gcc", "--gcc-install-dir=/test/absolute/gcc/lib/gcc/x86_64-linux-gnu/13"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["--gcc-toolchain=/test/absolute/gcc", "--gcc-install-dir=/test/absolute/gcc/lib/gcc/x86_64-linux-gnu/13"],
    )

def profile_use_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-fprofile-use=test/relative/default.profdata", "-fprofile-instr-use=test/relative/instr.profdata", "-fprofile-sample-use=test/relative/sample.afdo", "-fprofile-use"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-fprofile-use=${pwd}/test/relative/default.profdata", "-fprofile-instr-use=${pwd}/test/relative/instr.profdata", "-fprofile-sample-use=${pwd}/test/relative/sample.afdo", "-fprofile-use"],
    )

def profile_use_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-fprofile-use=/test/absolute/default.profdata", "-fprofile-instr-use=/test/absolute/instr.profdata", "-fprofile-sample-use=/test/absolute/sample.afdo"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-fprofile-use=/test/absolute/default.profdata", "-fprofile-instr-use=/test/absolute/instr.profdata", "-fprofile-sample-use=/test/absolute/sample.afdo"],
    )

def bindir_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-B", "test/relative/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-B", "${pwd}/test/relative/path"],
    )

def bindir_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-B", "/test/absolute/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-B", "/test/absolute/path"],
    )

def bindir_malformed_missing_value_test(name):
    """Regression test: `-B` with no path must not swallow the next, unrelated flag."""
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-B", "-Wall"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-B", "-Wall"],
    )

def compiler_response_file_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["@test/relative/compiler.params"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["@${pwd}/test/relative/compiler.params"],
    )

def fsanitize_ignorelist_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-fsanitize-ignorelist=test/relative/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-fsanitize-ignorelist=${pwd}/test/relative/path"],
    )

def fsanitize_ignorelist_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-fsanitize-ignorelist=/test/absolute/path"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-fsanitize-ignorelist=/test/absolute/path"],
    )

def legacy_cc_toolchain_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        legacy_cc_toolchain = True,
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        legacy_cc_toolchain = True,
    )

def _cc_compile_flags_probe_impl(ctx):
    cc_toolchain = find_cc_toolchain(ctx)
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    flags = cc_common.get_memory_inefficient_command_line(
        feature_configuration = feature_configuration,
        action_name = ACTION_NAMES.c_compile,
        variables = cc_common.create_compile_variables(
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
        ),
    )
    out = ctx.actions.declare_file(ctx.label.name + ".flags")
    ctx.actions.write(out, "\n".join(flags))
    return [DefaultInfo(files = depset([out]))]

# Writes the C compile flags of a plain feature configuration (no features
# excluded) for the current cc toolchain. Used as a control for
# coverage_features_disabled_test.
_cc_compile_flags_probe = rule(
    implementation = _cc_compile_flags_probe_impl,
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
)

def _cc_compile_flags_probe_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    flags = tut[DepActionsInfo].actions[0].content.split("\n")
    for flag in ctx.attr.expected_flags:
        asserts.true(
            env,
            flag in flags,
            "error: expected '{}' in the control C compile flags: '{}'".format(flag, flags),
        )
    return analysistest.end(env)

_cc_compile_flags_probe_test = analysistest.make(
    impl = _cc_compile_flags_probe_test_impl,
    attrs = {
        "expected_flags": attr.string_list(),
    },
)

def coverage_features_disabled_test(name):
    """Regression test: build scripts are not configured with cc coverage features.

    Whenever coverage is enabled, Bazel requests the `coverage` feature (and a
    coverage map format). Their flags, and variables such as `gcov_gcno_file`,
    only make sense for instrumented cc compiles, so they must not leak into the
    build script's CFLAGS/CXXFLAGS/LDFLAGS.

    `<name>_control` checks that, in the same configuration and with the same
    cc toolchain, a feature configuration that doesn't exclude anything does get
    the coverage flags, so `<name>` can't pass just because coverage was never
    requested.

    Args:
        name: The name of the analysis test.
    """
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        collect_code_coverage = True,
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        unexpected_flags = [
            "--coverage",
            "-fprofile-arcs",
            "-ftest-coverage",
            "-fprofile-instr-generate",
            "-fcoverage-mapping",
        ],
    )

    _cc_compile_flags_probe(
        name = "%s/control_probe" % name,
        tags = ["manual"],
    )
    with_extra_toolchains(
        name = "%s/control" % name,
        collect_code_coverage = True,
        extra_toolchains = ["//%s:%s/cargo_build_script/test_cc_toolchain" % (native.package_name(), name)],
        target = "%s/control_probe" % name,
        tags = ["manual"],
    )
    _cc_compile_flags_probe_test(
        name = "%s_control" % name,
        target_under_test = "%s/control" % name,
        expected_flags = ["-Wall", "--coverage"],
    )

def libpath_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-Ltest/relative/sysroot", "-L", "test/relative/sysroot2", "-LIBPATH:test/relative/sysroot3", "-LIBPATH=test/relative/sysroot4", "-LIBPATH:", "some_unrelated_arg", "-LIBPATH=", "some_unrelated_arg2"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-L${pwd}/test/relative/sysroot", "-L", "${pwd}/test/relative/sysroot2", "-LIBPATH:${pwd}/test/relative/sysroot3", "-LIBPATH=${pwd}/test/relative/sysroot4", "-LIBPATH:", "some_unrelated_arg", "-LIBPATH=", "some_unrelated_arg2"],
    )

def libpath_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-L/test/absolute/sysroot", "-L", "/test/absolute/sysroot2", "-LIBPATH:/test/absolute/sysroot3", "-LIBPATH=/test/absolute/sysroot4", "-LIBPATH:", "some_unrelated_arg", "-LIBPATH=", "some_unrelated_arg2"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-L/test/absolute/sysroot", "-L", "/test/absolute/sysroot2", "-LIBPATH:/test/absolute/sysroot3", "-LIBPATH=/test/absolute/sysroot4", "-LIBPATH:", "some_unrelated_arg", "-LIBPATH=", "some_unrelated_arg2"],
    )

def libpath_separated_relative_test(name):
    """Regression test: bare `-LIBPATH` must not be matched as `-L` + `IBPATH`."""
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-LIBPATH", "test/relative/sysroot", "-LIBPATH", "/test/absolute/sysroot"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-LIBPATH", "${pwd}/test/relative/sysroot", "-LIBPATH", "/test/absolute/sysroot"],
    )

def resource_dir_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-resource-dir", "test/relative/resources", "-resource-dir=test/relative/resources2", "-resource-dir=", "some_unrelated_arg"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-resource-dir", "${pwd}/test/relative/resources", "-resource-dir=${pwd}/test/relative/resources2", "-resource-dir=", "some_unrelated_arg"],
    )

def resource_dir_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-resource-dir", "/test/absolute/resources", "-resource-dir=/test/absolute/resources2", "-resource-dir=", "some_unrelated_arg"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-resource-dir", "/test/absolute/resources", "-resource-dir=/test/absolute/resources2", "-resource-dir=", "some_unrelated_arg"],
    )

def include_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_include_paths = select({
            "@platforms//os:windows": "test/relative/include; another/relative/path",
            "//conditions:default": "test/relative/include: another/relative/path",
        }),
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_include = select({
            "@platforms//os:windows": "${pwd}/test/relative/include;${pwd}/another/relative/path",
            "//conditions:default": "${pwd}/test/relative/include:${pwd}/another/relative/path",
        }),
    )

def include_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_include_paths = select({
            "@platforms//os:windows": "/test/absolute/include;/another/absolute/path",
            "//conditions:default": "/test/absolute/include:/another/absolute/path",
        }),
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_include = select({
            "@platforms//os:windows": "/test/absolute/include;/another/absolute/path",
            "//conditions:default": "/test/absolute/include:/another/absolute/path",
        }),
    )

def include_mixed_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_include_paths = select({
            "@platforms//os:windows": "/test/absolute/include;test/relative/path",
            "//conditions:default": "/test/absolute/include:test/relative/path",
        }),
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_include = select({
            "@platforms//os:windows": "/test/absolute/include;${pwd}/test/relative/path",
            "//conditions:default": "/test/absolute/include:${pwd}/test/relative/path",
        }),
    )

def imacros_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-imacros", "test/relative/redacted_dates.h"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-imacros", "${pwd}/test/relative/redacted_dates.h"],
    )

def imacros_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-imacros", "/test/absolute/redacted_dates.h"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-imacros", "/test/absolute/redacted_dates.h"],
    )

def direct_libs_relative_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["bazel-out/bin/compiler-rt/libclang_rt.builtins.static.a", "test/relative/obj.o", "test/relative/libfoo.so", "test/relative/libbar.dylib", "some_unrelated_arg"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["${pwd}/bazel-out/bin/compiler-rt/libclang_rt.builtins.static.a", "${pwd}/test/relative/obj.o", "${pwd}/test/relative/libfoo.so", "${pwd}/test/relative/libbar.dylib", "some_unrelated_arg"],
    )

def direct_libs_absolute_test(name):
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["/test/absolute/libclang_rt.builtins.static.a", "/test/absolute/obj.o", "/test/absolute/libfoo.so", "/test/absolute/libbar.dylib", "some_unrelated_arg"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["/test/absolute/libclang_rt.builtins.static.a", "/test/absolute/obj.o", "/test/absolute/libfoo.so", "/test/absolute/libbar.dylib", "some_unrelated_arg"],
    )

def direct_libs_as_flag_operand_test(name):
    """Regression test: an operand already rewritten must not be rewritten twice."""
    cargo_build_script_with_extra_cc_compile_flags(
        name = "%s/cargo_build_script" % name,
        extra_cc_compile_flags = ["-imacros", "test/relative/libfoo.a", "-B", "test/relative/obj.o"],
    )
    cc_args_and_env_analysis_test(
        name = name,
        target_under_test = "%s/cargo_build_script" % name,
        expected_cflags = ["-imacros", "${pwd}/test/relative/libfoo.a", "-B", "${pwd}/test/relative/obj.o"],
    )

def forwarded_header_paths_test(name):
    """Tests path rewriting through Clang forwarding options.

    Args:
        name: Prefix for the generated analysis tests.
    """
    for forwarding in ["-Xclang", "-Xpreprocessor"]:
        for category in ["-internal-isystem", "-internal-externc-isystem"]:
            for kind, path, expected in [
                ("relative", "test/relative/include", "${pwd}/test/relative/include"),
                ("absolute", "/test/absolute/include", "/test/absolute/include"),
            ]:
                case = name + forwarding + category + "_" + kind
                cargo_build_script_with_extra_cc_compile_flags(
                    name = case + "/cargo_build_script",
                    extra_cc_compile_flags = [forwarding, category, forwarding, path, "-DKEEP=1"],
                )
                cc_args_and_env_analysis_test(
                    name = case,
                    target_under_test = case + "/cargo_build_script",
                    expected_cflags = [forwarding, category, forwarding, expected, "-DKEEP=1"],
                )
