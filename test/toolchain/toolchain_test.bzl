"""End to end tests for rust toolchains."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_library", "rust_shared_library")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

EXEC_TOOLCHAIN_FLAG = "missing"
TOOLCHAIN_FLAG = "before"
CONFIG_FLAG = "after"
CRATE_FLAGS = {"cdylib": ["cdylib_flag"], "rlib": ["rlib_flag"]}
TARGET_FLAG = "-Ccodegen-units=1"

_EXTRA_FLAGS_CONFIG_SETTINGS = {
    str(Label("//rust/settings:extra_rustc_flags")): [CONFIG_FLAG],
    str(Label("//rust/settings:toolchain_generated_sysroot")): True,
}

def _toolchain_adds_rustc_flags_impl(env, target):
    """Tests adding extra_rustc_flags on the toolchain.

    Asserts that:
    - extra_rustc_flags added by the toolchain are applied BEFORE flags added by a config on the commandline
    - The exec flags from the toolchain don't go on the commandline for a non-exec target
    - crate type rustc flags are added
    - target specific rustc flags are added AFTER the crate type rustc flags

    Args:
        env: Test environment.
        target: Target under test.
    """
    crate_type = env.ctx.attr.crate_type
    action = target[DepActionsInfo].actions[0]
    action_subject = env.expect.that_action(action)

    action_subject.mnemonic().equals("Rustc")
    env.expect.that_collection(action.argv[-3:]).contains_exactly([
        TOOLCHAIN_FLAG,
        CONFIG_FLAG,
        TARGET_FLAG,
    ]).in_order()
    env.expect.that_str(action.argv[-4]).equals(CRATE_FLAGS[crate_type][0])

    for other_type in CRATE_FLAGS.keys():
        if other_type == crate_type:
            continue
        action_subject.not_contains_arg(CRATE_FLAGS[other_type][0])

    action_subject.not_contains_arg(EXEC_TOOLCHAIN_FLAG)
    action_subject.argv().contains_predicate(
        matching.all(
            matching.str_startswith("--sysroot"),
            matching.str_endswith("test/toolchain/rust_extra_flags_toolchain"),
        ),
    )

def _extra_toolchain_transition_impl(settings, _attr):
    return {"//command_line_option:extra_toolchains": [
        "@rules_rust//test/toolchain:extra_flags_toolchain",
    ] + settings["//command_line_option:extra_toolchains"]}

_extra_toolchain_transition = transition(
    implementation = _extra_toolchain_transition_impl,
    inputs = ["//command_line_option:extra_toolchains"],
    outputs = ["//command_line_option:extra_toolchains"],
)

DepActionsInfo = provider(
    "Contains information about dependencies actions.",
    fields = {"actions": "List[Action]"},
)

def _collect_dep_actions_aspect_impl(target, ctx):
    actions = []
    actions.extend(target.actions)
    for dep in ctx.rule.attr.deps:
        actions.extend(dep[DepActionsInfo].actions)
    return [DepActionsInfo(actions = actions)]

collect_dep_actions_aspect = aspect(
    implementation = _collect_dep_actions_aspect_impl,
    attr_aspects = ["deps"],
)

def _extra_toolchain_wrapper_impl(ctx):
    return [ctx.attr.dep[DepActionsInfo]]

extra_toolchain_wrapper = rule(
    implementation = _extra_toolchain_wrapper_impl,
    attrs = {
        "dep": attr.label(aspects = [collect_dep_actions_aspect]),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    cfg = _extra_toolchain_transition,
)

def _define_shared_targets():
    util.helper_target(
        native.filegroup,
        name = "stdlib_srcs",
        srcs = ["config.txt"],
    )
    util.helper_target(
        rust_stdlib_filegroup,
        name = "std_libs",
        srcs = [":stdlib_srcs"],
    )
    util.helper_target(
        write_file,
        name = "mock_rustc",
        out = "mock_rustc.exe",
        content = [],
        is_executable = True,
    )
    util.helper_target(
        write_file,
        name = "mock_rustdoc",
        out = "mock_rustdoc.exe",
        content = [],
        is_executable = True,
    )
    util.helper_target(
        write_file,
        name = "mock_rust_lld",
        out = "mock_rust_lld.exe",
        content = [],
        is_executable = True,
    )

    util.helper_target(
        rust_toolchain,
        name = "rust_extra_flags_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-none",
        target_triple = "x86_64-unknown-none",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        linker = ":mock_rust_lld",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        extra_rustc_flags = [TOOLCHAIN_FLAG],
        extra_exec_rustc_flags = [EXEC_TOOLCHAIN_FLAG],
        extra_rustc_flags_for_crate_types = CRATE_FLAGS,
        visibility = ["//visibility:public"],
    )

    native.toolchain(
        name = "extra_flags_toolchain",
        toolchain = ":rust_extra_flags_toolchain",
        toolchain_type = "@rules_rust//rust:toolchain",
    )

def _rust_stdlib_filegroup_provides_runfiles_test_impl(env, target):
    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    env.expect.where(
        detail = "Expected non-empty default_runfiles",
    ).that_bool(len(runfiles) > 0).equals(True)

def _toolchain_adds_rustc_flags_lib_test(name):
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        edition = "2021",
        rustc_flags = [TARGET_FLAG],
    )
    util.helper_target(
        extra_toolchain_wrapper,
        name = name + "_wrapper",
        dep = ":" + name + "_lib",
    )
    analysis_test(
        name = name,
        impl = _toolchain_adds_rustc_flags_impl,
        target = ":" + name + "_wrapper",
        config_settings = _EXTRA_FLAGS_CONFIG_SETTINGS,
        attrs = {
            "crate_type": attr.string(mandatory = True),
        },
        attr_values = {
            "crate_type": "rlib",
        },
    )

def _toolchain_adds_rustc_flags_shared_lib_test(name):
    util.helper_target(
        rust_shared_library,
        name = name + "_shared_lib",
        srcs = ["lib.rs"],
        edition = "2021",
        rustc_flags = [TARGET_FLAG],
    )
    util.helper_target(
        extra_toolchain_wrapper,
        name = name + "_wrapper",
        dep = ":" + name + "_shared_lib",
    )
    analysis_test(
        name = name,
        impl = _toolchain_adds_rustc_flags_impl,
        target = ":" + name + "_wrapper",
        config_settings = _EXTRA_FLAGS_CONFIG_SETTINGS,
        attrs = {
            "crate_type": attr.string(mandatory = True),
        },
        attr_values = {
            "crate_type": "cdylib",
        },
    )

def _rust_stdlib_filegroup_provides_runfiles_test(name):
    analysis_test(
        name = name,
        impl = _rust_stdlib_filegroup_provides_runfiles_test_impl,
        target = ":std_libs",
    )

def toolchain_test_suite(name):
    """Instantiates tests for rust toolchains.

    Args:
        name: a name for the test suite
    """
    _define_shared_targets()

    test_suite(
        name = name,
        tests = [
            _toolchain_adds_rustc_flags_lib_test,
            _toolchain_adds_rustc_flags_shared_lib_test,
            _rust_stdlib_filegroup_provides_runfiles_test,
        ],
    )
