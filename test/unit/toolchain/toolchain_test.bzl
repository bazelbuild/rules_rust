"""Unit tests for rust toolchains."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_rust_toolchain_test_target_json//:defs.bzl", "TARGET_JSON")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_lto_flag")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")
load("//rust/platform:triple.bzl", "triple")

def _toolchain_specifies_target_triple_test_impl(env, target):
    toolchain_info = target[platform_common.ToolchainInfo]

    env.expect.where(
        detail = "target_json should be None",
    ).that_bool(toolchain_info.target_json == None).equals(True)
    env.expect.that_str(toolchain_info.target_flag_value).equals("toolchain-test-triple")
    env.expect.where(
        detail = "target_triple should equal triple('toolchain-test-triple')",
    ).that_bool(toolchain_info.target_triple == triple("toolchain-test-triple")).equals(True)
    env.expect.that_str(toolchain_info.target_arch).equals("toolchain")

def _toolchain_specifies_target_json_test_impl(env, target):
    toolchain_info = target[platform_common.ToolchainInfo]

    env.expect.where(
        detail = "target_triple should be None",
    ).that_bool(toolchain_info.target_triple == None).equals(True)
    env.expect.that_str(toolchain_info.target_arch).equals("x86_64")

    # The specific name here is not as valuable as identifying that `target_json` is a json file
    expected_basename = "{}.target.json".format(target.label.name)
    env.expect.that_str(toolchain_info.target_json.basename).equals(expected_basename)

    # The value is expected to be to a generated file in bazel-out.
    env.expect.that_str(type(toolchain_info.target_flag_value)).equals("File")
    target_path = toolchain_info.target_flag_value.path
    env.expect.where(
        detail = "target_flag_value.path ({}) should start with 'bazel-out/'".format(target_path),
    ).that_bool(target_path.startswith("bazel-out/")).equals(True)
    expected_suffix = "/bin/{}/{}".format(env.ctx.label.package, expected_basename)
    env.expect.where(
        detail = "target_flag_value.path ({}) should end with '{}'".format(target_path, expected_suffix),
    ).that_bool(target_path.endswith(expected_suffix)).equals(True)

def _toolchain_location_expands_linkflags_impl(env, target):
    toolchain_info = target[platform_common.ToolchainInfo]
    user_link_flags = toolchain_info.stdlib_linkflags.linking_context.linker_inputs.to_list()[0].user_link_flags

    env.expect.that_str(user_link_flags[0]).equals("test:test/unit/toolchain/config.txt")
    env.expect.that_str(user_link_flags[1]).equals("test:sysroot=" + toolchain_info.sysroot)

def _toolchain_location_expands_extra_rustc_flags_impl(env, target):
    toolchain_info = target[platform_common.ToolchainInfo]

    env.expect.that_str(toolchain_info.extra_rustc_flags[0]).equals(
        "extra_rustc_flags:test/unit/toolchain/config.txt",
    )
    env.expect.that_str(toolchain_info.extra_rustc_flags[1]).equals(
        "extra_rustc_flags:sysroot=" + toolchain_info.sysroot,
    )

def _source_files(toolchain_info):
    return [file.short_path for file in toolchain_info.all_files.to_list() if file.is_source]

def _toolchain_stages_rust_std_once_impl(env, target):
    env.expect.that_collection(_source_files(target[platform_common.ToolchainInfo])).not_contains("test/unit/toolchain/config.txt")

def _toolchain_location_expansion_stages_rust_std_impl(env, target):
    env.expect.that_collection(_source_files(target[platform_common.ToolchainInfo])).contains("test/unit/toolchain/config.txt")

def _toolchain_uses_custom_lto_flag_test_impl(env, target):
    toolchain_info = target[platform_common.ToolchainInfo]

    env.expect.that_str(toolchain_info.lto.mode).equals("fat")

def _std_libs_support_srcs_outside_package_test_impl(env, target):
    symlinks = [a for a in target.actions if a.mnemonic == "Symlink"]
    env.expect.that_collection(symlinks).has_size(2)

    rlib_symlink = symlinks[0].outputs.to_list()[0]
    env.expect.that_file(rlib_symlink).short_path_equals(target.label.package + "/core.rlib")

    a_symlink = symlinks[1].outputs.to_list()[0]
    env.expect.that_file(a_symlink).short_path_equals(target.label.package + "/libcore.a")

def _define_shared_targets():
    util.helper_target(
        native.filegroup,
        name = "stdlib_srcs",
        srcs = ["config.txt"],
    )
    util.helper_target(
        rust_stdlib_filegroup,
        name = "std_libs",
        srcs = [":stdlib_srcs"],
    )
    util.helper_target(
        write_file,
        name = "mock_rustc",
        out = "mock_rustc.exe",
        content = [],
        is_executable = True,
    )
    util.helper_target(
        write_file,
        name = "mock_rust_lld",
        out = "mock_rust_lld.exe",
        content = [],
        is_executable = True,
    )
    util.helper_target(
        write_file,
        name = "mock_rustdoc",
        out = "mock_rustdoc.exe",
        content = [],
        is_executable = True,
    )

def _toolchain_specifies_target_triple_test(name):
    util.helper_target(
        rust_toolchain,
        name = name + "_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-none",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        linker = ":mock_rust_lld",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "toolchain-test-triple",
    )
    analysis_test(
        name = name,
        impl = _toolchain_specifies_target_triple_test_impl,
        target = ":" + name + "_toolchain",
    )

def _toolchain_specifies_target_json_test(name):
    util.helper_target(
        rust_toolchain,
        name = name + "_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-none",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        linker = ":mock_rust_lld",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_json = json.encode(TARGET_JSON),
    )
    analysis_test(
        name = name,
        impl = _toolchain_specifies_target_json_test_impl,
        target = ":" + name + "_toolchain",
    )

def _toolchain_specifies_inline_target_json_test(name):
    util.helper_target(
        rust_toolchain,
        name = name + "_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-none",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        linker = ":mock_rust_lld",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_json = json.encode(
            {
                "arch": "x86_64",
                "env": "gnu",
                "llvm-target": "x86_64-unknown-linux-gnu",
                "target-family": ["unix"],
                "target-pointer-width": "64",
            },
        ),
    )
    analysis_test(
        name = name,
        impl = _toolchain_specifies_target_json_test_impl,
        target = ":" + name + "_toolchain",
    )

def _define_location_expand_toolchain(name):
    util.helper_target(
        rust_toolchain,
        name = name + "_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-none",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        linker = ":mock_rust_lld",
        staticlib_ext = ".a",
        stdlib_linkflags = ["test:$(location :stdlib_srcs)", "test:sysroot=$(RUST_SYSROOT)"],  # buildifier: disable=make-location
        extra_rustc_flags = [
            "extra_rustc_flags:$(location :stdlib_srcs)",  # buildifier: disable=make-location
            "extra_rustc_flags:sysroot=$(RUST_SYSROOT)",
        ],
        target_json = json.encode(TARGET_JSON),
    )

def _toolchain_location_expands_linkflags_test(name):
    _define_location_expand_toolchain(name)
    analysis_test(
        name = name,
        impl = _toolchain_location_expands_linkflags_impl,
        target = ":" + name + "_toolchain",
    )

def _toolchain_location_expands_extra_rustc_flags_test(name):
    _define_location_expand_toolchain(name)
    analysis_test(
        name = name,
        impl = _toolchain_location_expands_extra_rustc_flags_impl,
        target = ":" + name + "_toolchain",
    )

def _toolchain_stages_rust_std_once_test(name):
    util.helper_target(
        rust_toolchain,
        name = name + "_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-none",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        linker = ":mock_rust_lld",
        staticlib_ext = ".a",
        stdlib_linkflags = ["test:sysroot=$(RUST_SYSROOT)"],
        target_triple = "toolchain-test-triple",
    )
    analysis_test(
        name = name,
        impl = _toolchain_stages_rust_std_once_impl,
        target = ":" + name + "_toolchain",
    )

def _toolchain_location_expansion_stages_rust_std_test(name):
    _define_location_expand_toolchain(name)
    analysis_test(
        name = name,
        impl = _toolchain_location_expansion_stages_rust_std_impl,
        target = ":" + name + "_toolchain",
    )

def _toolchain_uses_custom_lto_flag_test(name):
    util.helper_target(
        rust_lto_flag,
        name = name + "_fat_lto",
        build_setting_default = "fat",
    )
    util.helper_target(
        rust_toolchain,
        name = name + "_toolchain",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-none",
        lto = ":" + name + "_fat_lto",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        linker = ":mock_rust_lld",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "toolchain-test-triple",
    )
    analysis_test(
        name = name,
        impl = _toolchain_uses_custom_lto_flag_test_impl,
        target = ":" + name + "_toolchain",
    )

def _std_libs_support_srcs_outside_package_test(name):
    util.helper_target(
        rust_stdlib_filegroup,
        name = name + "_std_libs",
        srcs = ["//test/unit/toolchain/subpackage:std_libs_srcs"],
    )
    analysis_test(
        name = name,
        impl = _std_libs_support_srcs_outside_package_test_impl,
        target = ":" + name + "_std_libs",
    )

def toolchain_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    _define_shared_targets()

    test_suite(
        name = name,
        tests = [
            _toolchain_specifies_target_triple_test,
            _toolchain_specifies_target_json_test,
            _toolchain_specifies_inline_target_json_test,
            _toolchain_location_expands_linkflags_test,
            _toolchain_location_expands_extra_rustc_flags_test,
            _toolchain_stages_rust_std_once_test,
            _toolchain_location_expansion_stages_rust_std_test,
            _toolchain_uses_custom_lto_flag_test,
            _std_libs_support_srcs_outside_package_test,
        ],
    )
