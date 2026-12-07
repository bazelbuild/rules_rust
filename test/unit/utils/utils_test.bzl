""" Unit tests for functions defined in utils.bzl. """

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")

# buildifier: disable=bzl-visibility
load("//rust/private:utils.bzl", "decode_crate_name_as_label_for_testing", "encode_label_as_crate_name", "encode_raw_string_for_testing", "relativize", "should_encode_label_in_crate_name", "substitutions_for_testing")

def _encode_label_as_crate_name_test_impl(env):
    # Typical cases.
    env.expect.that_str(encode_label_as_crate_name("x/y", "z")).equals("x_y_y_x_z")
    env.expect.that_str(encode_label_as_crate_name("some/package", "target")).equals("some_y_package_x_target")

    # Target name includes a character illegal in crate names.
    env.expect.that_str(encode_label_as_crate_name("some/package", "foo/target")).equals("some_y_package_x_foo_y_target")

    # Package/target includes some of the encodings.
    env.expect.that_str(encode_label_as_crate_name("some_y_/package", "target_pd_foo")).equals("some_zy__y_package_x_target_zpd_foo")

    # Some pathological cases: test that round-tripping the encoding works as
    # expected.

    # Label includes a quoted encoding.
    package = "_zpd_"
    target = "target"
    env.expect.that_str(encode_label_as_crate_name(package, target)).equals("_zz_pd__x_target")
    env.expect.that_str(decode_crate_name_as_label_for_testing(encode_label_as_crate_name(package, target))).equals(package + ":" + target)

    package = "x_y_y"
    target = "z"
    env.expect.that_str(encode_label_as_crate_name(package, target)).equals("x_zy_y_x_z")
    env.expect.that_str(decode_crate_name_as_label_for_testing(encode_label_as_crate_name(package, target))).equals(package + ":" + target)

    # Package is identical to a valid encoding already.
    package = "_zz_pd__x_target"
    target = "target"
    env.expect.that_str(encode_label_as_crate_name(package, target)).equals("_zz_z_zpd__zx_target_x_target")
    env.expect.that_str(decode_crate_name_as_label_for_testing(encode_label_as_crate_name(package, target))).equals(package + ":" + target)

def _encode_label_as_crate_name_test(name):
    unit_test(
        name = name,
        impl = _encode_label_as_crate_name_test_impl,
    )

def _substitutions_concatenate_test_impl(env):
    # Every combination of orig + orig, orig + encoded, encoded + orig, and
    # encoded + encoded round trips the encoding successfully.
    all_symbols = [s for pair in substitutions_for_testing for s in pair]
    for s in all_symbols:
        for t in all_symbols:
            concatenated = s + t
            env.expect.that_str(decode_crate_name_as_label_for_testing(encode_raw_string_for_testing(concatenated))).equals(concatenated)

def _substitutions_concatenate_test(name):
    unit_test(
        name = name,
        impl = _substitutions_concatenate_test_impl,
    )

def _encode_raw_string_test_impl(env):
    env.expect.that_str(encode_raw_string_for_testing("some_project:utils")).equals("some_project_x_utils")
    env.expect.that_str(encode_raw_string_for_testing("_zpd_")).equals("_zz_pd_")

    # No surprises in the application of the substitutions, everything is
    # encoded as expected.
    for (orig, encoded) in substitutions_for_testing:
        env.expect.that_str(encode_raw_string_for_testing(orig)).equals(encoded)

def _encode_raw_string_test(name):
    unit_test(
        name = name,
        impl = _encode_raw_string_test_impl,
    )

def _decode_test_impl(env):
    env.expect.that_str(decode_crate_name_as_label_for_testing("some_project_x_utils")).equals("some_project:utils")
    env.expect.that_str(decode_crate_name_as_label_for_testing("_zz_pd_")).equals("_zpd_")

    # No surprises in the application of the substitutions, everything is
    # decoded as expected.
    for (orig, encoded) in substitutions_for_testing:
        env.expect.that_str(decode_crate_name_as_label_for_testing(encoded)).equals(orig)

def _decode_test(name):
    unit_test(
        name = name,
        impl = _decode_test_impl,
    )

def _is_third_party_crate_test_impl(env):
    # A target at the root of the third-party dir is considered third-party:
    env.expect.that_bool(should_encode_label_in_crate_name("some_workspace", Label("//third_party:foo"), "//third_party")).equals(False)

    # Targets in subpackages are detected properly:
    env.expect.that_bool(should_encode_label_in_crate_name("some_workspace", Label("//third_party/serde:serde"), "//third_party")).equals(False)
    env.expect.that_bool(should_encode_label_in_crate_name("some_workspace", Label("//third_party/serde/v1:serde"), "//third_party")).equals(False)

    # Ensure the directory name truly matches, and doesn't just include the
    # third-party dir as a substring (or vice versa).
    env.expect.that_bool(should_encode_label_in_crate_name("some_workspace", Label("//third_party_decoy:thing"), "//third_party")).equals(True)
    env.expect.that_bool(should_encode_label_in_crate_name("some_workspace", Label("//decoy_third_party:thing"), "//third_party")).equals(True)
    env.expect.that_bool(should_encode_label_in_crate_name("some_workspace", Label("//third_:thing"), "//third_party")).equals(True)
    env.expect.that_bool(should_encode_label_in_crate_name("some_workspace", Label("//third_party_decoy/serde:serde"), "//third_party")).equals(True)

    # Targets in rules_rust's repo should never be renamed.
    env.expect.that_bool(should_encode_label_in_crate_name("rules_rust", Label("//some_package:foo"), "//third_party")).equals(False)

def _is_third_party_crate_test(name):
    unit_test(
        name = name,
        impl = _is_third_party_crate_test_impl,
    )

def _relativize_test_impl(env):
    env.expect.that_str(relativize("foo/bar/baz", "foo/bar")).equals("baz")
    env.expect.that_str(relativize("foo/qux", "foo/bar")).equals("../qux")
    env.expect.that_str(relativize("./foo/bar/baz", "foo/bar")).equals("baz")

    # An empty start is the root package: no "../" for it.
    env.expect.that_str(relativize("_solib_k8", "")).equals("_solib_k8")
    env.expect.that_str(relativize("foo/bar", "")).equals("foo/bar")
    env.expect.that_str(relativize("", "foo/bar")).equals("../../")

def _relativize_test(name):
    unit_test(
        name = name,
        impl = _relativize_test_impl,
    )

def utils_test_suite(name):
    """Entry-point macro for utils.bzl unit tests.

    Args:
        name: The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _encode_label_as_crate_name_test,
            _is_third_party_crate_test,
            _substitutions_concatenate_test,
            _encode_raw_string_test,
            _decode_test,
            _relativize_test,
        ],
    )
