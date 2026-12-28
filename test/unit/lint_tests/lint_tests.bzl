"""Unit tests for `rust_clippy_test` and `rustfmt_test`.

One test per rule. Each verifies that with `transitive = True`
the collected marker count matches the dep graph, and that a crate tagged
for opt-out is skipped without breaking propagation to its own deps.
"""

load("@bazel_features//:features.bzl", "bazel_features")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load(
    "//rust:defs.bzl",
    "rust_binary",
    "rust_clippy_test",
    "rust_library",
    "rustfmt_test",
)

# Graph shared by both tests:
#
#   bin  -->  tagged_mid  -->  leaf
#
# `tagged_mid` carries `no_clippy` + `no_rustfmt`. With `transitive = True`
# both `bin` and `leaf` should get markers (2 total); `tagged_mid` is
# skipped but does NOT stop propagation to `leaf`.

_RUNNER_PLATFORM_CONFIG_SETTINGS = {
    "//command_line_option:extra_execution_platforms": [
        str(Label(":macos_aarch64")),
        str(Label(":macos_x86_64")),
    ],
    "//command_line_option:platforms": str(Label(":macos_x86_64")),
}

_RUNNER_PLATFORM_TARGET_COMPATIBLE_WITH = [
    "@platforms//cpu:aarch64",
    "@platforms//os:macos",
] + ([] if bazel_features.toolchains.has_default_test_toolchain_type else ["@platforms//:incompatible"])

def _markers(target):
    raw = target[RunEnvironmentInfo].environment.get("RUST_LINT_TEST_MARKERS", "")
    return [s for s in raw.replace(";", ":").split(":") if s]

def _transitive_count_test_impl(env, target):
    marker_suffix = env.ctx.attr.marker_suffix
    output_group_name = env.ctx.attr.output_group_name
    markers = _markers(target)

    bin_marker = "bin" + marker_suffix
    leaf_marker = "leaf" + marker_suffix
    tagged_marker = "tagged_mid" + marker_suffix

    env.expect.where(
        detail = "Expected 2 '{}' markers, got {}".format(marker_suffix, markers),
    ).that_collection([m for m in markers if m.endswith(marker_suffix)]).has_size(2)
    env.expect.where(
        detail = "Expected top-level bin marker in {}".format(markers),
    ).that_collection(markers).contains_predicate(matching.contains(bin_marker))
    env.expect.where(
        detail = "Expected leaf-through-tagged-crate marker in {}".format(markers),
    ).that_collection(markers).contains_predicate(matching.contains(leaf_marker))
    env.expect.where(
        detail = "Tagged crate should not have produced a marker",
    ).that_collection(markers).not_contains_predicate(matching.contains(tagged_marker))

    # The output group is what `bazel build --output_groups=<name>`
    # drives; without it, only the runner symlink is a default output
    # and the lint aspect never fires under a `build` invocation.
    og_files = getattr(target[OutputGroupInfo], output_group_name).to_list()
    env.expect.where(
        detail = "`{}` output group must match RUST_LINT_TEST_MARKERS".format(output_group_name),
    ).that_collection([f.basename for f in og_files]).contains_exactly([
        m.split("/")[-1]
        for m in markers
    ])

def _runner_file(target):
    executable = target[DefaultInfo].files_to_run.executable
    action = [action for action in target.actions if executable in action.outputs.to_list()][0]
    return action.inputs.to_list()[0]

def _runner_format_test_impl(env, target):
    runner = _runner_file(target)
    executable = target[DefaultInfo].files_to_run.executable

    env.expect.that_str(runner.extension).equals(executable.extension)

    markers = target[RunEnvironmentInfo].environment["RUST_LINT_TEST_MARKERS"]
    separator = ";" if runner.extension == "exe" else ":"
    env.expect.that_int(markers.count(separator)).equals(1)

def _runner_platform_test_impl(env, target):
    runner = _runner_file(target)
    env.expect.where(
        detail = "Expected the test-platform runner, got {}".format(runner.path),
    ).that_bool(runner.path.startswith("bazel-out/macos_x86_64-")).equals(True)

def _define_shared_fixtures():
    util.helper_target(
        rust_library,
        name = "leaf",
        srcs = ["src/lib.rs"],
        crate_name = "leaf",
        crate_root = "src/lib.rs",
        edition = "2021",
    )
    util.helper_target(
        rust_library,
        name = "tagged_mid",
        srcs = ["src/lib.rs"],
        crate_name = "tagged_mid",
        crate_root = "src/lib.rs",
        edition = "2021",
        tags = [
            "no_clippy",
            "no_rustfmt",
        ],
        deps = [":leaf"],
    )
    util.helper_target(
        rust_binary,
        name = "bin",
        srcs = ["src/main.rs"],
        crate_root = "src/main.rs",
        edition = "2021",
        deps = [":tagged_mid"],
    )
    util.helper_target(
        rust_clippy_test,
        name = "clippy_fixture",
        targets = [":bin"],
        transitive = True,
    )
    util.helper_target(
        rustfmt_test,
        name = "rustfmt_fixture",
        targets = [":bin"],
        transitive = True,
    )

def _clippy_transitive_test(name):
    analysis_test(
        name = name,
        impl = _transitive_count_test_impl,
        target = ":clippy_fixture",
        attrs = {
            "marker_suffix": attr.string(mandatory = True),
            "output_group_name": attr.string(mandatory = True),
        },
        attr_values = {
            "marker_suffix": ".clippy.ok",
            "output_group_name": "clippy_checks",
        },
    )

def _rustfmt_transitive_test(name):
    analysis_test(
        name = name,
        impl = _transitive_count_test_impl,
        target = ":rustfmt_fixture",
        attrs = {
            "marker_suffix": attr.string(mandatory = True),
            "output_group_name": attr.string(mandatory = True),
        },
        attr_values = {
            "marker_suffix": ".rustfmt.ok",
            "output_group_name": "rustfmt_checks",
        },
    )

def _clippy_runner_format_test(name):
    analysis_test(
        name = name,
        impl = _runner_format_test_impl,
        target = ":clippy_fixture",
    )

def _rustfmt_runner_format_test(name):
    analysis_test(
        name = name,
        impl = _runner_format_test_impl,
        target = ":rustfmt_fixture",
    )

def _clippy_runner_platform_test(name):
    analysis_test(
        name = name,
        impl = _runner_platform_test_impl,
        target = ":clippy_fixture",
        config_settings = _RUNNER_PLATFORM_CONFIG_SETTINGS,
        attr_values = {
            "target_compatible_with": _RUNNER_PLATFORM_TARGET_COMPATIBLE_WITH,
        },
    )

def _rustfmt_runner_platform_test(name):
    analysis_test(
        name = name,
        impl = _runner_platform_test_impl,
        target = ":rustfmt_fixture",
        config_settings = _RUNNER_PLATFORM_CONFIG_SETTINGS,
        attr_values = {
            "target_compatible_with": _RUNNER_PLATFORM_TARGET_COMPATIBLE_WITH,
        },
    )

def lint_tests_suite(name):
    """Wire up the fixture graph and the lint analysis tests.

    Args:
        name: The name for the enclosing test_suite.
    """
    _define_shared_fixtures()

    test_suite(
        name = name,
        tests = [
            _clippy_transitive_test,
            _rustfmt_transitive_test,
            _clippy_runner_format_test,
            _rustfmt_runner_format_test,
            _clippy_runner_platform_test,
            _rustfmt_runner_platform_test,
        ],
    )
