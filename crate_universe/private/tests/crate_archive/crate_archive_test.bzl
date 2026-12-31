"""Analysis tests for the `crate_archive` repository rule."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")

def _crate_archive_deletes_cargo_lock_test_impl(env, target):
    # `@rules_rust_test_crate_archive_cargo_lock` is a published `.crate` which
    # ships a `Cargo.lock` at its root and applies a patch editing that
    # `Cargo.lock` (proving it exists when `patch()` runs); `//:srcs` globs the
    # crate's non-build files.
    paths = env.expect.that_collection([
        file.owner.name
        for file in target[DefaultInfo].files.to_list()
    ])

    # The rest of the crate is still there.
    paths.contains_at_least(["Cargo.toml", "src/lib.rs"])

    # The crate's own lockfile is not.
    paths.not_contains("Cargo.lock")

def _crate_archive_deletes_cargo_lock_test(name):
    analysis_test(
        name = name,
        impl = _crate_archive_deletes_cargo_lock_test_impl,
        target = "@rules_rust_test_crate_archive_cargo_lock//:srcs",
    )

def crate_archive_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _crate_archive_deletes_cargo_lock_test,
        ],
    )
