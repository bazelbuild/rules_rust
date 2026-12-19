"""Tests that the `//rust/platform:<triple>` settings tell the libcs of Linux apart."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_TripleInfo = provider(
    doc = "The Linux triple whose `//rust/platform` setting matches the target platform.",
    fields = {"triple": "str: The triple, or `none`."},
)

def _matching_triple_impl(ctx):
    return [_TripleInfo(triple = ctx.attr.triple)]

_matching_triple = rule(
    implementation = _matching_triple_impl,
    attrs = {"triple": attr.string()},
)

def _triple_setting_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, ctx.attr.expected, analysistest.target_under_test(env)[_TripleInfo].triple)
    return analysistest.end(env)

def _triple_setting_test(platform):
    return analysistest.make(
        _triple_setting_test_impl,
        attrs = {"expected": attr.string()},
        config_settings = {"//command_line_option:platforms": str(Label(platform))},
    )

_glibc_test = _triple_setting_test("//:linux_x86_64_glibc")
_musl_test = _triple_setting_test("//:linux_x86_64_musl")
_undeclared_test = _triple_setting_test("//:linux_x86_64")

def triple_setting_test_suite(name):
    """Declares the tests and a suite of them.

    Args:
        name (str): The name of the test suite.
    """
    _matching_triple(
        name = "matching_triple",
        triple = select({
            "@rules_rust//rust/platform:x86_64-unknown-linux-gnu": "x86_64-unknown-linux-gnu",
            "@rules_rust//rust/platform:x86_64-unknown-linux-musl": "x86_64-unknown-linux-musl",
            "//conditions:default": "none",
        }),
    )

    _glibc_test(
        name = "glibc_platform_test",
        expected = "x86_64-unknown-linux-gnu",
        target_under_test = ":matching_triple",
    )
    _musl_test(
        name = "musl_platform_test",
        expected = "x86_64-unknown-linux-musl",
        target_under_test = ":matching_triple",
    )

    # With the constraints on, a platform has to declare its libc to match
    # the triple of either.
    _undeclared_test(
        name = "undeclared_platform_test",
        expected = "none",
        target_under_test = ":matching_triple",
    )

    native.test_suite(
        name = name,
        tests = [
            ":glibc_platform_test",
            ":musl_platform_test",
            ":undeclared_platform_test",
        ],
    )
