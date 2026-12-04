"""Unit tests for semver.bzl."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")

# buildifier: disable=bzl-visibility
load("//rust/private:semver.bzl", "semver")

def _semver_basic_test_impl(env):
    # Test basic semver parsing
    result = semver("1.2.3")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(2)
    env.expect.that_int(result.patch).equals(3)
    env.expect.that_str(result.pre).equals(None)
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("1.2.3")

    # Test with zeros
    result = semver("0.0.0")
    env.expect.that_int(result.major).equals(0)
    env.expect.that_int(result.minor).equals(0)
    env.expect.that_int(result.patch).equals(0)
    env.expect.that_str(result.pre).equals(None)
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("0.0.0")

    # Test larger version numbers
    result = semver("10.20.30")
    env.expect.that_int(result.major).equals(10)
    env.expect.that_int(result.minor).equals(20)
    env.expect.that_int(result.patch).equals(30)
    env.expect.that_str(result.pre).equals(None)
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("10.20.30")

def _semver_basic_test(name):
    unit_test(
        name = name,
        impl = _semver_basic_test_impl,
    )

def _semver_with_pre_test_impl(env):
    # Test semver with pre-release
    result = semver("1.2.3-rc4")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(2)
    env.expect.that_int(result.patch).equals(3)
    env.expect.that_str(result.pre).equals("rc4")
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("1.2.3-rc4")

    # Test semver with alpha pre-release
    result = semver("2.0.0-alpha")
    env.expect.that_int(result.major).equals(2)
    env.expect.that_int(result.minor).equals(0)
    env.expect.that_int(result.patch).equals(0)
    env.expect.that_str(result.pre).equals("alpha")
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("2.0.0-alpha")

    # Test semver with beta pre-release with dot-separated identifier
    result = semver("1.5.0-beta.1")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(5)
    env.expect.that_int(result.patch).equals(0)
    env.expect.that_str(result.pre).equals("beta.1")
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("1.5.0-beta.1")

    # Test semver with nightly pre-release
    result = semver("1.70.0-nightly")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(70)
    env.expect.that_int(result.patch).equals(0)
    env.expect.that_str(result.pre).equals("nightly")
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("1.70.0-nightly")

def _semver_with_pre_test(name):
    unit_test(
        name = name,
        impl = _semver_with_pre_test_impl,
    )

def _semver_with_build_test_impl(env):
    # Plain build metadata, no pre-release.
    result = semver("1.0.0+20130313144700")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(0)
    env.expect.that_int(result.patch).equals(0)
    env.expect.that_str(result.pre).equals(None)
    env.expect.that_str(result.build).equals("20130313144700")
    env.expect.that_str(result.str).equals("1.0.0+20130313144700")

    # Build metadata with dot-separated identifiers (a real semver 2.0 example).
    result = semver("1.0.0+exp.sha.5114f85")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(0)
    env.expect.that_int(result.patch).equals(0)
    env.expect.that_str(result.pre).equals(None)
    env.expect.that_str(result.build).equals("exp.sha.5114f85")

    # Pre-release AND build metadata.
    result = semver("1.0.0-beta+exp.sha.5114f85")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(0)
    env.expect.that_int(result.patch).equals(0)
    env.expect.that_str(result.pre).equals("beta")
    env.expect.that_str(result.build).equals("exp.sha.5114f85")
    env.expect.that_str(result.str).equals("1.0.0-beta+exp.sha.5114f85")

    # Dotted pre-release AND build metadata.
    result = semver("1.2.3-rc.4+build.42")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(2)
    env.expect.that_int(result.patch).equals(3)
    env.expect.that_str(result.pre).equals("rc.4")
    env.expect.that_str(result.build).equals("build.42")

    # Build metadata may itself contain `-` — only the first `+` is the
    # separator; once we're in build metadata, `-` is just a content char.
    result = semver("1.0.0+sha-abcdef")
    env.expect.that_str(result.pre).equals(None)
    env.expect.that_str(result.build).equals("sha-abcdef")

def _semver_with_build_test(name):
    unit_test(
        name = name,
        impl = _semver_with_build_test_impl,
    )

def _semver_edge_cases_test_impl(env):
    # Trailing dash: partition keeps an empty pre-release rather than None,
    # since the `-` separator was present.
    result = semver("1.2.3-")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(2)
    env.expect.that_int(result.patch).equals(3)
    env.expect.that_str(result.pre).equals("")
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("1.2.3-")

    # Trailing plus: similarly, empty build rather than None.
    result = semver("1.2.3+")
    env.expect.that_str(result.pre).equals(None)
    env.expect.that_str(result.build).equals("")
    env.expect.that_str(result.str).equals("1.2.3+")

    # Multiple dashes inside the pre-release: only the first `-` is the
    # separator, so the rest are part of the pre-release identifier.
    result = semver("1.2.3-alpha-test")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(2)
    env.expect.that_int(result.patch).equals(3)
    env.expect.that_str(result.pre).equals("alpha-test")
    env.expect.that_str(result.build).equals(None)
    env.expect.that_str(result.str).equals("1.2.3-alpha-test")

def _semver_edge_cases_test(name):
    unit_test(
        name = name,
        impl = _semver_edge_cases_test_impl,
    )

def _semver_real_world_examples_test_impl(env):
    # A representative sample of versions we ship `rust_toolchain` against.
    for version_str, expected_minor in [
        ("1.54.0", 54),
        ("1.70.0", 70),
        ("1.80.0", 80),
        ("1.87.0", 87),
        ("1.94.1", 94),
    ]:
        result = semver(version_str)
        env.expect.that_int(result.major).equals(1)
        env.expect.that_int(result.minor).equals(expected_minor)
        env.expect.that_str(result.pre).equals(None)
        env.expect.that_str(result.build).equals(None)
        env.expect.that_str(result.str).equals(version_str)

    # Rust pre-release / nightly shapes that flow through `rust_toolchain`
    # when the version embeds a channel marker rather than a `channel/date`
    # tuple (which is handled separately, before `semver()` is called).
    result = semver("1.87.0-nightly")
    env.expect.that_int(result.major).equals(1)
    env.expect.that_int(result.minor).equals(87)
    env.expect.that_str(result.pre).equals("nightly")

    result = semver("1.87.0-beta.1")
    env.expect.that_str(result.pre).equals("beta.1")

def _semver_real_world_examples_test(name):
    unit_test(
        name = name,
        impl = _semver_real_world_examples_test_impl,
    )

def semver_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _semver_basic_test,
            _semver_with_pre_test,
            _semver_with_build_test,
            _semver_edge_cases_test,
            _semver_real_world_examples_test,
        ],
    )
