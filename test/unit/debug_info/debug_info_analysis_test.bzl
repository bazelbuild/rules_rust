"""Analysis tests for debug info in cdylib and bin targets."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//rust:defs.bzl", "rust_binary", "rust_shared_library", "rust_test")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")
load(
    "//test/unit:common.bzl",
    "assert_argv_contains",
    "assert_argv_contains_not",
    "assert_argv_contains_prefix",
    "assert_argv_contains_prefix_not",
)

def _pdb_file_test_impl(ctx, expect_pdb_file):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    files = target[DefaultInfo].files.to_list()

    if not expect_pdb_file:
        asserts.equals(env, len(files), 0)
        return analysistest.end(env)

    asserts.equals(env, len(files), 1)
    file = files[0]
    asserts.equals(env, file.extension, "pdb")
    return analysistest.end(env)

def _pdb_file_for_dbg_test_impl(ctx):
    """Test for dbg compilation mode."""
    return _pdb_file_test_impl(ctx, True)

pdb_file_dbg_test = analysistest.make(
    _pdb_file_for_dbg_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
    },
)

def _pdb_file_for_fastbuild_test_impl(ctx):
    """Test for fastbuild compilation mode."""
    return _pdb_file_test_impl(ctx, True)

pdb_file_fastbuild_test = analysistest.make(
    _pdb_file_for_fastbuild_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "fastbuild",
    },
)

def _pdb_file_for_opt_test_impl(ctx):
    """Test for opt compilation mode."""
    return _pdb_file_test_impl(ctx, False)

pdb_file_opt_test = analysistest.make(
    _pdb_file_for_opt_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
    },
)

# Mapping from compilation mode to pdb file test.
pdb_file_tests = {
    "dbg": pdb_file_dbg_test,
    "fastbuild": pdb_file_fastbuild_test,
    "opt": pdb_file_opt_test,
}

def _dsym_folder_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    files = target[DefaultInfo].files.to_list()
    asserts.equals(env, len(files), 1)
    file = files[0]
    asserts.equals(env, file.extension, "dSYM")

    return analysistest.end(env)

dsym_folder_test = analysistest.make(_dsym_folder_test_impl)

# rustc packs debug info into a dSYM on every Apple target, not only macOS, so
# check an iOS target too, through a mock Rust toolchain. The library's toolchain
# still needs a C++ toolchain for iOS, which only a macOS host has. Only the
# library is checked: `bazel coverage` builds a binary under test, which the mock
# rustc cannot do, and both crate types take the same path in rustc.bzl.
dsym_folder_ios_test = analysistest.make(
    _dsym_folder_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label(":ios_mock_toolchain"))],
        "//command_line_option:platforms": str(Label(":ios_arm64")),
    },
)

def _define_ios_mock_toolchain():
    native.platform(
        name = "ios_arm64",
        constraint_values = [
            "@platforms//cpu:aarch64",
            "@platforms//os:ios",
        ],
    )

    rust_toolchain(
        name = "ios_mock_rust_toolchain",
        binary_ext = "",
        dylib_ext = ".dylib",
        exec_triple = "x86_64-unknown-linux-gnu",
        rust_doc = ":ios_mock_rustdoc",
        rust_std = ":ios_mock_std_libs",
        rustc = ":ios_mock_rustc",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "aarch64-apple-ios",
    )

    native.toolchain(
        name = "ios_mock_toolchain",
        target_compatible_with = ["@platforms//os:ios"],
        toolchain = ":ios_mock_rust_toolchain",
        toolchain_type = "@rules_rust//rust:toolchain",
    )

    rust_stdlib_filegroup(
        name = "ios_mock_std_libs",
        srcs = [],
    )

    for tool in ["ios_mock_rustc", "ios_mock_rustdoc"]:
        write_file(
            name = "gen_" + tool,
            out = tool,
            content = [],
            is_executable = True,
        )

def _fission_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    action = None
    for a in target.actions:
        if a.mnemonic == "Rustc":
            action = a
            break
    asserts.true(env, action != None, "Expected to find Rustc action")

    assert_argv_contains(env, action, "--codegen=split-debuginfo=unpacked")
    assert_argv_contains(env, action, "--codegen=debuginfo=full")
    assert_argv_contains_prefix(env, action, "-Zsplit-dwarf-out-dir=")

    # Stripping debuginfo would leave the binary unable to find its .dwo files.
    assert_argv_contains(env, action, "--codegen=strip=none")

    # Verify that the fission directory is in the action outputs.
    outputs = action.outputs.to_list()
    fission_dir_prefix = target.label.name + "_fission"
    found_fission_dir = False
    for out in outputs:
        if out.basename.startswith(fission_dir_prefix):
            found_fission_dir = True
            asserts.true(env, out.is_directory, "Expected fission output to be a directory")
            break
    asserts.true(env, found_fission_dir, "Expected to find fission directory in action outputs")

    # Verify CcInfo contains the debug_context with the dwo files (if CcInfo is provided).
    if CcInfo in target:
        cc_info = target[CcInfo]
        asserts.true(env, hasattr(cc_info, "_debug_context"), "Expected CcInfo to have _debug_context")
        debug_context = cc_info._debug_context
        asserts.true(env, debug_context != None, "Expected _debug_context to be not None")

        dwo_files = debug_context.files.to_list()
        asserts.equals(env, 1, len(dwo_files))
        asserts.true(
            env,
            dwo_files[0].basename.startswith(fission_dir_prefix),
            "Expected dwo file basename to start with %s, got %s" % (fission_dir_prefix, dwo_files[0].basename),
        )

        pic_dwo_files = debug_context.pic_files.to_list()
        asserts.equals(env, 1, len(pic_dwo_files))
        asserts.true(
            env,
            pic_dwo_files[0].basename.startswith(fission_dir_prefix),
            "Expected pic dwo file basename to start with %s, got %s" % (fission_dir_prefix, pic_dwo_files[0].basename),
        )

    return analysistest.end(env)

fission_test = analysistest.make(
    _fission_test_impl,
    config_settings = {
        "//command_line_option:features": ["per_object_debug_info"],
        "//command_line_option:fission": ["yes"],
    },
)

def _no_fission_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    action = None
    for a in target.actions:
        if a.mnemonic == "Rustc":
            action = a
            break
    asserts.true(env, action != None, "Expected to find Rustc action")

    assert_argv_contains_not(env, action, "--codegen=split-debuginfo=unpacked")
    assert_argv_contains_not(env, action, "--codegen=debuginfo=full")
    assert_argv_contains_prefix_not(env, action, "-Zsplit-dwarf-out-dir=")

    # Verify no fission directory in outputs.
    outputs = action.outputs.to_list()
    fission_dir_name = target.label.name + "_fission"
    for out in outputs:
        asserts.true(env, out.basename != fission_dir_name, "Did not expect fission directory in outputs")

    # CcInfo's debug_context should not contain dwo files.
    if CcInfo in target:
        cc_info = target[CcInfo]
        if hasattr(cc_info, "_debug_context") and cc_info._debug_context:
            asserts.equals(env, 0, len(cc_info._debug_context.files.to_list()))
            asserts.equals(env, 0, len(cc_info._debug_context.pic_files.to_list()))

    return analysistest.end(env)

no_fission_test = analysistest.make(
    _no_fission_test_impl,
    config_settings = {
        "//command_line_option:fission": ["no"],
    },
)

# Fission requires `-Zsplit-dwarf-out-dir` which is a nightly-only flag.
# Even though these are analysis tests (which normally don't execute actions),
# `bazel coverage` forces compilation of the `target_under_test`. To prevent
# compilation failures on the stable channel during coverage runs, we restrict
# Fission tests to the nightly channel.
_FISSION_COMPATIBILITY = ["@platforms//os:linux"] + select({
    "//rust/toolchain/channel:nightly": [],
    "//conditions:default": ["@platforms//:incompatible"],
})

# `-Zsplit-dwarf-out-dir` requires nightly. When testing split debug info,
# `skip_fission_for_rust` skips fission on both nightly and non-nightly toolchains.
skip_fission_test = analysistest.make(
    _no_fission_test_impl,
    config_settings = {
        "//command_line_option:features": ["per_object_debug_info"],
        "//command_line_option:fission": ["yes"],
        str(Label("//rust/settings:skip_fission_for_rust")): True,
    },
)

def _not_nightly_fission_error_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "skip_fission_for_rust")
    return analysistest.end(env)

not_nightly_fission_error_test = analysistest.make(
    _not_nightly_fission_error_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:features": ["per_object_debug_info"],
        "//command_line_option:fission": ["yes"],
    },
)

_NOT_NIGHTLY_COMPATIBILITY = ["@platforms//os:linux"] + select({
    "//rust/toolchain/channel:beta": [],
    "//rust/toolchain/channel:stable": [],
    "//conditions:default": ["@platforms//:incompatible"],
})

def debug_info_analysis_test_suite(name):
    """Analysis tests for debug info in cdylib and bin targets.

    Args:
        name: the test suite name
    """
    _define_ios_mock_toolchain()

    rust_shared_library(
        name = "mylib",
        srcs = ["lib.rs"],
        edition = "2018",
    )

    native.filegroup(
        name = "mylib.pdb",
        srcs = [":mylib"],
        output_group = "pdb_file",
    )

    for compilation_mode, pdb_test in pdb_file_tests.items():
        pdb_test(
            name = "lib_pdb_test_{}".format(compilation_mode),
            target_under_test = ":mylib.pdb",
            target_compatible_with = ["@platforms//os:windows"],
        )

    native.filegroup(
        name = "mylib.dSYM",
        srcs = [":mylib"],
        output_group = "dsym_folder",
    )

    dsym_folder_test(
        name = "lib_dsym_test",
        target_under_test = ":mylib.dSYM",
        target_compatible_with = ["@platforms//os:macos"],
    )

    dsym_folder_ios_test(
        name = "lib_dsym_ios_test",
        target_under_test = ":mylib.dSYM",
        target_compatible_with = ["@platforms//os:macos"],
    )

    rust_binary(
        name = "myrustbin",
        srcs = ["main.rs"],
        edition = "2018",
    )

    native.filegroup(
        name = "mybin.pdb",
        srcs = [":myrustbin"],
        output_group = "pdb_file",
    )

    for compilation_mode, pdb_test in pdb_file_tests.items():
        pdb_test(
            name = "bin_pdb_test_{}".format(compilation_mode),
            target_under_test = ":mybin.pdb",
            target_compatible_with = ["@platforms//os:windows"],
        )

    native.filegroup(
        name = "mybin.dSYM",
        srcs = [":myrustbin"],
        output_group = "dsym_folder",
    )

    dsym_folder_test(
        name = "bin_dsym_test",
        target_under_test = ":mybin.dSYM",
        target_compatible_with = ["@platforms//os:macos"],
    )

    rust_test(
        name = "myrusttest",
        srcs = ["test.rs"],
        edition = "2018",
    )

    native.filegroup(
        name = "mytest.pdb",
        srcs = [":myrusttest"],
        output_group = "pdb_file",
        testonly = True,
    )

    for compilation_mode, pdb_test in pdb_file_tests.items():
        pdb_test(
            name = "test_pdb_test_{}".format(compilation_mode),
            target_under_test = ":mytest.pdb",
            target_compatible_with = ["@platforms//os:windows"],
        )

    native.filegroup(
        name = "mytest.dSYM",
        srcs = [":myrusttest"],
        output_group = "dsym_folder",
        testonly = True,
    )

    dsym_folder_test(
        name = "test_dsym_test",
        target_under_test = ":mytest.dSYM",
        target_compatible_with = ["@platforms//os:macos"],
    )

    # Fission tests
    fission_test(
        name = "lib_fission_test",
        target_under_test = ":mylib",
        target_compatible_with = _FISSION_COMPATIBILITY,
    )
    no_fission_test(
        name = "lib_no_fission_test",
        target_under_test = ":mylib",
    )
    skip_fission_test(
        name = "lib_skip_fission_test",
        target_under_test = ":mylib",
        target_compatible_with = _NOT_NIGHTLY_COMPATIBILITY,
    )
    skip_fission_test(
        name = "lib_skip_fission_nightly_test",
        target_under_test = ":mylib",
        target_compatible_with = _FISSION_COMPATIBILITY,
    )
    not_nightly_fission_error_test(
        name = "lib_not_nightly_fission_error_test",
        target_under_test = ":mylib",
        target_compatible_with = _NOT_NIGHTLY_COMPATIBILITY,
    )

    fission_test(
        name = "bin_fission_test",
        target_under_test = ":myrustbin",
        target_compatible_with = _FISSION_COMPATIBILITY,
    )
    no_fission_test(
        name = "bin_no_fission_test",
        target_under_test = ":myrustbin",
    )
    skip_fission_test(
        name = "bin_skip_fission_test",
        target_under_test = ":myrustbin",
        target_compatible_with = _NOT_NIGHTLY_COMPATIBILITY,
    )
    skip_fission_test(
        name = "bin_skip_fission_nightly_test",
        target_under_test = ":myrustbin",
        target_compatible_with = _FISSION_COMPATIBILITY,
    )
    not_nightly_fission_error_test(
        name = "bin_not_nightly_fission_error_test",
        target_under_test = ":myrustbin",
        target_compatible_with = _NOT_NIGHTLY_COMPATIBILITY,
    )

    fission_test(
        name = "test_fission_test",
        target_under_test = ":myrusttest",
        target_compatible_with = _FISSION_COMPATIBILITY,
    )
    no_fission_test(
        name = "test_no_fission_test",
        target_under_test = ":myrusttest",
    )
    skip_fission_test(
        name = "test_skip_fission_test",
        target_under_test = ":myrusttest",
        target_compatible_with = _NOT_NIGHTLY_COMPATIBILITY,
    )
    skip_fission_test(
        name = "test_skip_fission_nightly_test",
        target_under_test = ":myrusttest",
        target_compatible_with = _FISSION_COMPATIBILITY,
    )
    not_nightly_fission_error_test(
        name = "test_not_nightly_fission_error_test",
        target_under_test = ":myrusttest",
        target_compatible_with = _NOT_NIGHTLY_COMPATIBILITY,
    )

    native.test_suite(
        name = name,
        tests = [
            ":lib_dsym_test",
            ":lib_dsym_ios_test",
            ":bin_dsym_test",
            ":test_dsym_test",
            ":lib_fission_test",
            ":lib_no_fission_test",
            ":lib_skip_fission_test",
            ":lib_skip_fission_nightly_test",
            ":lib_not_nightly_fission_error_test",
            ":bin_fission_test",
            ":bin_no_fission_test",
            ":bin_skip_fission_test",
            ":bin_skip_fission_nightly_test",
            ":bin_not_nightly_fission_error_test",
            ":test_fission_test",
            ":test_no_fission_test",
            ":test_skip_fission_test",
            ":test_skip_fission_nightly_test",
            ":test_not_nightly_fission_error_test",
        ] + [
            ":lib_pdb_test_{}".format(compilation_mode)
            for compilation_mode in pdb_file_tests
        ] + [
            ":bin_pdb_test_{}".format(compilation_mode)
            for compilation_mode in pdb_file_tests
        ] + [
            ":test_pdb_test_{}".format(compilation_mode)
            for compilation_mode in pdb_file_tests
        ],
    )
