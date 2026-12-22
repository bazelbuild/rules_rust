"""
Tests for handling of cc_toolchain's static_runtime_lib/dynamic_runtime_lib.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "feature")
load("@rules_cc//cc:defs.bzl", "cc_binary", "cc_library", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//rust:defs.bzl", "rust_binary", "rust_doc_test", "rust_library", "rust_shared_library", "rust_static_library")

def _test_cc_config_impl(ctx):
    config_info = cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "test-cc-toolchain",
        host_system_name = "unknown",
        target_system_name = "unknown",
        target_cpu = "unknown",
        target_libc = "unknown",
        compiler = "unknown",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        features = [
            feature(name = "static_link_cpp_runtimes", enabled = True),
            feature(name = "supports_dynamic_linker", enabled = True),
        ],
    )
    return config_info

test_cc_config = rule(
    implementation = _test_cc_config_impl,
    provides = [CcToolchainConfigInfo],
)

_LINK_INPUTS_FLAG = str(Label("//rust/settings:incompatible_do_not_include_link_inputs_in_rlib_compile_inputs"))

def _with_extra_toolchain_transition_impl(_settings, attr):
    return {
        "//command_line_option:dynamic_mode": attr.dynamic_mode,
        "//command_line_option:extra_toolchains": [attr.extra_toolchain],
        _LINK_INPUTS_FLAG: attr.prune_link_inputs,
    }

with_extra_toolchain_transition = transition(
    implementation = _with_extra_toolchain_transition_impl,
    inputs = [],
    outputs = [
        "//command_line_option:dynamic_mode",
        "//command_line_option:extra_toolchains",
        _LINK_INPUTS_FLAG,
    ],
)

DepActionsInfo = provider(
    "Contains information about dependencies actions.",
    fields = {
        "actions": "List[Action]",
        "runfiles": "depset[File]",
    },
)

def _with_extra_toolchain_impl(ctx):
    return [
        DepActionsInfo(
            actions = ctx.attr.target[0].actions,
            runfiles = ctx.attr.target[0][DefaultInfo].default_runfiles.files,
        ),
        # The target is only analyzed. Under `bazel coverage`, instrumenting it would build it
        # with the test toolchain, whose tools don't exist.
        coverage_common.instrumented_files_info(ctx),
    ]

with_extra_toolchain = rule(
    implementation = _with_extra_toolchain_impl,
    attrs = {
        "dynamic_mode": attr.string(default = "default"),
        "extra_toolchain": attr.label(),
        "prune_link_inputs": attr.bool(
            doc = "The value of `incompatible_do_not_include_link_inputs_in_rlib_compile_inputs`.",
            default = True,
        ),
        "target": attr.label(cfg = with_extra_toolchain_transition),
    },
)

def _inputs_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = [action for action in tut[DepActionsInfo].actions if action.mnemonic == ctx.attr.mnemonic]
    asserts.equals(env, 1, len(actions))
    action = actions[0]
    inputs = action.inputs.to_list()
    for expected in ctx.attr.expected_inputs:
        asserts.true(
            env,
            any([input.path.endswith("/" + expected) for input in inputs]),
            "error: expected '{}' to be in inputs: '{}'".format(expected, inputs),
        )
    for unexpected in ctx.attr.unexpected_inputs:
        asserts.false(
            env,
            any([input.path.endswith("/" + unexpected) for input in inputs]),
            "error: expected '{}' not to be in inputs: '{}'".format(unexpected, inputs),
        )

    return analysistest.end(env)

inputs_analysis_test = analysistest.make(
    impl = _inputs_analysis_test_impl,
    doc = """An analysistest to examine the inputs of a library target.""",
    attrs = {
        "expected_inputs": attr.string_list(),
        "mnemonic": attr.string(default = "Rustc"),
        "unexpected_inputs": attr.string_list(),
    },
)

def _rustdoc_link_args_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    actions = tut[DepActionsInfo].actions
    action = None
    for candidate in actions:
        if candidate.mnemonic in ["RustdocTestWriter", "RustdocTestCompile"]:
            action = candidate
            break

    asserts.true(
        env,
        action != None,
        "error: no rustdoc test action found among: {}".format(
            [candidate.mnemonic for candidate in actions],
        ),
    )

    if action:
        # Any one of the accepted spellings is enough: `rustdoc.bzl` omits the
        # `-l` prefix when the target ABI is msvc, where link.exe takes bare
        # library names.
        asserts.true(
            env,
            any([expected in action.argv for expected in ctx.attr.expected_any_of]),
            "error: expected one of {} in the rustdoc test link args: '{}'".format(
                ctx.attr.expected_any_of,
                action.argv,
            ),
        )

    return analysistest.end(env)

rustdoc_link_args_analysis_test = analysistest.make(
    impl = _rustdoc_link_args_analysis_test_impl,
    doc = """An analysistest to examine the link args of a rust_doc_test target.

    rustdoc drives the doc test link itself rather than running a Bazel C++
    link action, so the cc_toolchain's runtime libs never arrive through
    `static_link_cpp_runtimes` the way they do for a rust_library. They have to
    be named explicitly on the rustdoc command line instead, or the doc test
    fails to link against a toolchain that supplies its own unwinder.
    """,
    attrs = {
        "expected_any_of": attr.string_list(),
    },
)

def _linkage_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)[DepActionsInfo]
    actions = [action for action in tut.actions if action.mnemonic == "CppLink"]
    asserts.equals(env, 1, len(actions))
    argv = actions[0].argv

    for expected in ctx.attr.expected_link_args:
        asserts.true(
            env,
            any([expected in arg for arg in argv]),
            "expected '{}' in link arguments: '{}'".format(expected, argv),
        )
    for unexpected in ctx.attr.unexpected_link_args:
        asserts.false(
            env,
            any([unexpected in arg for arg in argv]),
            "did not expect '{}' in link arguments: '{}'".format(unexpected, argv),
        )

    runfiles = tut.runfiles.to_list()
    for expected in ctx.attr.expected_runfiles:
        asserts.true(
            env,
            any([file.basename == expected for file in runfiles]),
            "expected '{}' in runfiles: '{}'".format(expected, runfiles),
        )

    return analysistest.end(env)

linkage_analysis_test = analysistest.make(
    impl = _linkage_analysis_test_impl,
    attrs = {
        "expected_link_args": attr.string_list(),
        "expected_runfiles": attr.string_list(),
        "unexpected_link_args": attr.string_list(),
    },
)

def runtime_libs_test(name):
    """Produces test shared and static library targets that are set up to use a custom cc_toolchain with custom runtime libs.

    Args:
      name: The name of the test target.
    """

    test_cc_config(
        name = "%s/cc_toolchain_config" % name,
    )
    cc_toolchain(
        name = "%s/test_cc_toolchain_impl" % name,
        all_files = ":empty",
        compiler_files = ":empty",
        dwp_files = ":empty",
        linker_files = ":linker_file",
        objcopy_files = ":empty",
        strip_files = ":empty",
        supports_param_files = 0,
        toolchain_config = ":%s/cc_toolchain_config" % name,
        toolchain_identifier = "dummy_wasm32_cc",
        static_runtime_lib = ":dummy.a",
        dynamic_runtime_lib = ":dummy.so",
    )
    native.toolchain(
        name = "%s/test_cc_toolchain" % name,
        toolchain = ":%s/test_cc_toolchain_impl" % name,
        toolchain_type = "@rules_cc//cc:toolchain_type",
    )

    rust_shared_library(
        name = "%s/__shared_library" % name,
        edition = "2018",
        srcs = ["lib.rs"],
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_shared_library" % name,
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__shared_library" % name,
        tags = ["manual"],
    )

    inputs_analysis_test(
        name = "%s/shared_library" % name,
        target_under_test = "%s/_shared_library" % name,
        expected_inputs = ["dummy.so", "linker_file"],
    )

    rust_static_library(
        name = "%s/__static_library" % name,
        edition = "2018",
        srcs = ["lib.rs"],
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_static_library" % name,
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__static_library" % name,
        tags = ["manual"],
    )

    inputs_analysis_test(
        name = "%s/static_library" % name,
        target_under_test = "%s/_static_library" % name,
        expected_inputs = ["dummy.a", "linker_file"],
    )

    # An rlib is never linked, so neither the linker's files nor the runtime
    # libs are inputs of its compile action.
    rust_library(
        name = "%s/__library" % name,
        edition = "2018",
        srcs = ["lib.rs"],
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_library" % name,
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__library" % name,
        tags = ["manual"],
    )

    inputs_analysis_test(
        name = "%s/library" % name,
        target_under_test = "%s/_library" % name,
        unexpected_inputs = ["dummy.a", "dummy.so", "linker_file"],
    )

    # With the incompatible flag flipped off an rlib takes them as before.
    with_extra_toolchain(
        name = "%s/_library_legacy" % name,
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        prune_link_inputs = False,
        target = "%s/__library" % name,
        tags = ["manual"],
    )

    inputs_analysis_test(
        name = "%s/library_legacy" % name,
        target_under_test = "%s/_library_legacy" % name,
        expected_inputs = ["dummy.a", "linker_file"],
    )

    # A doc test links like a binary, so it needs the static runtime lib named
    # on the command line. `dummy.a` yields `dummy` via `get_lib_name`, spelled
    # `-ldummy` everywhere except msvc.
    rust_library(
        name = "%s/__doctest_library" % name,
        edition = "2018",
        srcs = ["lib.rs"],
        tags = ["manual", "nobuild"],
    )

    rust_doc_test(
        name = "%s/__doc_test" % name,
        crate = ":%s/__doctest_library" % name,
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_doc_test" % name,
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__doc_test" % name,
        tags = ["manual"],
        # rust_doc_test is a test rule, so it is testonly.
        testonly = True,
    )

    rustdoc_link_args_analysis_test(
        name = "%s/doc_test" % name,
        target_under_test = "%s/_doc_test" % name,
        expected_any_of = [
            "-Clink-arg=-ldummy",
            # msvc: link.exe takes bare library names, no `-l`.
            "-Clink-arg=dummy",
        ],
    )

    rust_binary(
        name = "%s/__rust_runtime_selection" % name,
        edition = "2021",
        experimental_use_cc_common_link = 1,
        srcs = ["main.rs"],
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_rust_runtime_selection" % name,
        dynamic_mode = "fully",
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__rust_runtime_selection" % name,
        tags = ["manual"],
    )

    # Rust behavior should be consistent with the cc_runtime_selection test below.
    linkage_analysis_test(
        name = "%s/rust_runtime_selection" % name,
        target_under_test = "%s/_rust_runtime_selection" % name,
        expected_link_args = ["dummy.so"],
        expected_runfiles = ["dummy.so"],
        unexpected_link_args = ["dummy.a"],
    )

    # This C++ baseline verifies that Rust matches cc_common's native runtime selection.
    cc_binary(
        name = "%s/__cc_runtime_selection" % name,
        linkstatic = True,
        srcs = ["main.cc"],
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_cc_runtime_selection" % name,
        dynamic_mode = "fully",
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__cc_runtime_selection" % name,
        tags = ["manual"],
    )

    linkage_analysis_test(
        name = "%s/cc_runtime_selection" % name,
        target_under_test = "%s/_cc_runtime_selection" % name,
        expected_link_args = ["dummy.so"],
        expected_runfiles = ["dummy.so"],
        unexpected_link_args = ["dummy.a"],
    )
    # End of the cc_binary runtime-selection test.

    cc_library(
        name = "%s/shared_link_dep" % name,
        srcs = ["link_dep.so"],
        tags = ["manual", "nobuild"],
    )

    rust_binary(
        name = "%s/__rust_shared_dep" % name,
        edition = "2021",
        experimental_use_cc_common_link = 1,
        link_deps = [":%s/shared_link_dep" % name],
        srcs = ["main.rs"],
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_rust_shared_dep" % name,
        dynamic_mode = "off",
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__rust_shared_dep" % name,
        tags = ["manual"],
    )

    # Rust behavior should be consistent with the cc_shared_dep test below.
    linkage_analysis_test(
        name = "%s/rust_shared_dep" % name,
        target_under_test = "%s/_rust_shared_dep" % name,
        expected_link_args = ["link_dep.so"],
        expected_runfiles = ["link_dep.so"],
    )

    # This C++ baseline verifies that Rust matches cc_common's shared-dependency behavior.
    cc_binary(
        name = "%s/__cc_shared_dep" % name,
        deps = [":%s/shared_link_dep" % name],
        linkstatic = True,
        srcs = ["main.cc"],
        tags = ["manual", "nobuild"],
    )

    with_extra_toolchain(
        name = "%s/_cc_shared_dep" % name,
        dynamic_mode = "off",
        extra_toolchain = ":%s/test_cc_toolchain" % name,
        target = "%s/__cc_shared_dep" % name,
        tags = ["manual"],
    )

    linkage_analysis_test(
        name = "%s/cc_shared_dep" % name,
        target_under_test = "%s/_cc_shared_dep" % name,
        expected_link_args = ["link_dep.so"],
        expected_runfiles = ["link_dep.so"],
    )
    # End of the cc_binary shared-dependency test.
