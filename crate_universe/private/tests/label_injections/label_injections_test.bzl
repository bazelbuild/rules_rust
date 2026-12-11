"""Unit tests for label injection functions."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")

# buildifier: disable=bzl-visibility
load(
    "//crate_universe/private:common_utils.bzl",
    "sanitize_label_injections",
)

# `sanitize_label_injections` keys at the repo prefix only: keys are the
# canonical repo (e.g. `@@bazel_skylib+`) and values are the apparent repo
# (e.g. `@apparent_repo`). Target portions on either side are dropped on
# ingestion; the Rust pass in `crate_universe/src/config/label_injection.rs`
# performs a substring `replace` of apparent -> canonical over every string in
# an annotation, so any `//pkg:target` the user writes downstream is preserved
# verbatim after the repo prefix is rewritten.

def _sanitize_label_injections_basic_test_impl(env):
    """Test sanitize_label_injections with basic inputs."""

    # Empty input maps to empty output.
    env.expect.that_dict(sanitize_label_injections({})).contains_exactly({})

    # Apparent label without `//`: value is the bare apparent repo; key has
    # no target appended.
    result = sanitize_label_injections({
        Label("@bazel_skylib//lib:paths.bzl"): "@apparent_repo",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.where(
        detail = "Expected canonical key to be a bare repo prefix, got: {}".format(canonical_key),
    ).that_bool("//" not in canonical_key).equals(True)
    env.expect.that_str(result[canonical_key]).equals("@apparent_repo")

    # Apparent label with a full target path: target is stripped from both
    # key (it never had one) and value.
    result = sanitize_label_injections({
        Label("@bazel_skylib//lib:paths.bzl"): "@apparent_repo//different/path:other",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.where(
        detail = "Expected canonical key to be a bare repo prefix, got: {}".format(canonical_key),
    ).that_bool("//" not in canonical_key).equals(True)
    env.expect.that_str(result[canonical_key]).equals("@apparent_repo")

    # Apparent label with package path but no explicit target: still
    # collapses to just the repo prefix.
    result = sanitize_label_injections({
        Label("@bazel_skylib//lib:paths.bzl"): "@apparent_repo//other/path",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.where(
        detail = "Expected canonical key to be a bare repo prefix, got: {}".format(canonical_key),
    ).that_bool("//" not in canonical_key).equals(True)
    env.expect.that_str(result[canonical_key]).equals("@apparent_repo")

def _sanitize_label_injections_basic_test(name):
    unit_test(
        name = name,
        impl = _sanitize_label_injections_basic_test_impl,
    )

def _sanitize_label_injections_multiple_test_impl(env):
    """Test sanitize_label_injections with multiple distinct canonical repos."""

    # Three mappings keyed by three distinct canonical repos. Values are
    # the apparent repo prefix; target portions are dropped.
    result = sanitize_label_injections({
        Label("@bazel_skylib//lib:paths.bzl"): "@my_crates//:tokio",
        Label("@rules_rust//rust:defs.bzl"): "@my_crates//:serde",
        Label("@platforms//os:linux"): "@other_crates//:log",
    })

    env.expect.that_int(len(result)).equals(3)
    env.expect.that_collection(result.values()).contains_exactly([
        "@my_crates",
        "@my_crates",
        "@other_crates",
    ])

    for k in result.keys():
        env.expect.where(
            detail = "Expected canonical key to be a bare repo prefix, got: {}".format(k),
        ).that_bool("//" not in k).equals(True)

def _sanitize_label_injections_multiple_test(name):
    unit_test(
        name = name,
        impl = _sanitize_label_injections_multiple_test_impl,
    )

def _sanitize_label_injections_same_canonical_repo_test_impl(env):
    """Multiple entries mapping the same canonical repo to the same apparent repo dedupe."""

    # Two distinct Label keys that share a canonical repo and point at the
    # same apparent repo collapse to a single entry.
    result = sanitize_label_injections({
        Label("@bazel_skylib//lib:paths.bzl"): "@my_crates//:tokio",
        Label("@bazel_skylib//lib:dicts.bzl"): "@my_crates//:serde",
    })

    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.where(
        detail = "Expected canonical key to be a bare repo prefix, got: {}".format(canonical_key),
    ).that_bool("//" not in canonical_key).equals(True)
    env.expect.that_str(result[canonical_key]).equals("@my_crates")

def _sanitize_label_injections_same_canonical_repo_test(name):
    unit_test(
        name = name,
        impl = _sanitize_label_injections_same_canonical_repo_test_impl,
    )

def _sanitize_label_injections_edge_cases_test_impl(env):
    """Test sanitize_label_injections edge cases."""

    # Root package label is still resolved to its canonical repo prefix.
    result = sanitize_label_injections({
        Label("//:BUILD.bazel"): "@apparent_repo//:new_target",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.where(
        detail = "Expected canonical key to be a bare repo prefix, got: {}".format(canonical_key),
    ).that_bool("//" not in canonical_key).equals(True)
    env.expect.that_str(result[canonical_key]).equals("@apparent_repo")

    # Apparent label with dashes / underscores / nested package: value still
    # collapses to the repo prefix.
    result = sanitize_label_injections({
        Label("@bazel_skylib//lib:paths.bzl"): "@apparent_v2_0//path:target-core",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.where(
        detail = "Expected canonical key to be a bare repo prefix, got: {}".format(canonical_key),
    ).that_bool("//" not in canonical_key).equals(True)
    env.expect.that_str(result[canonical_key]).equals("@apparent_v2_0")

    # Nested canonical package: only the repo prefix survives in the key.
    result = sanitize_label_injections({
        Label("@bazel_skylib//lib/nested:paths.bzl"): "@apparent//shallow:target",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.where(
        detail = "Expected canonical key to be a bare repo prefix, got: {}".format(canonical_key),
    ).that_bool("//" not in canonical_key).equals(True)
    env.expect.that_str(result[canonical_key]).equals("@apparent")

def _sanitize_label_injections_edge_cases_test(name):
    unit_test(
        name = name,
        impl = _sanitize_label_injections_edge_cases_test_impl,
    )

def _sanitize_label_injections_preserves_apparent_test_impl(env):
    """Apparent value is always reduced to the repo prefix the user wrote."""

    # Apparent with full target -> value is just the repo prefix.
    result = sanitize_label_injections({
        Label("@bazel_skylib//original/path:original_target"): "@apparent_repo//new/path:new_target",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.that_str(result[canonical_key]).equals("@apparent_repo")

    # Apparent without a target -> value is the repo prefix verbatim.
    result = sanitize_label_injections({
        Label("@bazel_skylib//original/path:original_target"): "@apparent_repo",
    })
    env.expect.that_int(len(result)).equals(1)
    canonical_key = result.keys()[0]
    env.expect.that_str(result[canonical_key]).equals("@apparent_repo")

def _sanitize_label_injections_preserves_apparent_test(name):
    unit_test(
        name = name,
        impl = _sanitize_label_injections_preserves_apparent_test_impl,
    )

def label_injections_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _sanitize_label_injections_basic_test,
            _sanitize_label_injections_multiple_test,
            _sanitize_label_injections_same_canonical_repo_test,
            _sanitize_label_injections_edge_cases_test,
            _sanitize_label_injections_preserves_apparent_test,
        ],
    )
