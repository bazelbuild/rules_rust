"""Tests for tools that are copied into a generated sysroot."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_test")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

# buildifier: disable=bzl-visibility
load("//rust/private:sysroot.bzl", "EXPAND_TEMPLATE_KEEPS_BYTES", "install_sysroot_bin")

_TRIPLE = "aarch64-apple-darwin"
_RUST_OBJCOPY = "lib/rustlib/{}/bin/rust-objcopy".format(_TRIPLE)
_RUST_LLD = "lib/rustlib/{}/bin/rust-lld".format(_TRIPLE)
_LLD_WRAPPER = "lib/rustlib/{}/bin/gcc-ld/wasm-ld".format(_TRIPLE)
_LLVM_BESIDE_RUST_OBJCOPY = "lib/rustlib/{}/lib/libLLVM.dylib".format(_TRIPLE)

def _all_bytes_impl(ctx):
    output = ctx.actions.declare_file(ctx.label.name + ".bin")
    ctx.actions.run(
        executable = ctx.executable._generator,
        arguments = [output.path],
        outputs = [output],
        mnemonic = "SysrootBinAllBytes",
    )
    return [DefaultInfo(files = depset([output]))]

_all_bytes = rule(
    doc = "A binary file with every byte value in it, standing in for a tool.",
    implementation = _all_bytes_impl,
    attrs = {
        "_generator": attr.label(
            cfg = "exec",
            default = Label("//test/unit/sysroot_bin:all_bytes_generator"),
            executable = True,
        ),
    },
)

def _sysroot_bin_impl(ctx):
    output = install_sysroot_bin(
        ctx = ctx,
        name = ctx.label.name,
        directory = "bin",
        target = ctx.file.src,
        copy = True,
        symlink_fallback = ctx.attr.symlink_fallback,
    )
    return [DefaultInfo(
        files = depset([output]),
        runfiles = ctx.runfiles([output]),
    )]

_sysroot_bin = rule(
    doc = "Copies a file into a sysroot the way `rust_toolchain` copies `rust-objcopy`.",
    implementation = _sysroot_bin_impl,
    attrs = {
        "src": attr.label(
            allow_single_file = True,
            mandatory = True,
        ),
        "symlink_fallback": attr.bool(
            mandatory = True,
        ),
    },
)

def _current_rust_objcopy_impl(ctx):
    toolchain = ctx.toolchains[str(Label("//rust:toolchain_type"))]
    rust_objcopy = [
        file
        for file in toolchain.all_files.to_list()
        if file.short_path.endswith("/bin/rust-objcopy")
    ]
    if len(rust_objcopy) != 1:
        fail("Expected one `rust-objcopy` in the sysroot of {}, found {}".format(ctx.label, rust_objcopy))

    # The whole sysroot, as a `Rustc` action has it.
    return [DefaultInfo(
        files = depset(rust_objcopy),
        runfiles = ctx.runfiles(transitive_files = toolchain.all_files),
    )]

_current_rust_objcopy = rule(
    doc = "The `rust-objcopy` in the sysroot of the current `rust_toolchain`.",
    implementation = _current_rust_objcopy_impl,
    toolchains = [str(Label("//rust:toolchain_type"))],
)

def _mnemonics_by_sysroot_path(target):
    """Maps each file of a sysroot to the mnemonic of the action creating it."""
    prefix = "/{}/".format(target.label.name)
    mnemonics = {}
    for action in target.actions:
        for output in action.outputs.to_list():
            if prefix in output.short_path:
                mnemonics[output.short_path.split(prefix, 1)[1]] = action.mnemonic
    return mnemonics

def _expect_copied(env, mnemonics, path):
    env.expect.where(
        detail = "{} should be a copy".format(path),
    ).that_str(mnemonics.get(path, "<missing>")).equals("TemplateExpand")

def _expect_symlinked(env, mnemonics, path):
    env.expect.where(
        detail = "{} should be a symlink, got {}".format(path, mnemonics.get(path, "<missing>")),
    ).that_bool("Symlink" in mnemonics.get(path, "<missing>")).equals(True)

def _expect_missing(env, mnemonics, path):
    env.expect.where(
        detail = "{} should not be in the sysroot".format(path),
    ).that_bool(path in mnemonics).equals(False)

def _copy_action_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # Bazel 7 decodes a template as UTF-8 and would damage the file.
    if EXPAND_TEMPLATE_KEEPS_BYTES:
        _expect_copied(env, mnemonics, "bin/all_bytes.bin")
    else:
        _expect_symlinked(env, mnemonics, "bin/all_bytes.bin")

def _copy_action_test(name):
    analysis_test(
        name = name,
        impl = _copy_action_test_impl,
        target = ":copied_bin",
    )

def _copy_without_fallback_test_impl(env, target):
    if EXPAND_TEMPLATE_KEEPS_BYTES:
        _expect_copied(env, _mnemonics_by_sysroot_path(target), "bin/all_bytes.bin")
    else:
        env.expect.that_target(target).failures().contains_predicate(
            matching.contains("has to be copied into the sysroot, which needs Bazel 8 or later"),
        )

def _copy_without_fallback_test(name):
    util.helper_target(
        _sysroot_bin,
        name = name + "_bin",
        src = ":all_bytes",
        symlink_fallback = False,
    )
    analysis_test(
        name = name,
        impl = _copy_without_fallback_test_impl,
        expect_failure = not EXPAND_TEMPLATE_KEEPS_BYTES,
        target = ":" + name + "_bin",
    )

def _rust_objcopy_beside_llvm_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # The library `rustc` itself loads stays where the distribution has it.
    _expect_symlinked(env, mnemonics, "lib/libLLVM.dylib")

    # dyld looks for the library beside the real `rust-objcopy`, so the tool
    # is a real file in the sysroot with the library next to it.
    _expect_symlinked(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)
    if EXPAND_TEMPLATE_KEEPS_BYTES:
        _expect_copied(env, mnemonics, _RUST_OBJCOPY)
    else:
        _expect_symlinked(env, mnemonics, _RUST_OBJCOPY)

def _rust_objcopy_beside_llvm_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        rustc_lib = ":rustc_lib_with_llvm",
    )
    analysis_test(
        name = name,
        impl = _rust_objcopy_beside_llvm_test_impl,
        target = ":" + name + "_toolchain",
    )

def _rust_objcopy_without_llvm_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # Nothing to place beside the tool, so it stays a symlink.
    _expect_symlinked(env, mnemonics, _RUST_OBJCOPY)
    _expect_missing(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)

def _rust_objcopy_without_llvm_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        rustc_lib = ":rustc_lib_without_llvm",
    )
    analysis_test(
        name = name,
        impl = _rust_objcopy_without_llvm_test_impl,
        target = ":" + name + "_toolchain",
    )

def _rust_objcopy_with_llvm_tools_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # `llvm-tools` has the library at the same path. Either one works, and
    # only one of them can be declared.
    _expect_symlinked(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)
    if EXPAND_TEMPLATE_KEEPS_BYTES:
        _expect_copied(env, mnemonics, _RUST_OBJCOPY)
    else:
        _expect_symlinked(env, mnemonics, _RUST_OBJCOPY)

def _rust_objcopy_with_llvm_tools_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        llvm_tools = ":llvm_tools",
        rustc_lib = ":rustc_lib_with_llvm",
    )
    analysis_test(
        name = name,
        impl = _rust_objcopy_with_llvm_tools_test_impl,
        target = ":" + name + "_toolchain",
    )

def _rust_lld_beside_llvm_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # `rust-lld` loads the library from the same directory `rust-objcopy`
    # does, so it is a real file in the sysroot as well.
    _expect_symlinked(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)
    if EXPAND_TEMPLATE_KEEPS_BYTES:
        _expect_copied(env, mnemonics, _RUST_LLD)
    else:
        _expect_symlinked(env, mnemonics, _RUST_LLD)

    # The wrappers run the `rust-lld` one directory up and load no library.
    _expect_symlinked(env, mnemonics, _LLD_WRAPPER)

def _rust_lld_beside_llvm_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        linker = ":mock_linker",
        rustc_lib = ":rustc_lib_with_llvm",
    )
    analysis_test(
        name = name,
        impl = _rust_lld_beside_llvm_test_impl,
        target = ":" + name + "_toolchain",
    )

def _rust_lld_without_rust_objcopy_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # The library is placed for `rust-lld` whether or not the release has a
    # `rust-objcopy`.
    _expect_missing(env, mnemonics, _RUST_OBJCOPY)
    _expect_symlinked(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)
    if EXPAND_TEMPLATE_KEEPS_BYTES:
        _expect_copied(env, mnemonics, _RUST_LLD)
    else:
        _expect_symlinked(env, mnemonics, _RUST_LLD)

def _rust_lld_without_rust_objcopy_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        linker = ":mock_linker",
        rust_objcopy = None,
        rustc_lib = ":rustc_lib_with_llvm",
    )
    analysis_test(
        name = name,
        impl = _rust_lld_without_rust_objcopy_test_impl,
        target = ":" + name + "_toolchain",
    )

def _rust_lld_without_llvm_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # Nothing to place beside the tool, so it stays a symlink.
    _expect_symlinked(env, mnemonics, _RUST_LLD)
    _expect_missing(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)

def _rust_lld_without_llvm_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        linker = ":mock_linker",
        rustc_lib = ":rustc_lib_without_llvm",
    )
    analysis_test(
        name = name,
        impl = _rust_lld_without_llvm_test_impl,
        target = ":" + name + "_toolchain",
    )

def _rust_lld_with_llvm_tools_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # As for `rust-objcopy`, `llvm-tools` has the library at the same path
    # and only one of the two can be declared.
    _expect_symlinked(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)
    if EXPAND_TEMPLATE_KEEPS_BYTES:
        _expect_copied(env, mnemonics, _RUST_LLD)
    else:
        _expect_symlinked(env, mnemonics, _RUST_LLD)

def _rust_lld_with_llvm_tools_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        linker = ":mock_linker",
        llvm_tools = ":llvm_tools",
        rustc_lib = ":rustc_lib_with_llvm",
    )
    analysis_test(
        name = name,
        impl = _rust_lld_with_llvm_tools_test_impl,
        target = ":" + name + "_toolchain",
    )

def _linker_outside_rustlib_test_impl(env, target):
    mnemonics = _mnemonics_by_sysroot_path(target)

    # A linker that is not part of a Rust distribution lands in `bin` and
    # has nothing to do with `libLLVM`.
    _expect_symlinked(env, mnemonics, "bin/mock_ld")
    _expect_missing(env, mnemonics, _LLVM_BESIDE_RUST_OBJCOPY)

def _linker_outside_rustlib_test(name):
    _define_toolchain(
        name = name + "_toolchain",
        linker = ":mock_ld",
        rust_objcopy = None,
        rustc_lib = ":rustc_lib_with_llvm",
    )
    analysis_test(
        name = name,
        impl = _linker_outside_rustlib_test_impl,
        target = ":" + name + "_toolchain",
    )

def _define_toolchain(name, rust_objcopy = ":mock_rust_objcopy", **kwargs):
    util.helper_target(
        rust_toolchain,
        name = name,
        binary_ext = "",
        dylib_ext = ".dylib",
        exec_triple = _TRIPLE,
        rust_doc = ":mock_rustdoc",
        rust_objcopy = rust_objcopy,
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = _TRIPLE,
        **kwargs
    )

def _define_mock_file(name, out):
    util.helper_target(
        write_file,
        name = name,
        out = out,
        content = [],
        is_executable = True,
    )

def _define_shared_targets():
    _define_mock_file("mock_rustc", "bin/rustc")
    _define_mock_file("mock_rustdoc", "bin/rustdoc")
    _define_mock_file("mock_rust_objcopy", _RUST_OBJCOPY)
    _define_mock_file("mock_rust_lld", _RUST_LLD)
    _define_mock_file("mock_lld_wrapper", _LLD_WRAPPER)
    _define_mock_file("mock_ld", "mock_ld")
    _define_mock_file("mock_rustc_driver", "lib/librustc_driver.dylib")
    _define_mock_file("mock_llvm", "lib/libLLVM.dylib")
    _define_mock_file("mock_llvm_tools_llvm", _LLVM_BESIDE_RUST_OBJCOPY)
    _define_mock_file("mock_std", "lib/rustlib/{}/lib/libstd.rlib".format(_TRIPLE))

    util.helper_target(
        rust_stdlib_filegroup,
        name = "std_libs",
        srcs = [":mock_std"],
    )
    util.helper_target(
        native.filegroup,
        name = "rustc_lib_with_llvm",
        srcs = [
            ":mock_llvm",
            ":mock_rustc_driver",
        ],
    )
    util.helper_target(
        native.filegroup,
        name = "rustc_lib_without_llvm",
        srcs = [":mock_rustc_driver"],
    )

    # The shape of the `rust-lld` target of a downloaded toolchain.
    util.helper_target(
        native.filegroup,
        name = "mock_linker",
        srcs = [":mock_rust_lld"],
        data = [":mock_lld_wrapper"],
    )
    util.helper_target(
        native.filegroup,
        name = "llvm_tools",
        srcs = [":mock_llvm_tools_llvm"],
    )

    rust_binary(
        name = "all_bytes_generator",
        srcs = ["all_bytes.rs"],
        edition = "2021",
    )
    _all_bytes(
        name = "all_bytes",
    )
    _sysroot_bin(
        name = "copied_bin",
        src = ":all_bytes",
        symlink_fallback = True,
    )

def sysroot_bin_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    _define_shared_targets()

    # The copy has to be the same file on every version of Bazel, whichever
    # way it was made.
    rust_test(
        name = "copy_test",
        srcs = ["copy_test.rs"],
        data = [
            ":all_bytes",
            ":copied_bin",
        ],
        edition = "2021",
        env = {
            "COPY": "$(rlocationpath :copied_bin)",
            "ORIGINAL": "$(rlocationpath :all_bytes)",
        },
        deps = ["//rust/runfiles"],
    )

    # Only macOS loads `libLLVM` relative to `rust-objcopy`, and only a Bazel
    # that can copy the tool makes that work.
    runs_rust_objcopy = ["@platforms//os:macos"] if EXPAND_TEMPLATE_KEEPS_BYTES else ["@platforms//:incompatible"]
    _current_rust_objcopy(
        name = "current_rust_objcopy",
        target_compatible_with = runs_rust_objcopy,
    )
    rust_test(
        name = "rust_objcopy_test",
        srcs = ["rust_objcopy_test.rs"],
        data = [":current_rust_objcopy"],
        edition = "2021",
        env = {
            "RUST_OBJCOPY": "$(rlocationpath :current_rust_objcopy)",
        },
        target_compatible_with = runs_rust_objcopy,
        deps = ["//rust/runfiles"],
    )

    test_suite(
        name = name,
        tests = [
            _copy_action_test,
            _copy_without_fallback_test,
            _rust_objcopy_beside_llvm_test,
            _rust_objcopy_without_llvm_test,
            _rust_objcopy_with_llvm_tools_test,
            _rust_lld_beside_llvm_test,
            _rust_lld_without_rust_objcopy_test,
            _rust_lld_without_llvm_test,
            _rust_lld_with_llvm_tools_test,
            _linker_outside_rustlib_test,
        ],
    )
