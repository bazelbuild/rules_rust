"""Unittest to verify re-exported symbols propagate to downstream crates"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")

def _exports_test_impl(env, target, dependencies, externs):
    action = env.expect.that_target(target).action_named("Rustc")

    # Transitive symbols that get re-exported are expected to be located by a `-Ldependency` flag.
    # The assert below ensures that each dependency flag is passed to the Rustc action. For details see
    # https://doc.rust-lang.org/rustc/command-line-arguments.html#-l-add-a-directory-to-the-library-search-path
    for dep in dependencies:
        action.argv().contains_predicate(
            matching.all(
                matching.str_startswith("-Ldependency"),
                matching.str_endswith(dep),
            ),
        )

    for dep in externs:
        action.argv().contains_predicate(
            matching.str_startswith("--extern={}=".format(dep)),
        )

def _lib_exports_test_impl(env, target):
    # This test is only expected to be used with
    # `//test/unit/exports/lib_c`
    _exports_test_impl(
        env = env,
        target = target,
        dependencies = ["lib_a", "lib_b"],
        externs = ["lib_b"],
    )

def _lib_exports_test(name):
    analysis_test(
        name = name,
        impl = _lib_exports_test_impl,
        target = "//test/unit/exports/lib_c",
    )

def _test_exports_test_impl(env, target):
    # This test is only expected to be used with
    # `//test/unit/exports/lib_c:lib_c_test`
    _exports_test_impl(
        env = env,
        target = target,
        dependencies = ["lib_a", "lib_b"],
        externs = ["lib_b"],
    )

def _test_exports_test(name):
    analysis_test(
        name = name,
        impl = _test_exports_test_impl,
        target = "//test/unit/exports/lib_c:lib_c_test",
    )

def exports_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _lib_exports_test,
            _test_exports_test,
        ],
    )
