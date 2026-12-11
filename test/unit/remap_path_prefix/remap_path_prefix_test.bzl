"""Analysis tests verifying remap_path_prefix flags."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_library")
load("//test/unit:common.bzl", "get_bin_dir_from_action")

def _has_adjacent(items, sequence):
    return any([
        items[i:i + len(sequence)] == sequence
        for i in range(len(items) - len(sequence) + 1)
    ])

def _remap_path_prefix_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    expected = [
        "--remap-path-prefix=${output_base}=.",
        "--remap-path-prefix=${pwd}=.",
        "--remap-path-prefix=${exec_root}=.",
    ]
    env.expect.where(
        detail = "Expected {} in argv {}".format(expected, action.actual.argv),
    ).that_bool(_has_adjacent(action.actual.argv, expected)).equals(True)

def _subst_flags_test_impl(env, target):
    """Verify that process wrapper --subst flags are present."""
    action = env.expect.that_target(target).action_named("Rustc")
    for pair in [
        ["--subst", "pwd=${pwd}"],
        ["--subst", "exec_root=${exec_root}"],
        ["--subst", "output_base=${output_base}"],
    ]:
        env.expect.where(
            detail = "Expected {} in argv {}".format(pair, action.actual.argv),
        ).that_bool(_has_adjacent(action.actual.argv, pair)).equals(True)

def _coverage_remap_path_prefix_test_impl(env, target):
    """Verify a single `--remap-path-prefix` flag covers the bin directory.

    The flag is derived from a `File` via `map_each` so Bazel's path
    mapping (`--experimental_output_paths=strip`) rewrites the
    `<config>` segment to `cfg` before it reaches rustc — one flag
    works for both the path-mapped and un-mapped forms.
    """
    action = env.expect.that_target(target).action_named("Rustc")

    # If the host toolchain does not support coverage (no `llvm_cov` or
    # missing `profiler_builtins`) the instrument-coverage flag will be
    # absent and the remap flag is not expected either.
    if "--codegen=instrument-coverage" not in action.actual.argv:
        return

    bin_dir = get_bin_dir_from_action(action.actual)
    action.contains_at_least_args(["--remap-path-prefix={}/=".format(bin_dir)])

def _no_coverage_remap_path_prefix_test_impl(env, target):
    """Verify the coverage-specific remap flag is absent without coverage."""
    action = env.expect.that_target(target).action_named("Rustc")
    action.not_contains_arg("--codegen=instrument-coverage")

    bin_dir = get_bin_dir_from_action(action.actual)
    action.not_contains_arg("--remap-path-prefix={}/=".format(bin_dir))

def _define_lib(name):
    util.helper_target(
        write_file,
        name = name + "_src",
        out = name + "_lib.rs",
        content = [
            "pub fn hello() {}",
            "",
        ],
    )
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = [":" + name + "_lib.rs"],
        edition = "2021",
    )

def _define_bin(name):
    util.helper_target(
        write_file,
        name = name + "_src",
        out = name + "_bin.rs",
        content = [
            "fn main() {}",
            "",
        ],
    )
    util.helper_target(
        rust_binary,
        name = name + "_bin",
        srcs = [":" + name + "_bin.rs"],
        edition = "2021",
    )

def _remap_path_prefix_lib_test(name):
    _define_lib(name)
    analysis_test(
        name = name,
        impl = _remap_path_prefix_test_impl,
        target = ":" + name + "_lib",
    )

def _remap_path_prefix_bin_test(name):
    _define_bin(name)
    analysis_test(
        name = name,
        impl = _remap_path_prefix_test_impl,
        target = ":" + name + "_bin",
    )

def _subst_flags_lib_test(name):
    _define_lib(name)
    analysis_test(
        name = name,
        impl = _subst_flags_test_impl,
        target = ":" + name + "_lib",
    )

def _subst_flags_bin_test(name):
    _define_bin(name)
    analysis_test(
        name = name,
        impl = _subst_flags_test_impl,
        target = ":" + name + "_bin",
    )

def _coverage_remap_path_prefix_mixed_lib_test(name):
    # A library whose source set contains a generated file — this is the
    # case `transform_sources` is designed for, and the one that
    # previously lost all coverage data because the records pointed at
    # `bazel-out/.../bin/...`.
    util.helper_target(
        write_file,
        name = name + "_inline_src",
        out = name + "_inline.rs",
        content = [
            "pub fn inline() {}",
            "",
        ],
    )
    util.helper_target(
        write_file,
        name = name + "_generated_src",
        out = name + "_generated.rs",
        content = [
            "pub fn generated() {}",
            "",
        ],
    )
    util.helper_target(
        rust_library,
        name = name + "_mixed_lib",
        srcs = [
            ":" + name + "_inline.rs",
            ":" + name + "_generated_src",
        ],
        crate_root = ":" + name + "_inline.rs",
        edition = "2021",
    )
    analysis_test(
        name = name,
        impl = _coverage_remap_path_prefix_test_impl,
        target = ":" + name + "_mixed_lib",
        config_settings = {
            "//command_line_option:collect_code_coverage": True,
        },
    )

def _no_coverage_remap_path_prefix_lib_test(name):
    _define_lib(name)
    analysis_test(
        name = name,
        impl = _no_coverage_remap_path_prefix_test_impl,
        target = ":" + name + "_lib",
        config_settings = {
            "//command_line_option:collect_code_coverage": False,
        },
    )

def remap_path_prefix_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _remap_path_prefix_lib_test,
            _remap_path_prefix_bin_test,
            _subst_flags_lib_test,
            _subst_flags_bin_test,
            _coverage_remap_path_prefix_mixed_lib_test,
            _no_coverage_remap_path_prefix_lib_test,
        ],
    )
