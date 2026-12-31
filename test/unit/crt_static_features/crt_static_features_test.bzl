"""Analysis tests for the C++ features that `+crt-static` turns on for linking Rust rules."""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "feature", "flag_group", "flag_set")
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//rust:defs.bzl", "rust_binary", "rust_shared_library", "rust_test")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

_LINK_ACTIONS = ["c++-link-executable", "c++-link-dynamic-library", "c++-link-nodeps-dynamic-library"]

def _crt_feature(name, lib, enabled):
    return feature(
        name = name,
        enabled = enabled,
        flag_sets = [flag_set(
            actions = _LINK_ACTIONS,
            flag_groups = [flag_group(flags = ["/DEFAULTLIB:" + lib])],
        )],
    )

def _cc_config_impl(ctx):
    # Both platforms get the MSVC CRT features, so the Linux tests show that
    # the features stay off there rather than that the toolchain lacks them.
    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "test-crt",
        host_system_name = "unknown",
        target_system_name = "unknown",
        target_cpu = "unknown",
        target_libc = "unknown",
        compiler = "unknown",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        features = [
            _crt_feature("dynamic_link_msvcrt", "msvcrt.lib", True),
            _crt_feature("static_link_msvcrt", "libcmt.lib", False),
        ],
    )

_cc_config = rule(
    implementation = _cc_config_impl,
    provides = [CcToolchainConfigInfo],
)

def _crt_check(crt):
    def check(ctx):
        env = analysistest.begin(ctx)
        actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "Rustc"]
        asserts.equals(env, 1, len(actions))
        if actions:
            crts = [arg.rpartition("/DEFAULTLIB:")[2] for arg in actions[0].argv if "/DEFAULTLIB:" in arg]
            asserts.equals(env, [crt], crts, "default CRT libraries passed to the linker")
        return analysistest.end(env)

    return check

def _crt_test(crt, platform, flags):
    return analysistest.make(
        _crt_check(crt),
        config_settings = {
            # The mock toolchains cannot execute, so coverage must not build the target.
            "//command_line_option:collect_code_coverage": False,
            "//command_line_option:extra_toolchains": [
                str(Label(":rust_toolchain_" + platform)),
                str(Label(":cc_toolchain_" + platform)),
            ],
            "//command_line_option:platforms": str(Label(":" + platform)),
            str(Label("//rust/settings:extra_rustc_flag")): flags,
        },
    )

_CRT_STATIC = ["-Ctarget-feature=+crt-static"]

# Bazel 7 has no rule initializers, so `crt_static_features` has no Windows default there.
_DEFAULT_STATIC_CRT = "libcmt.lib" if bazel_features.rules.rule_extension_apis_available else "msvcrt.lib"

_windows_static_test = _crt_test(_DEFAULT_STATIC_CRT, "windows", _CRT_STATIC)
_windows_explicit_static_test = _crt_test("libcmt.lib", "windows", _CRT_STATIC)
_windows_opt_out_test = _crt_test("msvcrt.lib", "windows", _CRT_STATIC)
_windows_dynamic_test = _crt_test("msvcrt.lib", "windows", [])
_windows_rustc_flags_static_test = _crt_test(_DEFAULT_STATIC_CRT, "windows", [])

# rustc links the static CRT when any `+crt-static` is set, even before a `-crt-static`.
_windows_rustc_flags_negated_test = _crt_test(_DEFAULT_STATIC_CRT, "windows", _CRT_STATIC)
_windows_negated_test = _crt_test(_DEFAULT_STATIC_CRT, "windows", _CRT_STATIC + ["-Ctarget-feature=-crt-static"])
_windows_negative_test = _crt_test("msvcrt.lib", "windows", ["-Ctarget-feature=-crt-static"])
_windows_split_list_test = _crt_test(_DEFAULT_STATIC_CRT, "windows", ["-C", "target-feature=+avx,+crt-static"])
_windows_underscore_test = _crt_test(_DEFAULT_STATIC_CRT, "windows", ["-Ctarget_feature=+crt-static"])
_linux_static_test = _crt_test("msvcrt.lib", "linux", _CRT_STATIC)

