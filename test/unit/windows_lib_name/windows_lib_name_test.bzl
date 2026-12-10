"""Tests for Windows-specific library naming, link flags, and dlltool derivation."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("//rust/private:rustc.bzl", "dlltool_path_from_linker_path", "portable_link_flags", "symlink_for_ambiguous_lib", "windows_interface_library_name")

# buildifier: disable=bzl-visibility
load("//rust/private:utils.bzl", "determine_lib_name", "get_lib_name_default", "get_lib_name_for_windows")

# buildifier: disable=provider-params
LinkFlagsInfo = provider(fields = {"flags": "List[str]"})

# buildifier: disable=provider-params
SymlinkInfo = provider(fields = {"symlink": "File"})

def _portable_link_flags_probe_impl(ctx):
    lib_artifact = ctx.actions.declare_file(ctx.attr.lib_basename)
    ctx.actions.write(lib_artifact, "", is_executable = False)
    library_to_link = struct(
        static_library = lib_artifact,
        pic_static_library = None,
        dynamic_library = None,
        interface_library = None,
        alwayslink = False,
    )

    get_lib_name = get_lib_name_for_windows if ctx.attr.flavor_msvc else get_lib_name_default
    flags = portable_link_flags(
        lib = library_to_link,
        use_pic = False,
        ambiguous_libs = {},
        get_lib_name = get_lib_name,
        flavor_msvc = ctx.attr.flavor_msvc,
    )

    return [
        DefaultInfo(files = depset([])),
        LinkFlagsInfo(flags = flags),
    ]

portable_link_flags_probe = rule(
    implementation = _portable_link_flags_probe_impl,
    attrs = {
        "flavor_msvc": attr.bool(default = False),
        "lib_basename": attr.string(mandatory = True),
    },
)

def _symlink_probe_impl(ctx):
    lib_artifact = ctx.actions.declare_file(ctx.attr.lib_basename)
    ctx.actions.write(lib_artifact, "", is_executable = False)
    crate_output = ctx.actions.declare_file("crate.rlib")
    ctx.actions.write(crate_output, "", is_executable = False)
    symlink = symlink_for_ambiguous_lib(
        ctx.actions,
        toolchain = struct(target_abi = ctx.attr.target_abi),
        crate_info = struct(output = crate_output),
        lib = lib_artifact,
    )

    return [
        SymlinkInfo(symlink = symlink),
        DefaultInfo(files = depset([symlink])),
    ]

symlink_probe = rule(
    implementation = _symlink_probe_impl,
    attrs = {
        "lib_basename": attr.string(mandatory = True),
        "target_abi": attr.string(mandatory = True),
    },
)

def _portable_link_flags_windows_gnu_test_impl(ctx):
    env = analysistest.begin(ctx)
    flags = analysistest.target_under_test(env)[LinkFlagsInfo].flags

    asserts.equals(
        env,
        ["-lstatic=foo.dll", "-Clink-arg=-lfoo.dll"],
        flags,
    )
    return analysistest.end(env)

portable_link_flags_windows_gnu_test = analysistest.make(
    _portable_link_flags_windows_gnu_test_impl,
)

def _portable_link_flags_windows_msvc_test_impl(ctx):
    env = analysistest.begin(ctx)
    flags = analysistest.target_under_test(env)[LinkFlagsInfo].flags

    asserts.equals(
        env,
        ["-lstatic=libfoo.dll", "-Clink-arg=libfoo.dll.lib"],
        flags,
    )
    return analysistest.end(env)

portable_link_flags_windows_msvc_test = analysistest.make(
    _portable_link_flags_windows_msvc_test_impl,
)

def _symlink_name_windows_gnu_test_impl(ctx):
    env = analysistest.begin(ctx)
    symlink = analysistest.target_under_test(env)[SymlinkInfo].symlink

    asserts.true(env, symlink.basename.startswith("libfoo.dll-"))
    asserts.true(env, symlink.basename.endswith(".a"))
    asserts.false(env, symlink.basename.startswith("liblib"))

    return analysistest.end(env)

symlink_name_windows_gnu_test = analysistest.make(_symlink_name_windows_gnu_test_impl)

def _symlink_name_windows_msvc_test_impl(ctx):
    env = analysistest.begin(ctx)
    symlink = analysistest.target_under_test(env)[SymlinkInfo].symlink

    asserts.true(env, symlink.basename.startswith("native_dep-"))
    asserts.true(env, symlink.basename.endswith(".lib"))

    return analysistest.end(env)

symlink_name_windows_msvc_test = analysistest.make(_symlink_name_windows_msvc_test_impl)

def _windows_toolchain(abi, staticlib_ext):
    return struct(
        dylib_ext = ".dll",
        staticlib_ext = staticlib_ext,
        target_abi = abi,
        target_arch = "x86_64",
        target_os = "windows",
        target_triple = "x86_64-pc-windows-{}".format(abi),
    )

def _staticlib_name_windows_gnu_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "staticlib",
        toolchain = _windows_toolchain("gnu", ".a"),
    )

    asserts.equals(env, "libnative_dep.a", actual)
    return unittest.end(env)

staticlib_name_windows_gnu_test = unittest.make(_staticlib_name_windows_gnu_test_impl)

def _staticlib_name_windows_gnullvm_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "staticlib",
        toolchain = _windows_toolchain("gnullvm", ".a"),
    )

    asserts.equals(env, "libnative_dep.a", actual)
    return unittest.end(env)

staticlib_name_windows_gnullvm_test = unittest.make(_staticlib_name_windows_gnullvm_test_impl)

def _staticlib_name_windows_msvc_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "staticlib",
        toolchain = _windows_toolchain("msvc", ".lib"),
    )

    asserts.equals(env, "native_dep.lib", actual)
    return unittest.end(env)

staticlib_name_windows_msvc_test = unittest.make(_staticlib_name_windows_msvc_test_impl)

def _cdylib_name_windows_gnu_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "cdylib",
        toolchain = _windows_toolchain("gnu", ".a"),
    )

    asserts.equals(env, "native_dep.dll", actual)
    return unittest.end(env)

cdylib_name_windows_gnu_test = unittest.make(_cdylib_name_windows_gnu_test_impl)

def _dlltool_path_from_linker_path_test_impl(ctx):
    env = unittest.begin(ctx)

    # Cross-compiling from a Unix host (e.g. llvm-mingw or a Debian mingw-w64 package):
    asserts.equals(
        env,
        "/usr/x86_64-w64-mingw32/bin/dlltool",
        dlltool_path_from_linker_path("/usr/x86_64-w64-mingw32/bin/x86_64-w64-mingw32-gcc"),
    )

    # Windows-style linker path (native MinGW toolchain):
    asserts.equals(
        env,
        "C:\\mingw64\\bin\\dlltool.exe",
        dlltool_path_from_linker_path("C:\\mingw64\\bin\\GCC.EXE"),
    )

    # No directory component: nothing to derive from:
    asserts.equals(env, None, dlltool_path_from_linker_path("gcc"))

    return unittest.end(env)

dlltool_path_from_linker_path_test = unittest.make(_dlltool_path_from_linker_path_test_impl)

def _windows_interface_library_name_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        "libnative_dep.dll.a",
        windows_interface_library_name("native_dep.dll", _windows_toolchain("gnu", ".a")),
    )
    asserts.equals(
        env,
        "libnative_dep.dll.a",
        windows_interface_library_name("native_dep.dll", _windows_toolchain("gnullvm", ".a")),
    )
    asserts.equals(
        env,
        "native_dep.dll.lib",
        windows_interface_library_name("native_dep.dll", _windows_toolchain("msvc", ".lib")),
    )
    asserts.equals(
        env,
        "libnative_dep.dll.a",
        windows_interface_library_name(
            "native_dep.dll",
            struct(target_abi = "gnu", target_triple = None),
        ),
    )

    return unittest.end(env)

windows_interface_library_name_test = unittest.make(_windows_interface_library_name_test_impl)

def _define_targets():
    portable_link_flags_probe(
        name = "portable_link_flags_windows_gnu_probe",
        flavor_msvc = False,
        lib_basename = "libfoo.dll.a",
    )
    portable_link_flags_probe(
        name = "portable_link_flags_windows_msvc_probe",
        flavor_msvc = True,
        lib_basename = "libfoo.dll.lib",
    )

    symlink_probe(
        name = "symlink_windows_gnu_probe",
        lib_basename = "libfoo.dll.a",
        target_abi = "gnu",
    )
    symlink_probe(
        name = "symlink_windows_msvc_probe",
        lib_basename = "native_dep.lib",
        target_abi = "msvc",
    )

def windows_lib_name_test_suite(name):
    """Entry-point macro for Windows library naming tests.

    Args:
        name: test suite name
    """
    _define_targets()

    portable_link_flags_windows_gnu_test(
        name = "portable_link_flags_windows_gnu_test",
        target_under_test = ":portable_link_flags_windows_gnu_probe",
    )
    portable_link_flags_windows_msvc_test(
        name = "portable_link_flags_windows_msvc_test",
        target_under_test = ":portable_link_flags_windows_msvc_probe",
    )
    symlink_name_windows_gnu_test(
        name = "symlink_name_windows_gnu_test",
        target_under_test = ":symlink_windows_gnu_probe",
    )
    symlink_name_windows_msvc_test(
        name = "symlink_name_windows_msvc_test",
        target_under_test = ":symlink_windows_msvc_probe",
    )
    staticlib_name_windows_gnu_test(
        name = "staticlib_name_windows_gnu_test",
    )
    staticlib_name_windows_gnullvm_test(
        name = "staticlib_name_windows_gnullvm_test",
    )
    staticlib_name_windows_msvc_test(
        name = "staticlib_name_windows_msvc_test",
    )
    cdylib_name_windows_gnu_test(
        name = "cdylib_name_windows_gnu_test",
    )
    dlltool_path_from_linker_path_test(
        name = "dlltool_path_from_linker_path_test",
    )
    windows_interface_library_name_test(
        name = "windows_interface_library_name_test",
    )

    native.test_suite(
        name = name,
        tests = [
            ":portable_link_flags_windows_gnu_test",
            ":portable_link_flags_windows_msvc_test",
            ":symlink_name_windows_gnu_test",
            ":symlink_name_windows_msvc_test",
            ":staticlib_name_windows_gnu_test",
            ":staticlib_name_windows_gnullvm_test",
            ":staticlib_name_windows_msvc_test",
            ":cdylib_name_windows_gnu_test",
            ":dlltool_path_from_linker_path_test",
            ":windows_interface_library_name_test",
        ],
    )
