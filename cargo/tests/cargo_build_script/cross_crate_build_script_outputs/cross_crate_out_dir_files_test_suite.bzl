"""Unit tests for transitive OUT_DIR interactions."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_library")
load(
    "//test/unit:common.bzl",
    "assert_action_mnemonic",
    "get_bin_dir_from_action",
)

def _transitive_out_dir_subst_test_impl(ctx):
    """Verify one --subst entry for the output root of the transitive build script out_dirs."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    action = tut.actions[0]
    assert_action_mnemonic(env, action, "Rustc")

    # Both build scripts are in the same configuration, so they share one output root.
    root_substs = [
        action.argv[i + 1]
        for i in range(len(action.argv) - 1)
        if action.argv[i] == "--subst" and action.argv[i + 1].startswith("bazel-out/")
    ]
    asserts.equals(env, 1, len(root_substs), "--subst entries for output roots: {}".format(root_substs))
    key, _, value = root_substs[0].partition("=")
    asserts.true(env, key.endswith("/bin"), "Expected an output root key, got '{}'".format(key))

    # The key keeps the build scripts' configuration. The value is the action's own
    # output root, which is `bazel-out/cfg/bin` under path mapping and the key itself
    # otherwise.
    asserts.equals(env, get_bin_dir_from_action(action), value)

    return analysistest.end(env)

_transitive_out_dir_subst_test = analysistest.make(
    _transitive_out_dir_subst_test_impl,
    doc = """\
Test that `--subst` values were passed as they are used to dereference command line
files that point to the OUT_DIR of a transitive cargo_build_script dependencies. `--subst`
is an implementation detail but as build script flags are written to a file, a starlark
unit test cannot test this. Instead the combination of a successfully built target and the
tests here provide sufficient regression testing.
""",
)

def cross_crate_out_dir_files_test_suite(name):
    """Test suite for cross-crate build script output directory resolution.

    Args:
        name: Name of the test suite.
    """
    cargo_build_script(
        name = "lib_build_script",
        srcs = ["lib_build.rs"],
        tags = ["manual"],
    )

    rust_library(
        name = "lib",
        srcs = ["lib.rs"],
        deps = [":lib_build_script"],
        tags = ["manual"],
    )

    cargo_build_script(
        name = "bin_link_build_script",
        srcs = ["bin_link_build.rs"],
        tags = ["manual"],
    )

    rust_binary(
        name = "bin_link",
        srcs = ["bin.rs"],
        deps = [
            ":bin_link_build_script",
            ":lib",
        ],
        tags = ["manual"],
    )

    _transitive_out_dir_subst_test(
        name = "transitive_out_dir_subst_test",
        target_under_test = ":bin_link",
    )

    native.test_suite(
        name = name,
        tests = [
            ":transitive_out_dir_subst_test",
        ],
    )
