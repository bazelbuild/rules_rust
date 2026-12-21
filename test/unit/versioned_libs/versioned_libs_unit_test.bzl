"""Unit tests for getting the link name of a versioned library."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")

# buildifier: disable=bzl-visibility
load("//rust/private:utils.bzl", "get_lib_name_default", "get_lib_name_for_windows")

def _produced_expected_lib_name_test_impl(env):
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.dylib"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.so"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.a"))).equals("python")
    env.expect.that_str(get_lib_name_for_windows(struct(basename = "python.dll"))).equals("python")
    env.expect.that_str(get_lib_name_for_windows(struct(basename = "python.lib"))).equals("python")

    env.expect.that_str(get_lib_name_default(struct(basename = "libpython3.dylib"))).equals("python3")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython3.8.dylib"))).equals("python3.8")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython3.a"))).equals("python3")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython3.8.a"))).equals("python3.8")

    env.expect.that_str(get_lib_name_for_windows(struct(basename = "python38.dll"))).equals("python38")
    env.expect.that_str(get_lib_name_for_windows(struct(basename = "python38m.dll"))).equals("python38m")

    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.so.3"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.so.3.8"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.so.3.8.0"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.a.3"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.a.3.8"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython.a.3.8.0"))).equals("python")
    env.expect.that_str(get_lib_name_default(struct(basename = "libpython-3.8.0.so.3.8.0"))).equals("python-3.8.0")

def _produced_expected_lib_name_test(name):
    unit_test(
        name = name,
        impl = _produced_expected_lib_name_test_impl,
    )

def versioned_libs_unit_test_suite(name):
    """Unit tests for getting the link name of a versioned library.

    Args:
        name: the test suite name
    """
    test_suite(
        name = name,
        tests = [
            _produced_expected_lib_name_test,
        ],
    )
