"""Analysis test for rust_analyzer_aspect rust_generated_srcs propagation."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_rust//rust:defs.bzl", "rust_analyzer_aspect")

def _rust_generated_src_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.out)
    ctx.actions.write(output = out, content = ctx.attr.content)
    return [
        DefaultInfo(files = depset([out])),
        OutputGroupInfo(rust_generated_srcs = depset([out])),
    ]

rust_generated_src = rule(
    implementation = _rust_generated_src_impl,
    attrs = {
        "content": attr.string(mandatory = True),
        "out": attr.string(mandatory = True),
    },
    doc = "Test helper that generates a .rs file and provides rust_generated_srcs output group.",
)

def _crate_wrapper_impl(ctx):
    return [DefaultInfo(files = ctx.attr.wrapped[DefaultInfo].files)]

crate_wrapper = rule(
    implementation = _crate_wrapper_impl,
    attrs = {
        "wrapped": attr.label(
            aspects = [rust_analyzer_aspect],
            mandatory = True,
        ),
    },
    doc = "Test helper that builds a crate through an attribute of its own and forwards nothing, as a rule of another ruleset would.",
)

def _rust_generated_srcs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    rust_generated_srcs = target[OutputGroupInfo].rust_generated_srcs.to_list()
    asserts.equals(env, ctx.attr.expected, sorted([f.basename for f in rust_generated_srcs]))

    return analysistest.end(env)

rust_generated_srcs_test = analysistest.make(
    _rust_generated_srcs_test_impl,
    attrs = {
        "expected": attr.string_list(doc = "Sorted basenames expected in rust_generated_srcs."),
    },
    extra_target_under_test_aspects = [rust_analyzer_aspect],
)

def generated_srcs_analysis_test_suite(name):
    """Test suite for rust_analyzer_aspect rust_generated_srcs propagation.

    Args:
        name: Name of the test suite.
    """

    # The crate mixes a generated file with a checked-in one, so rules_rust compiles it
    # from bazel-out copies, and the crate spec points at the copy of lib.rs.
    rust_generated_srcs_test(
        name = "rust_generated_srcs_propagation_test",
        expected = ["generated.rs", "lib.rs"],
        target_under_test = ":generated_srcs",
    )

    # A crate root made by an action that knows nothing of rust-analyzer.
    rust_generated_srcs_test(
        name = "rust_generated_srcs_write_file_test",
        expected = ["write_file_lib.rs"],
        target_under_test = ":write_file_only",
    )

    rust_generated_srcs_test(
        name = "rust_generated_srcs_source_only_test",
        expected = [],
        target_under_test = ":source_only",
    )

    # The artifacts of a crate are built through a rule which only attaches the aspect.
    rust_generated_srcs_test(
        name = "rust_generated_srcs_wrapper_test",
        expected = ["write_file_lib.rs"],
        target_under_test = ":write_file_only_wrapper",
    )

    native.test_suite(
        name = name,
        tests = [
            ":rust_generated_srcs_propagation_test",
            ":rust_generated_srcs_write_file_test",
            ":rust_generated_srcs_source_only_test",
            ":rust_generated_srcs_wrapper_test",
        ],
    )
