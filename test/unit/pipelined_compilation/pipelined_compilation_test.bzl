"""Unittests for rust rules."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//rust:defs.bzl", "rust_binary", "rust_library", "rust_proc_macro")

# buildifier: disable=bzl-visibility
load("//rust/private:semver.bzl", "semver")

# buildifier: disable=bzl-visibility
load("//rust/private:utils.bzl", "metadata_uses_no_codegen")
load("//test/unit:common.bzl", "assert_argv_contains", "assert_list_contains_adjacent_elements", "assert_list_contains_adjacent_elements_not")
load(":wrap.bzl", "wrap")

# These tests are about the metadata action which has rustc killed, on any toolchain.
ENABLE_PIPELINING = {
    str(Label("//rust/settings:pipelined_compilation")): True,
    str(Label("//rust/settings:experimental_use_no_codegen_for_pipelining")): False,
}

# TODO: Fix pipeline compilation on windows
# https://github.com/bazelbuild/rules_rust/issues/3383
_NO_WINDOWS = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

def _second_lib_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    rlib_action = [act for act in tut.actions if act.mnemonic == "Rustc"][0]
    metadata_action = [act for act in tut.actions if act.mnemonic == "RustcMetadata"][0]

    # The metadata action emits the .rmeta; the rlib action writes its own copy elsewhere.
    asserts.true(
        env,
        any([a.startswith("--emit=metadata=") and "/_rmeta_full/" in a for a in rlib_action.argv]),
        "expected Rustc to emit metadata to its own path",
    )
    assert_argv_contains(env, metadata_action, "--emit=dep-info,link,metadata")

    # The metadata action should have a .rmeta as output and the rlib action a .rlib
    path = rlib_action.outputs.to_list()[0].path
    asserts.true(
        env,
        path.endswith(".rlib"),
        "expected Rustc to output .rlib, got " + path,
    )
    path = metadata_action.outputs.to_list()[0].path
    asserts.true(
        env,
        path.endswith(".rmeta"),
        "expected RustcMetadata to output .rmeta, got " + path,
    )

    # Only the action building metadata should contain --rustc-quit-on-rmeta
    assert_list_contains_adjacent_elements_not(env, rlib_action.argv, ["--rustc-quit-on-rmeta", "true"])
    assert_list_contains_adjacent_elements(env, metadata_action.argv, ["--rustc-quit-on-rmeta", "true"])

    # Check that both actions refer to the metadata of :first, not the rlib
    extern_metadata = [arg for arg in metadata_action.argv if arg.startswith("--extern=first=") and "libfirst" in arg and arg.endswith(".rmeta")]
    asserts.true(
        env,
        len(extern_metadata) == 1,
        "did not find a --extern=first=*.rmeta but expected one",
    )
    extern_rlib = [arg for arg in rlib_action.argv if arg.startswith("--extern=first=") and "libfirst" in arg and arg.endswith(".rmeta")]
    asserts.true(
        env,
        len(extern_rlib) == 1,
        "did not find a --extern=first=*.rlib but expected one",
    )

    # Check that the input to both actions is the metadata of :first
    input_metadata = [i for i in metadata_action.inputs.to_list() if i.basename.startswith("libfirst")]
    asserts.true(env, len(input_metadata) == 1, "expected only one libfirst input, found " + str([i.path for i in input_metadata]))
    asserts.true(env, input_metadata[0].extension == "rmeta", "expected libfirst dependency to be rmeta, found " + input_metadata[0].path)
    input_rlib = [i for i in rlib_action.inputs.to_list() if i.basename.startswith("libfirst")]
    asserts.true(env, len(input_rlib) == 1, "expected only one libfirst input, found " + str([i.path for i in input_rlib]))
    asserts.true(env, input_rlib[0].extension == "rmeta", "expected libfirst dependency to be rmeta, found " + input_rlib[0].path)

    return analysistest.end(env)

def _bin_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    bin_action = [act for act in tut.actions if act.mnemonic == "Rustc"][0]

    # Check that no inputs to this binary are .rmeta files.
    metadata_inputs = [i.path for i in bin_action.inputs.to_list() if i.path.endswith(".rmeta")]

    # Filter out toolchain targets. This test intends to only check for rmeta files of `deps`.
    metadata_inputs = [i for i in metadata_inputs if "/lib/rustlib" not in i]

    asserts.false(env, metadata_inputs, "expected no metadata inputs, found " + json.encode_indent(metadata_inputs, indent = " " * 4))

    return analysistest.end(env)

bin_test = analysistest.make(_bin_test_impl, config_settings = ENABLE_PIPELINING)
second_lib_test = analysistest.make(_second_lib_test_impl, config_settings = ENABLE_PIPELINING)

def _rmeta_paths_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_under_test(env).actions
    full = [a for a in actions if a.mnemonic == "Rustc"]
    meta = [a for a in actions if a.mnemonic == "RustcMetadata"]
    asserts.equals(env, 1, len(full))
    asserts.equals(env, 1, len(meta))
    argv = full[0].argv
    asserts.true(
        env,
        any([a.startswith("--emit=metadata=") and "/_rmeta_full/" in a for a in argv]),
        "expected --emit=metadata= under _rmeta_full: %s" % argv,
    )
    shared = [f for f in full[0].outputs.to_list() if f in meta[0].outputs.to_list()]
    asserts.equals(env, [], shared)
    return analysistest.end(env)

rmeta_paths_test = analysistest.make(_rmeta_paths_test_impl, config_settings = ENABLE_PIPELINING)

def _toolchain(channel, version, enabled = True):
    return struct(
        channel = channel,
        version_semver = semver(version) if version else None,
        _experimental_use_no_codegen_for_pipelining = enabled,
    )

def _no_codegen_toolchain_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.true(env, metadata_uses_no_codegen(_toolchain("nightly", "1.85.0"), "rlib"))
    asserts.true(env, metadata_uses_no_codegen(_toolchain("nightly", "1.102.0"), "lib"))

    # Off unless asked for.
    asserts.false(env, metadata_uses_no_codegen(_toolchain("nightly", "1.102.0", enabled = False), "rlib"))

    # `-Zno-codegen` is rejected outside of nightly.
    asserts.false(env, metadata_uses_no_codegen(_toolchain("stable", "1.100.1"), "rlib"))
    asserts.false(env, metadata_uses_no_codegen(_toolchain("beta", "1.101.0"), "rlib"))

    # Older than what was checked, or unknown.
    asserts.false(env, metadata_uses_no_codegen(_toolchain("nightly", "1.84.0"), "rlib"))
    asserts.false(env, metadata_uses_no_codegen(_toolchain("nightly", ""), "rlib"))

    # The flag does not stop these before codegen.
    for crate_type in ["bin", "dylib", "cdylib", "staticlib", "proc-macro"]:
        asserts.false(env, metadata_uses_no_codegen(_toolchain("nightly", "1.102.0"), crate_type))

    return unittest.end(env)

# Which toolchains get `-Zno-codegen`. The actions are tested in
# `//test/unit/channel_transitions/no_codegen_pipelining`, as they need both channels.
no_codegen_toolchain_test = unittest.make(_no_codegen_toolchain_test_impl)

def _pipelined_compilation_test():
    rust_proc_macro(
        name = "my_macro",
        edition = "2021",
        srcs = ["my_macro.rs"],
    )

    rust_library(
        name = "first",
        edition = "2021",
        srcs = ["first.rs"],
    )

    rust_library(
        name = "second",
        edition = "2021",
        srcs = ["second.rs"],
        deps = [":first"],
        proc_macro_deps = [":my_macro"],
    )

    rust_binary(
        name = "bin",
        edition = "2021",
        srcs = ["bin.rs"],
        deps = [":second"],
    )

    second_lib_test(
        name = "second_lib_test",
        target_under_test = ":second",
        target_compatible_with = _NO_WINDOWS,
    )
    bin_test(
        name = "bin_test",
        target_under_test = ":bin",
        target_compatible_with = _NO_WINDOWS,
    )

    rmeta_paths_test(
        name = "rmeta_paths_test",
        target_under_test = ":second",
    )

    no_codegen_toolchain_test(
        name = "no_codegen_toolchain_test",
    )

    return [
        ":second_lib_test",
        ":bin_test",
        ":rmeta_paths_test",
        ":no_codegen_toolchain_test",
    ]

def _rmeta_is_propagated_through_custom_rule_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    # This is the metadata-generating action. It should depend on metadata for the library and, if generate_metadata is set
    # also depend on metadata for 'wrapper'.
    rust_action = [act for act in tut.actions if act.mnemonic == "RustcMetadata"][0]

    metadata_inputs = [i for i in rust_action.inputs.to_list() if i.path.endswith(".rmeta")]
    rlib_inputs = [i for i in rust_action.inputs.to_list() if i.path.endswith(".rlib")]

    seen_wrapper_metadata = False
    seen_to_wrap_metadata = False
    for mi in metadata_inputs:
        if "libwrapper" in mi.path:
            seen_wrapper_metadata = True
        if "libto_wrap" in mi.path:
            seen_to_wrap_metadata = True

    seen_wrapper_rlib = False
    seen_to_wrap_rlib = False
    for ri in rlib_inputs:
        if "libwrapper" in ri.path:
            seen_wrapper_rlib = True
        if "libto_wrap" in ri.path:
            seen_to_wrap_rlib = True

    if ctx.attr.generate_metadata:
        asserts.true(env, seen_wrapper_metadata, "expected dependency on metadata for 'wrapper' but not found")
        asserts.false(env, seen_wrapper_rlib, "expected no dependency on object for 'wrapper' but it was found")
    else:
        asserts.true(env, seen_wrapper_rlib, "expected dependency on object for 'wrapper' but not found")
        asserts.false(env, seen_wrapper_metadata, "expected no dependency on metadata for 'wrapper' but it was found")

    asserts.true(env, seen_to_wrap_metadata, "expected dependency on metadata for 'to_wrap' but not found")
    asserts.false(env, seen_to_wrap_rlib, "expected no dependency on object for 'to_wrap' but it was found")

    return analysistest.end(env)

def _rmeta_is_used_when_building_custom_rule_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    # This is the custom rule invocation of rustc.
    rust_action = [act for act in tut.actions if act.mnemonic == "Rustc"][0]

    # We want to check that the action depends on metadata, regardless of ctx.attr.generate_metadata
    seen_to_wrap_rlib = False
    seen_to_wrap_rmeta = False
    for act in rust_action.inputs.to_list():
        if "libto_wrap" in act.path and act.path.endswith(".rlib"):
            seen_to_wrap_rlib = True
        elif "libto_wrap" in act.path and act.path.endswith(".rmeta"):
            seen_to_wrap_rmeta = True

    asserts.true(env, seen_to_wrap_rmeta, "expected dependency on metadata for 'to_wrap' but not found")
    asserts.false(env, seen_to_wrap_rlib, "expected no dependency on object for 'to_wrap' but it was found")

    return analysistest.end(env)

rmeta_is_propagated_through_custom_rule_test = analysistest.make(_rmeta_is_propagated_through_custom_rule_test_impl, attrs = {"generate_metadata": attr.bool()}, config_settings = ENABLE_PIPELINING)
rmeta_is_used_when_building_custom_rule_test = analysistest.make(_rmeta_is_used_when_building_custom_rule_test_impl, config_settings = ENABLE_PIPELINING)

def _rmeta_not_produced_if_pipelining_disabled_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    rust_action = [act for act in tut.actions if act.mnemonic == "RustcMetadata"]
    asserts.true(env, len(rust_action) == 0, "expected no metadata to be produced, but found a metadata action")

    return analysistest.end(env)

rmeta_not_produced_if_pipelining_disabled_test = analysistest.make(_rmeta_not_produced_if_pipelining_disabled_test_impl, config_settings = ENABLE_PIPELINING)

def _disable_pipelining_test():
    rust_library(
        name = "lib",
        srcs = ["custom_rule_test/to_wrap.rs"],
        edition = "2021",
        disable_pipelining = True,
    )
    rmeta_not_produced_if_pipelining_disabled_test(
        name = "rmeta_not_produced_if_pipelining_disabled_test",
        target_under_test = ":lib",
    )

    return [
        ":rmeta_not_produced_if_pipelining_disabled_test",
    ]

def _custom_rule_test(generate_metadata, suffix):
    rust_library(
        name = "to_wrap" + suffix,
        crate_name = "to_wrap",
        srcs = ["custom_rule_test/to_wrap.rs"],
        edition = "2021",
    )
    wrap(
        name = "wrapper" + suffix,
        crate_name = "wrapper",
        target = ":to_wrap" + suffix,
        generate_metadata = generate_metadata,
    )
    rust_library(
        name = "uses_wrapper" + suffix,
        srcs = ["custom_rule_test/uses_wrapper.rs"],
        deps = [":wrapper" + suffix],
        edition = "2021",
    )

    rmeta_is_propagated_through_custom_rule_test(
        name = "rmeta_is_propagated_through_custom_rule_test" + suffix,
        generate_metadata = generate_metadata,
        target_under_test = ":uses_wrapper" + suffix,
        target_compatible_with = _NO_WINDOWS,
    )

    rmeta_is_used_when_building_custom_rule_test(
        name = "rmeta_is_used_when_building_custom_rule_test" + suffix,
        target_under_test = ":wrapper" + suffix,
        target_compatible_with = _NO_WINDOWS,
    )

    return [
        ":rmeta_is_propagated_through_custom_rule_test" + suffix,
        ":rmeta_is_used_when_building_custom_rule_test" + suffix,
    ]

def pipelined_compilation_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    tests = []
    tests.extend(_pipelined_compilation_test())
    tests.extend(_disable_pipelining_test())
    tests.extend(_custom_rule_test(generate_metadata = True, suffix = "_with_metadata"))
    tests.extend(_custom_rule_test(generate_metadata = False, suffix = "_without_metadata"))

    native.test_suite(
        name = name,
        tests = tests,
    )
