"""Unit tests for transitive OUT_DIR interactions."""

load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:common_settings.bzl", "string_flag")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_library")
load("//rust:rust_common.bzl", "BuildInfo")

def _has_out_dir_binding(argv, flag_name, out_dir_name):
    """Return True if a flag file is paired with its producer's output directory."""
    for i in range(len(argv) - 2):
        if argv[i] == "--arg-file-out-dir" and argv[i + 1].endswith(flag_name) and argv[i + 2].endswith(out_dir_name):
            return True
    return False

def _transitive_out_dir_subst_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    argv = action.actual.argv

    for flag_name, out_dir_name in [
        ("lib_build_script.linksearchpaths", "lib_build_script.out_dir"),
        ("bin_link_build_script.linkflags", "bin_link_build_script.out_dir"),
    ]:
        env.expect.where(
            detail = "Expected '{}' bound to '{}'".format(flag_name, out_dir_name),
        ).that_bool(_has_out_dir_binding(argv, flag_name, out_dir_name)).equals(True)

    # OUT_DIR paths must not occur in substitution keys: keys are strings and
    # cannot be normalized by Bazel's File-based path mapping.
    for i in range(len(argv) - 1):
        if argv[i] == "--subst":
            key = argv[i + 1].split("=", 1)[0]
            env.expect.where(
                detail = "Expected --subst key '{}' not to contain 'bazel-out/'".format(key),
            ).that_bool("bazel-out/" in key).equals(False)

def _archive_configuration_impl(_settings, attr):
    return {str(Label(":archive")): attr.archive}

_archive_configuration = transition(
    implementation = _archive_configuration_impl,
    inputs = [],
    outputs = [str(Label(":archive"))],
)

def _configured_script_impl(ctx):
    return [ctx.attr.script[BuildInfo], ctx.attr.script[OutputGroupInfo]]

_configured_script = rule(
    implementation = _configured_script_impl,
    cfg = _archive_configuration,
    attrs = {
        "archive": attr.string(mandatory = True),
        "script": attr.label(providers = [BuildInfo], mandatory = True),
        "_allowlist_function_transition": attr.label(default = Label("//tools/allowlists/function_transition_allowlist")),
    },
)

def _define_shared_targets():
    util.helper_target(
        cargo_build_script,
        name = "lib_build_script",
        srcs = ["lib_build.rs"],
        deps = ["//cargo/tests/cargo_build_script/build_script_native_libs"],
    )

    util.helper_target(
        rust_library,
        name = "lib",
        srcs = ["lib.rs"],
        deps = [":lib_build_script"],
    )

    util.helper_target(
        cargo_build_script,
        name = "bin_link_build_script",
        srcs = ["bin_link_build.rs"],
    )

    util.helper_target(
        rust_binary,
        name = "bin_link",
        srcs = ["bin.rs"],
        deps = [
            ":bin_link_build_script",
            ":lib",
        ],
    )

def _transitive_out_dir_subst_test(name):
    analysis_test(
        name = name,
        impl = _transitive_out_dir_subst_test_impl,
        target = ":bin_link",
    )

def _transitive_out_dir_build_test(name):
    build_test(
        name = name,
        targets = [":bin_link"],
    )

def _multi_configuration_out_dir_build_test(name):
    # One build script is configured twice in the final dependency graph. Each
    # generated search path must retain the directory of its own configuration.
    string_flag(name = "archive", build_setting_default = "first")
    native.config_setting(name = "first_archive", flag_values = {":archive": "first"})
    util.helper_target(
        cargo_build_script,
        name = "multi_configuration_script",
        srcs = ["lib_build.rs"],
        deps = ["//cargo/tests/cargo_build_script/build_script_native_libs"],
        build_script_env = select({
            ":first_archive": {"OUT_DIR_TEST_ARCHIVE": "first"},
            "//conditions:default": {"OUT_DIR_TEST_ARCHIVE": "second"},
        }),
    )
    for archive in ["first", "second"]:
        util.helper_target(
            _configured_script,
            name = archive + "_script",
            script = ":multi_configuration_script",
            archive = archive,
        )
        util.helper_target(
            rust_library,
            name = archive + "_lib",
            srcs = ["lib.rs"],
            deps = [":" + archive + "_script"],
        )
    util.helper_target(
        cargo_build_script,
        name = "multi_link_script",
        srcs = ["multi_link_build.rs"],
    )
    util.helper_target(
        rust_binary,
        name = "multi_configuration_link",
        srcs = ["bin.rs"],
        deps = [":multi_link_script", ":first_lib", ":second_lib"],
    )
    build_test(
        name = name,
        targets = [":multi_configuration_link"],
    )

def cross_crate_out_dir_files_test_suite(name):
    """Test suite for cross-crate build script output directory resolution.

    Args:
        name: Name of the test suite.
    """
    _define_shared_targets()

    test_suite(
        name = name,
        tests = [
            _transitive_out_dir_subst_test,
            _transitive_out_dir_build_test,
            _multi_configuration_out_dir_build_test,
        ],
    )