def _define_toolchains(platform, os, triple, binary_ext, dylib_ext, staticlib_ext):
    native.constraint_value(name = platform + "_os", constraint_setting = ":os")
    native.platform(
        name = platform,
        constraint_values = [
            "@platforms//cpu:x86_64",
            "@platforms//os:" + os,
            ":" + platform + "_os",
        ],
    )
    cc_toolchain(
        name = "cc_toolchain_impl_" + platform,
        all_files = ":empty",
        compiler_files = ":empty",
        dwp_files = ":empty",
        linker_files = ":empty",
        objcopy_files = ":empty",
        strip_files = ":empty",
        supports_param_files = 0,
        toolchain_config = ":cc_config",
        toolchain_identifier = "test-crt",
    )
    native.toolchain(
        name = "cc_toolchain_" + platform,
        target_compatible_with = [":" + platform + "_os"],
        toolchain = ":cc_toolchain_impl_" + platform,
        toolchain_type = "@rules_cc//cc:toolchain_type",
    )
    rust_toolchain(
        name = "rust_toolchain_impl_" + platform,
        binary_ext = binary_ext,
        dylib_ext = dylib_ext,
        exec_triple = "x86_64-unknown-linux-gnu",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = staticlib_ext,
        stdlib_linkflags = [],
        target_triple = triple,
    )
    native.toolchain(
        name = "rust_toolchain_" + platform,
        target_compatible_with = [":" + platform + "_os"],
        toolchain = ":rust_toolchain_impl_" + platform,
        toolchain_type = "@rules_rust//rust:toolchain",
    )

def crt_static_features_test_suite(name):
    """Entry-point macro for the `+crt-static` C++ feature tests.

    Args:
        name: test suite name
    """
    native.constraint_setting(name = "os")
    _cc_config(name = "cc_config")
    native.filegroup(name = "empty")
    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for tool in ["mock_rustc", "mock_rustdoc"]:
        write_file(name = tool, out = tool + ".exe", content = [], is_executable = True)
    _define_toolchains("windows", "windows", "x86_64-pc-windows-msvc", ".exe", ".dll", ".lib")
    _define_toolchains("linux", "linux", "x86_64-unknown-linux-gnu", "", ".so", ".a")

    rust_binary(name = "bin", srcs = ["lib.rs"], edition = "2021", tags = ["manual"])
    rust_test(name = "test", srcs = ["lib.rs"], edition = "2021", tags = ["manual"])
    rust_shared_library(name = "shared", srcs = ["lib.rs"], edition = "2021", tags = ["manual"])
    rust_binary(
        name = "bin_rustc_flags",
        srcs = ["lib.rs"],
        edition = "2021",
        rustc_flags = _CRT_STATIC,
        tags = ["manual"],
    )
    rust_binary(
        name = "bin_rustc_flags_negated",
        srcs = ["lib.rs"],
        edition = "2021",
        rustc_flags = ["-Ctarget-feature=-crt-static"],
        tags = ["manual"],
    )
    rust_binary(
        name = "bin_explicit",
        srcs = ["lib.rs"],
        crt_static_features = ["-dynamic_link_msvcrt", "static_link_msvcrt"],
        edition = "2021",
        tags = ["manual"],
    )
    rust_binary(
        name = "bin_opt_out",
        srcs = ["lib.rs"],
        crt_static_features = [],
        edition = "2021",
        tags = ["manual"],
    )

    tests = []
    for target in ["bin", "test", "shared"]:
        for suffix, test in [
            ("windows_static", _windows_static_test),
            ("windows_dynamic", _windows_dynamic_test),
            ("windows_negated", _windows_negated_test),
            ("linux_static", _linux_static_test),
        ]:
            test_name = "{}_{}_test".format(target, suffix)
            test(name = test_name, target_under_test = ":" + target)
            tests.append(":" + test_name)

    _windows_rustc_flags_static_test(name = "bin_rustc_flags_windows_static_test", target_under_test = ":bin_rustc_flags")
    _windows_rustc_flags_negated_test(name = "bin_rustc_flags_windows_negated_test", target_under_test = ":bin_rustc_flags_negated")
    tests += [":bin_rustc_flags_windows_static_test", ":bin_rustc_flags_windows_negated_test"]

    for suffix, test in [
        ("windows_negative", _windows_negative_test),
        ("windows_split_list", _windows_split_list_test),
        ("windows_underscore", _windows_underscore_test),
    ]:
        test(name = "bin_{}_test".format(suffix), target_under_test = ":bin")
        tests.append(":bin_{}_test".format(suffix))

    _windows_explicit_static_test(name = "bin_explicit_windows_static_test", target_under_test = ":bin_explicit")
    _windows_opt_out_test(name = "bin_opt_out_windows_static_test", target_under_test = ":bin_opt_out")
    tests += [":bin_explicit_windows_static_test", ":bin_opt_out_windows_static_test"]

    native.test_suite(name = name, tests = tests)
