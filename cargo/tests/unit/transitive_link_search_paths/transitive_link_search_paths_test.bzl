"""Unittests for rust rules."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_common", "rust_library", "rust_proc_macro")

def _define_dep_targets(name):
    util.helper_target(
        cargo_build_script,
        name = name + "_proc_macro_build_script",
        srcs = ["proc_macro_build.rs"],
        edition = "2018",
    )

    util.helper_target(
        rust_proc_macro,
        name = name + "_proc_macro",
        srcs = ["proc_macro.rs"],
        crate_name = "proc_macro",
        edition = "2018",
        deps = [name + "_proc_macro_build_script"],
    )

    util.helper_target(
        cargo_build_script,
        name = name + "_dep_build_script",
        srcs = ["dep_build.rs"],
        edition = "2018",
    )

    util.helper_target(
        rust_library,
        name = name + "_dep",
        srcs = ["dep.rs"],
        crate_name = "dep",
        edition = "2018",
        proc_macro_deps = [name + "_proc_macro"],
        deps = [name + "_dep_build_script"],
    )

def _transitive_link_search_paths_test_impl(env, target):
    link_search_path_files = target[rust_common.dep_info].link_search_path_files.to_list()
    link_search_path_basenames = [f.basename for f in link_search_path_files]

    # Checks that this contains the dep build script, but not the build script
    # of the dep of the proc_macro.
    env.expect.that_collection(link_search_path_basenames).contains_exactly([
        env.ctx.attr.expected,
    ])

def _transitive_link_search_paths_test(name):
    _define_dep_targets(name)

    analysis_test(
        name = name,
        impl = _transitive_link_search_paths_test_impl,
        target = name + "_dep",
        attrs = {
            "expected": attr.string(mandatory = True),
        },
        attr_values = {
            "expected": name + "_dep_build_script.linksearchpaths",
        },
    )

def _transitive_out_dir_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")
    action.inputs().contains_predicate(
        matching.file_basename_equals(env.ctx.attr.expected),
    )

def _transitive_out_dir_test(name):
    _define_dep_targets(name)

    util.helper_target(
        rust_binary,
        name = name + "_bin",
        srcs = ["bin.rs"],
        edition = "2018",
        deps = [name + "_dep"],
    )

    analysis_test(
        name = name,
        impl = _transitive_out_dir_test_impl,
        target = name + "_bin",
        attrs = {
            "expected": attr.string(mandatory = True),
        },
        attr_values = {
            "expected": name + "_dep_build_script.out_dir",
        },
    )

def transitive_link_search_paths_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _transitive_link_search_paths_test,
            _transitive_out_dir_test,
        ],
    )
