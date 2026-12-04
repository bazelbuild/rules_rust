"""Unittest to verify compile_data (attribute) propagation"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("//rust:defs.bzl", "rust_common", "rust_doc", "rust_library", "rust_proc_macro", "rust_test")

def _assert_target_has_compile_data(env, target, expected):
    # Extract compile_data from a target expected to have a `CrateInfo` provider
    crate_info = target[rust_common.crate_info]
    compile_data = [data.short_path for data in crate_info.compile_data.to_list()]

    # Ensure compile data was correctly propagated to the provider
    env.expect.that_collection(compile_data).contains_exactly(expected)

def _compile_data_propagates_to_crate_info_test_impl(env, target):
    _assert_target_has_compile_data(
        env,
        target,
        ["test/unit/compile_data/compile_data.txt"],
    )

def _wrapper_rule_propagates_to_crate_info_test_impl(env, target):
    _assert_target_has_compile_data(
        env,
        target,
        ["test/unit/compile_data/compile_data.txt"],
    )

def _wrapper_rule_propagates_and_joins_compile_data_test_impl(env, target):
    _assert_target_has_compile_data(
        env,
        target,
        [
            "test/unit/compile_data/compile_data.txt",
            "test/unit/compile_data/test_compile_data.txt",
        ],
    )

def _compile_data_propagates_to_rust_doc_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustdoc")

def _transitive_data_not_in_compile_inputs_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").inputs().not_contains_predicate(
        matching.file_basename_equals("transitive_data_dep.txt"),
    )

def _transitive_compile_data_not_in_compile_inputs_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").inputs().not_contains_predicate(
        matching.file_basename_equals("transitive_compile_data_dep.txt"),
    )

def _proc_macro_data_in_compile_inputs_test_impl(env, target):
    env.expect.that_target(target).action_named("Rustc").inputs().contains_predicate(
        matching.file_basename_equals("proc_macro_data_dep.txt"),
    )

def _data_propagates_to_runfiles_test_impl(env, target):
    env.expect.that_target(target).runfiles().contains_predicate(
        matching.str_endswith("transitive_data_dep.txt"),
    )

def _define_test_targets():
    rust_library(
        name = "compile_data",
        srcs = ["compile_data.rs"],
        compile_data = ["compile_data.txt"],
        edition = "2018",
    )

    rust_test(
        name = "compile_data_unit_test",
        crate = ":compile_data",
    )

    rust_test(
        name = "test_compile_data_unit_test",
        compile_data = ["test_compile_data.txt"],
        crate = ":compile_data",
        rustc_flags = ["--cfg=test_compile_data"],
    )

    rust_library(
        name = "compile_data_env",
        srcs = ["compile_data_env.rs"],
        compile_data = ["compile_data.txt"],
        rustc_env = {
            "COMPILE_DATA_PATH": "$(execpath :compile_data.txt)",
        },
        edition = "2018",
    )

    rust_doc(
        name = "compile_data_env_rust_doc",
        crate = ":compile_data_env",
    )

    write_file(
        name = "generated_compile_data",
        out = "generated.txt",
        content = ["generated compile data contents", ""],
        newline = "unix",
    )

    rust_library(
        name = "compile_data_gen",
        srcs = ["compile_data_gen.rs"],
        compile_data = [":generated.txt"],
        edition = "2021",
    )

    rust_test(
        name = "compile_data_gen_unit_test",
        crate = ":compile_data_gen",
    )

    write_file(
        name = "generated_src",
        out = "generated.rs",
        content = ["pub const GENERATED: &str = \"generated\";", ""],
        newline = "unix",
    )

    rust_library(
        name = "compile_data_gen_srcs",
        srcs = ["compile_data_gen_srcs.rs", ":generated.rs"],
        compile_data = ["compile_data.txt"],
        edition = "2021",
    )

    rust_test(
        name = "compile_data_gen_srcs_unit_test",
        crate = ":compile_data_gen_srcs",
    )

    write_file(
        name = "transitive_data_dep_file",
        out = "transitive_data_dep.txt",
        content = ["transitive data dep", ""],
        newline = "unix",
    )

    write_file(
        name = "lib_with_data_src",
        out = "lib_with_data.rs",
        content = ["pub fn hello() {}", ""],
        newline = "unix",
    )

    rust_library(
        name = "lib_with_data",
        srcs = [":lib_with_data.rs"],
        data = [":transitive_data_dep.txt"],
        edition = "2021",
    )

    write_file(
        name = "lib_depending_on_data_src",
        out = "lib_depending_on_data.rs",
        content = ["extern crate lib_with_data;", ""],
        newline = "unix",
    )

    rust_library(
        name = "lib_depending_on_data",
        srcs = [":lib_depending_on_data.rs"],
        deps = [":lib_with_data"],
        edition = "2021",
    )

    write_file(
        name = "transitive_compile_data_dep_file",
        out = "transitive_compile_data_dep.txt",
        content = ["transitive compile data dep", ""],
        newline = "unix",
    )

    write_file(
        name = "lib_with_compile_data_src",
        out = "lib_with_compile_data.rs",
        content = ["pub fn hello() {}", ""],
        newline = "unix",
    )

    rust_library(
        name = "lib_with_compile_data",
        srcs = [":lib_with_compile_data.rs"],
        compile_data = [":transitive_compile_data_dep.txt"],
        edition = "2021",
    )

    write_file(
        name = "lib_depending_on_compile_data_src",
        out = "lib_depending_on_compile_data.rs",
        content = ["extern crate lib_with_compile_data;", ""],
        newline = "unix",
    )

    rust_library(
        name = "lib_depending_on_compile_data",
        srcs = [":lib_depending_on_compile_data.rs"],
        deps = [":lib_with_compile_data"],
        edition = "2021",
    )

    rust_proc_macro(
        name = "proc_macro_with_data",
        srcs = ["proc_macro_with_data.rs"],
        data = ["proc_macro_data_dep.txt"],
        edition = "2021",
    )

    rust_library(
        name = "lib_depending_on_proc_macro",
        srcs = ["lib_depending_on_proc_macro.rs"],
        proc_macro_deps = [":proc_macro_with_data"],
        edition = "2021",
    )

def _compile_data_propagates_to_crate_info_test(name):
    analysis_test(
        name = name,
        impl = _compile_data_propagates_to_crate_info_test_impl,
        target = ":compile_data",
    )

def _wrapper_rule_propagates_to_crate_info_test(name):
    analysis_test(
        name = name,
        impl = _wrapper_rule_propagates_to_crate_info_test_impl,
        target = ":compile_data_unit_test",
    )

def _wrapper_rule_propagates_and_joins_compile_data_test(name):
    analysis_test(
        name = name,
        impl = _wrapper_rule_propagates_and_joins_compile_data_test_impl,
        target = ":test_compile_data_unit_test",
    )

def _compile_data_propagates_to_rust_doc_test(name):
    analysis_test(
        name = name,
        impl = _compile_data_propagates_to_rust_doc_test_impl,
        target = ":compile_data_env_rust_doc",
    )

def _transitive_data_not_in_compile_inputs_test(name):
    analysis_test(
        name = name,
        impl = _transitive_data_not_in_compile_inputs_test_impl,
        target = ":lib_depending_on_data",
    )

def _transitive_compile_data_not_in_compile_inputs_test(name):
    analysis_test(
        name = name,
        impl = _transitive_compile_data_not_in_compile_inputs_test_impl,
        target = ":lib_depending_on_compile_data",
    )

def _data_propagates_to_runfiles_test(name):
    analysis_test(
        name = name,
        impl = _data_propagates_to_runfiles_test_impl,
        target = ":lib_depending_on_data",
    )

def _proc_macro_data_in_compile_inputs_test(name):
    analysis_test(
        name = name,
        impl = _proc_macro_data_in_compile_inputs_test_impl,
        target = ":lib_depending_on_proc_macro",
    )

def compile_data_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    _define_test_targets()

    test_suite(
        name = name,
        tests = [
            _compile_data_propagates_to_crate_info_test,
            _wrapper_rule_propagates_to_crate_info_test,
            _wrapper_rule_propagates_and_joins_compile_data_test,
            _compile_data_propagates_to_rust_doc_test,
            _transitive_data_not_in_compile_inputs_test,
            _transitive_compile_data_not_in_compile_inputs_test,
            _data_propagates_to_runfiles_test,
            _proc_macro_data_in_compile_inputs_test,
        ],
    )
