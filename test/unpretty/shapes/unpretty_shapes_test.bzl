"""Analysis tests of `rust_unpretty_aspect`."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("//rust:defs.bzl", "rust_unpretty_aspect")

def _has_unpretty_outputs(target):
    return hasattr(target[OutputGroupInfo], "rust_unpretty")

def _expanded_test_impl(env, target):
    env.expect.that_bool(
        _has_unpretty_outputs(target),
        expr = "{} has an unpretty output group".format(target.label),
    ).equals(True)

def _expanded_test(name):
    analysis_test(
        name = name,
        impl = _expanded_test_impl,
        target = ":lib",
        extra_target_under_test_aspects = [rust_unpretty_aspect],
    )

def _skipped_test_impl(env, target):
    env.expect.that_bool(
        _has_unpretty_outputs(target),
        expr = "{}, tagged `no-unpretty`, has an unpretty output group".format(target.label),
    ).equals(False)

def _skipped_test(name):
    analysis_test(
        name = name,
        impl = _skipped_test_impl,
        target = ":skipped",
        extra_target_under_test_aspects = [rust_unpretty_aspect],
    )

def unpretty_shapes_test_suite(name):
    """Tests of which targets `rust_unpretty_aspect` runs on.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _expanded_test,
            _skipped_test,
        ],
    )
