"""Unit tests for transitive OUT_DIR interactions."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_library")

def _has_out_dir_subst(argv, out_dir_name):
    """Return True if argv has a --subst key=value pair where both sides end with out_dir_name."""
    for i in range(len(argv) - 1):
        if argv[i] != "--subst":
            continue
        parts = argv[i + 1].split("=", 1)
        if len(parts) == 2 and parts[0].endswith(out_dir_name) and parts[1].endswith(out_dir_name):
            return True
    return False

def _transitive_out_dir_subst_test_impl(env, target):
    """Verify --subst entries exist for each transitive build script out_dir."""
    action = env.expect.that_target(target).action_named("Rustc")

    for out_dir_name in [
        "lib_build_script.out_dir",
        "bin_link_build_script.out_dir",
    ]:
        env.expect.where(
            detail = "Expected --subst key=value where both sides end with '{}'".format(out_dir_name),
        ).that_bool(_has_out_dir_subst(action.actual.argv, out_dir_name)).equals(True)

def _transitive_out_dir_subst_test(name):
    """Test that `--subst` values were passed for transitive build script OUT_DIRs.

    `--subst` is an implementation detail used to dereference command line files that
    point to the OUT_DIR of transitive cargo_build_script dependencies. As build script
    flags are written to a file, a Starlark unit test cannot inspect them directly;
    combining a successfully built target with this test provides regression coverage.

    Args:
        name: Name of the test target.
    """
    util.helper_target(
        cargo_build_script,
        name = name + "_lib_build_script",
        srcs = ["lib_build.rs"],
    )

    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        crate_name = "lib",
        deps = [name + "_lib_build_script"],
    )

    util.helper_target(
        cargo_build_script,
        name = name + "_bin_link_build_script",
        srcs = ["bin_link_build.rs"],
    )

    util.helper_target(
        rust_binary,
        name = name + "_bin_link",
        srcs = ["bin.rs"],
        deps = [
            name + "_bin_link_build_script",
            name + "_lib",
        ],
    )

    analysis_test(
        name = name,
        impl = _transitive_out_dir_subst_test_impl,
        target = name + "_bin_link",
    )

def cross_crate_out_dir_files_test_suite(name):
    """Test suite for cross-crate build script output directory resolution.

    Args:
        name: Name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _transitive_out_dir_subst_test,
        ],
    )
