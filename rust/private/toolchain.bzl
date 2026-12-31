"""# Rust Toolchains

Toolchain rules for Rust.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_cc//cc:find_cc_toolchain.bzl", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//rust/platform:triple.bzl", "triple")
load("//rust/private:common.bzl", "rust_common")
load("//rust/private:lto.bzl", "RustLtoInfo")
load(
    "//rust/private:rust_allocator_libraries.bzl",
    "make_libstd_and_allocator_ccinfo",
)
load("//rust/private:semver.bzl", "semver")
load("//rust/private:sysroot.bzl", "distribution_relative_path", "install_sysroot_bin", "symlink_sysroot_tree")
load(
    "//rust/private:utils.bzl",
    "deduplicate",
    "find_cc_toolchain",
    "is_exec_configuration",
    "is_std_dylib",
    "make_static_lib_symlink",
    "rlocationpath",
)
load("//rust/private:xcode.bzl", "xcode_action_requirements")
load("//rust/settings:incompatible.bzl", "IncompatibleFlagInfo")

def _rust_stdlib_filegroup_impl(ctx):
    rust_std = ctx.files.srcs
    dot_a_files = []
    between_alloc_and_core_files = []
    core_files = []
    between_core_and_std_files = []
    std_files = []
    test_files = []
    memchr_files = []
    alloc_files = []
    self_contained_files = [
        file
        for file in rust_std
        if file.basename.endswith(".o") and "self-contained" in file.path
    ]
    panic_files = []

    std_rlibs = [f for f in rust_std if f.basename.endswith(".rlib")]
    has_profiler_builtins = any(["profiler_builtins" in f.basename for f in std_rlibs])
    if std_rlibs:
        # test depends on std
        # std depends on everything except test
        #
        # core only depends on alloc, but we poke adler in there
        # because that needs to be before miniz_oxide
        #
        # panic_unwind depends on unwind, alloc, cfg_if, compiler_builtins, core, libc
        # panic_abort depends on alloc, cfg_if, compiler_builtins, core, libc
        #
        # alloc depends on the allocator_library if it's configured, but we
        # do that later.
        dot_a_files = [make_static_lib_symlink(ctx.label.package, ctx.actions, f) for f in std_rlibs]

        alloc_files = [f for f in dot_a_files if "alloc" in f.basename and "std" not in f.basename]
        between_alloc_and_core_files = [f for f in dot_a_files if "compiler_builtins" in f.basename]
        core_files = [f for f in dot_a_files if ("core" in f.basename or "adler" in f.basename) and "std" not in f.basename]
        panic_files = [f for f in dot_a_files if any([c in f.basename for c in ["cfg_if", "libc", "panic_abort", "panic_unwind", "unwind"]])]
        between_core_and_std_files = [
            f
            for f in dot_a_files
            if "alloc" not in f.basename and "compiler_builtins" not in f.basename and "core" not in f.basename and "adler" not in f.basename and "std" not in f.basename and "memchr" not in f.basename and "test" not in f.basename
        ]
        memchr_files = [f for f in dot_a_files if "memchr" in f.basename]
        std_files = [f for f in dot_a_files if "std" in f.basename]
        test_files = [f for f in dot_a_files if "test" in f.basename]

        partitioned_files_len = len(alloc_files) + len(between_alloc_and_core_files) + len(core_files) + len(between_core_and_std_files) + len(memchr_files) + len(std_files) + len(test_files)
        if partitioned_files_len != len(dot_a_files):
            partitioned = alloc_files + between_alloc_and_core_files + core_files + between_core_and_std_files + memchr_files + std_files + test_files
            for f in sorted(partitioned):
                # buildifier: disable=print
                print("File partitioned: {}".format(f.basename))
            fail("rust_toolchain couldn't properly partition rlibs in rust_std. Partitioned {} out of {} files. This is probably a bug in the rule implementation.".format(partitioned_files_len, len(dot_a_files)))

    std_dylib = None

    for file in rust_std:
        if is_std_dylib(file):
            std_dylib = file
            break

    return [
        DefaultInfo(
            files = depset(ctx.files.srcs),
            runfiles = ctx.runfiles(ctx.files.srcs),
        ),
        rust_common.stdlib_info(
            std_rlibs = std_rlibs,
            dot_a_files = dot_a_files,
            between_alloc_and_core_files = between_alloc_and_core_files,
            core_files = core_files,
            between_core_and_std_files = between_core_and_std_files,
            std_files = std_files,
            std_dylib = std_dylib,
            test_files = test_files,
            memchr_files = memchr_files,
            alloc_files = alloc_files,
            self_contained_files = self_contained_files,
            panic_files = panic_files,
            has_profiler_builtins = has_profiler_builtins,
            srcs = ctx.attr.srcs,
        ),
    ]

rust_stdlib_filegroup = rule(
    doc = "A dedicated filegroup-like rule for Rust stdlib artifacts.",
    implementation = _rust_stdlib_filegroup_impl,
    attrs = {
        "srcs": attr.label_list(
            allow_files = True,
            doc = "The list of targets/files that are components of the rust-stdlib file group",
            mandatory = True,
        ),
    },
)

def _resolve_link_std_dylib(ctx):
    per_toolchain = ctx.attr.link_std_dylib
    if per_toolchain == -1:
        enabled = ctx.attr._link_std_dylib_setting[BuildSettingInfo].value
    else:
        enabled = bool(per_toolchain)
    return not is_exec_configuration(ctx) and \
           enabled and \
           ctx.attr.rust_std[rust_common.stdlib_info].std_dylib != None

def _rustc_llvm_dylibs(rustc_lib, tool_directory):
    """Find the `libLLVM.dylib` a tool in `lib/rustlib/<host>/bin` needs beside it.

    Args:
        rustc_lib (Target): A collection of Files containing dependencies of `rustc`.
        tool_directory (str): The directory of the tool, relative to the sysroot.

    Returns:
        list[File]: The `libLLVM` dylibs in the `lib` of the `rustc` component.
            Empty for a tool that is not in a `bin` under `lib/rustlib`.
    """
    if not rustc_lib or not tool_directory.startswith("lib/rustlib/") or not tool_directory.endswith("/bin"):
        return []
    return [
        file
        for file in rustc_lib.files.to_list()
        if file.basename.startswith("libLLVM") and
           distribution_relative_path(file, rustc_lib) == "lib/{}".format(file.basename) and
           file.basename.endswith(".dylib")
    ]

def _symlink_llvm_dylibs_beside(ctx, name, tool_directory, llvm_dylibs, declared):
    """Symlink `libLLVM` dylibs into the `lib` next to a tool's `bin` directory.

    Args:
        ctx (ctx): A context object from a `rust_toolchain` rule.
        name (str): The name of the sysroot directory.
        tool_directory (str): The directory of the tool, relative to the sysroot.
        llvm_dylibs (list[File]): The result of `_rustc_llvm_dylibs`.
        declared (dict): Relative paths already placed in the tree, updated in place.

    Returns:
        list[File]: The symlinks created. A path that is already in the tree is left alone.
    """
    symlinks = []
    for llvm_dylib in llvm_dylibs:
        path = "{}/lib/{}".format(tool_directory[:-len("/bin")], llvm_dylib.basename)
        if path in declared:
            continue
        declared[path] = llvm_dylib
        symlink = ctx.actions.declare_file("{}/{}".format(name, path))
        ctx.actions.symlink(output = symlink, target_file = llvm_dylib)
        symlinks.append(symlink)
    return symlinks

def _generate_sysroot(
        ctx,
        rustc,
        rustc_lib,
        rustdoc = None,
        cargo = None,
        clippy = None,
        cargo_clippy = None,
        llvm_tools = None,
        rust_std = None,
        rustfmt = None,
        linker = None,
        rust_objcopy = None):
    """Generate a rust sysroot from collection of toolchain components

    Args:
        ctx (ctx): A context object from a `rust_toolchain` rule.
        rustc (File): The path to a `rustc` executable.
        rustc_lib (Target): A collection of Files containing dependencies of `rustc`.
        rustdoc (File, optional): The path to a `rustdoc` executable.
        cargo (File, optional): The path to a `cargo` executable.
        cargo_clippy (File, optional): The path to a `cargo-clippy` executable.
        clippy (File, optional): The path to a `clippy-driver` executable.
        llvm_tools (Target, optional): A collection of llvm tools used by `rustc`.
        rust_std (Target, optional): A collection of Files containing Rust standard library components.
        rustfmt (File, optional): The path to a `rustfmt` executable.
        linker (Target, optional): The linker target (e.g. `rust-lld`).
        rust_objcopy (File, optional): The path to a `rust-objcopy` executable.

    Returns:
        struct: A struct of generated files representing the new sysroot
    """
    name = ctx.label.name

    # Define runfiles
    direct_files = []
    transitive_file_sets = []

    # Relative paths placed in the tree so far, so that overlapping
    # components (see `symlink_sysroot_tree`) do not claim a path twice.
    declared = {}

    # Rustc
    sysroot_rustc = install_sysroot_bin(ctx = ctx, name = name, directory = "bin", target = rustc)
    direct_files.append(sysroot_rustc)

    # Rustc dependencies
    sysroot_rustc_lib = None
    if rustc_lib:
        sysroot_rustc_lib = symlink_sysroot_tree(ctx = ctx, name = name, target = rustc_lib, declared = declared)
        transitive_file_sets.extend([sysroot_rustc_lib])

    # Rustdoc
    sysroot_rustdoc = None
    if rustdoc:
        sysroot_rustdoc = install_sysroot_bin(ctx = ctx, name = name, directory = "bin", target = rustdoc)
        direct_files.append(sysroot_rustdoc)

    # Clippy
    sysroot_clippy = None
    if clippy:
        sysroot_clippy = install_sysroot_bin(ctx = ctx, name = name, directory = "bin", target = clippy)
        direct_files.append(sysroot_clippy)

    # Cargo
    sysroot_cargo = None
    if cargo:
        sysroot_cargo = install_sysroot_bin(ctx = ctx, name = name, directory = "bin", target = cargo)
        direct_files.append(sysroot_cargo)

    # Cargo-clippy
    sysroot_cargo_clippy = None
    if cargo_clippy:
        sysroot_cargo_clippy = install_sysroot_bin(ctx = ctx, name = name, directory = "bin", target = cargo_clippy)
        direct_files.append(sysroot_cargo_clippy)

    # Rustfmt
    sysroot_rustfmt = None
    if rustfmt:
        sysroot_rustfmt = install_sysroot_bin(ctx = ctx, name = name, directory = "bin", target = rustfmt)
        direct_files.append(sysroot_rustfmt)

    # Linker
    sysroot_linker = None
    if linker:
        linker_files = linker[DefaultInfo].files.to_list()
        if not len(linker_files) == 1:
            fail("`rust_toolchain.linker` is expected to be represted by one file. Found {}. Please update {}".format(
                len(linker_files),
                linker.label,
            ))
        linker_bin = linker_files[0]

        # Extract lib/rustlib/{triple}/bin from linker source path.
        # rustc adds {sysroot}/lib/rustlib/{host}/bin/ to PATH when invoking
        # linkers, so tools like wasm-component-ld can find rust-lld there.
        dest = "bin"
        if "/lib/rustlib/" in linker_bin.dirname:
            idx = linker_bin.dirname.find("/lib/rustlib/")
            dest = linker_bin.dirname[idx + 1:]

        # On macOS the `rust-lld` of Rust 1.98.0 through 1.99.x loads
        # `libLLVM.dylib` the way `rust-objcopy` does, see below.
        llvm_dylibs = _rustc_llvm_dylibs(rustc_lib, dest)
        sysroot_linker = install_sysroot_bin(
            ctx = ctx,
            name = name,
            directory = dest,
            target = linker_bin,
            copy = bool(llvm_dylibs),
            symlink_fallback = True,
        )
        direct_files.extend(_symlink_llvm_dylibs_beside(ctx, name, dest, llvm_dylibs, declared))

        # The runfiles of a linker can hold the linker itself, and its path
        # is taken.
        declared["{}/{}".format(dest, linker_bin.basename)] = linker_bin
        sysroot_linker_files = symlink_sysroot_tree(ctx = ctx, name = name, target = linker, target_files = linker[DefaultInfo].default_runfiles.files, declared = declared)
        direct_files.append(sysroot_linker)
        transitive_file_sets.append(sysroot_linker_files)

    # rust-objcopy. rustc invokes this when `-Cstrip=debuginfo` is set and
    # looks for it inside the sysroot at lib/rustlib/{triple}/bin, so it
    # needs to land at the same relative path under the generated sysroot
    # and be declared as an action input.
    if rust_objcopy:
        dest = "bin"
        if "/lib/rustlib/" in rust_objcopy.dirname:
            idx = rust_objcopy.dirname.find("/lib/rustlib/")
            dest = rust_objcopy.dirname[idx + 1:]

        # On macOS `rust-objcopy` loads `libLLVM.dylib` from the `lib`
        # directory next to its `bin` directory, where only the `llvm-tools`
        # component has it. The `rustc` component has the same library in
        # `lib`, so that one is placed beside a copy of the tool.
        llvm_dylibs = _rustc_llvm_dylibs(rustc_lib, dest)

        # A Bazel that cannot copy a binary keeps the symlink, and rustc
        # warns that it could not strip.
        sysroot_rust_objcopy = install_sysroot_bin(
            ctx = ctx,
            name = name,
            directory = dest,
            target = rust_objcopy,
            copy = bool(llvm_dylibs),
            symlink_fallback = True,
        )
        direct_files.extend(_symlink_llvm_dylibs_beside(ctx, name, dest, llvm_dylibs, declared))
        direct_files.append(sysroot_rust_objcopy)

    # Llvm tools
    sysroot_llvm_tools = None
    if llvm_tools:
        sysroot_llvm_tools = symlink_sysroot_tree(ctx = ctx, name = name, target = llvm_tools, declared = declared)
        transitive_file_sets.extend([sysroot_llvm_tools])

    # Rust standard library
    sysroot_rust_std = None
    extra_file_sets = []
    if rust_std:
        sysroot_rust_std = symlink_sysroot_tree(ctx = ctx, name = name, target = rust_std, declared = declared)
        transitive_file_sets.extend([sysroot_rust_std])

        # Made available to support $(location) expansion in stdlib_linkflags and extra_rustc_flags.
        extra_file_sets.append(depset(ctx.files.rust_std))

    # Declare a file in the root of the sysroot to make locating the sysroot easy
    sysroot_anchor = ctx.actions.declare_file("{}/rust.sysroot".format(name))
    ctx.actions.write(
        output = sysroot_anchor,
        content = "\n".join([
            "cargo: {}".format(cargo),
            "clippy: {}".format(clippy),
            "cargo-clippy: {}".format(cargo_clippy),
            "linker: {}".format(linker),
            "llvm_tools: {}".format(llvm_tools),
            "rust_std: {}".format(rust_std),
            "rustc_lib: {}".format(rustc_lib),
            "rustc: {}".format(rustc),
            "rustdoc: {}".format(rustdoc),
            "rustfmt: {}".format(rustfmt),
        ]),
    )

    # The files of the sysroot tree itself. Companion toolchains derive their
    # own sysroot from these, so nothing outside the tree belongs here.
    tree_files = depset(direct_files + [sysroot_anchor], transitive = transitive_file_sets)

    # Files referenced from outside the tree, by `$(location)` expansions in
    # `stdlib_linkflags` and `extra_rustc_flags`.
    extra_files = depset(transitive = extra_file_sets)

    all_files = depset(transitive = [tree_files, extra_files])

    return struct(
        all_files = all_files,
        extra_files = extra_files,
        tree_files = tree_files,
        cargo = sysroot_cargo,
        cargo_clippy = sysroot_cargo_clippy,
        clippy = sysroot_clippy,
        linker = sysroot_linker,
        rust_std = sysroot_rust_std,
        rustc = sysroot_rustc,
        rustc_lib = sysroot_rustc_lib,
        rustdoc = sysroot_rustdoc,
        rustfmt = sysroot_rustfmt,
        sysroot_anchor = sysroot_anchor,
    )

def _experimental_use_cc_common_link(ctx):
    return ctx.attr.experimental_use_cc_common_link[BuildSettingInfo].value

def _require_explicit_unstable_features(ctx):
    return ctx.attr.require_explicit_unstable_features[BuildSettingInfo].value

_DIGITS = "0123456789"

def _is_semver_string(version):
    """Whether `version` looks like a `MAJOR.MINOR.PATCH[-pre][+build]` semver string.

    The `rust_toolchain.version` attribute also accepts channel labels like
    `"nightly"` or `"beta"` (and is sometimes the empty string), neither of
    which are valid input for `semver()`. This filter exists so we can populate
    `version_semver` opportunistically.
    """
    return version != "" and version[0] in _DIGITS

def _expand_flags(ctx, attr_name, targets, make_variables):
    targets = deduplicate(targets)
    expanded_flags = []
    flags = getattr(ctx.attr, attr_name)
    for flag in flags:
        # Fast-path - both location expansions and make vars have a `$` so we
        # can short-circuit if $ doesn't exist.
        if "$" in flag:
            # The ordering here matters. If we expand Make variables first, then
            # "$(location //foo)" would have to be written as "$$(location //foo)",
            # which is inconsistent with how Bazel builtin rules work.
            flag = ctx.expand_location(flag, targets)
            flag = ctx.expand_make_variables(attr_name, flag, make_variables)
        expanded_flags.append(flag)
    return expanded_flags

_LLD_FLAVORS = ("rust-lld", "lld", "ld.lld", "ld64.lld", "lld-link", "wasm-ld")

def _linker_flavor(linker, target_arch, target_os, target_abi):
    """Returns the `-Clinker-flavor` rustc would infer from `linker`'s file name, or None."""
    if not linker:
        return None
    stem = linker.basename.removesuffix(".exe")
    name, _, version = stem.rpartition("-")
    if name and version.isdigit():
        stem = name
    if stem in _LLD_FLAVORS or stem.endswith("-wasm-ld"):
        if target_os == "windows" and target_abi == "msvc":
            return "lld-link"
        if target_os in ("darwin", "macos", "ios", "tvos", "watchos", "visionos"):
            return "ld64.lld"
        if target_arch in ("wasm32", "wasm64"):
            return "wasm-ld"
        return "ld.lld"
    if stem in ("ld", "link") or stem.endswith("-ld"):
        return "msvc" if target_abi == "msvc" else "ld"
    return None

def _rust_toolchain_impl(ctx):
    """The rust_toolchain implementation

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the target's toolchain Provider info
    """
    compilation_mode_opts = {}
    for k, opt_level in ctx.attr.opt_level.items():
        if not k in ctx.attr.debug_info:
            fail("Compilation mode {} is not defined in debug_info but is defined opt_level".format(k))
        if not k in ctx.attr.strip_level:
            fail("Compilation mode {} is not defined in strip_level but is defined opt_level".format(k))
        compilation_mode_opts[k] = struct(debug_info = ctx.attr.debug_info[k], opt_level = opt_level, strip_level = ctx.attr.strip_level[k])
    for k in ctx.attr.debug_info.keys():
        if not k in ctx.attr.opt_level:
            fail("Compilation mode {} is not defined in opt_level but is defined debug_info".format(k))

    rename_first_party_crates = ctx.attr._rename_first_party_crates[BuildSettingInfo].value
    third_party_dir = ctx.attr._third_party_dir[BuildSettingInfo].value
    pipelined_compilation = ctx.attr._pipelined_compilation[BuildSettingInfo].value
    no_std = ctx.attr._no_std[BuildSettingInfo].value
    lto = ctx.attr.lto[RustLtoInfo]

    experimental_use_global_allocator = ctx.attr._experimental_use_global_allocator[BuildSettingInfo].value
    if _experimental_use_cc_common_link(ctx):
        if experimental_use_global_allocator and not ctx.attr.global_allocator_library:
            fail("rust_toolchain.experimental_use_cc_common_link with --@rules_rust//rust/settings:experimental_use_global_allocator " +
                 "requires rust_toolchain.global_allocator_library to be set")
        if not ctx.attr.allocator_library:
            fail("rust_toolchain.experimental_use_cc_common_link requires rust_toolchain.allocator_library to be set")
    if experimental_use_global_allocator and not _experimental_use_cc_common_link(ctx):
        fail(
            "Using @rules_rust//rust/settings:experimental_use_global_allocator requires" +
            "--@rules_rust//rust/settings:experimental_use_cc_common_link to be set",
        )

    rust_std = ctx.attr.rust_std

    sysroot = _generate_sysroot(
        ctx = ctx,
        rustc = ctx.file.rustc,
        rustdoc = ctx.file.rust_doc,
        rustc_lib = ctx.attr.rustc_lib,
        rust_std = rust_std,
        rustfmt = ctx.file.rustfmt,
        clippy = ctx.file.clippy_driver,
        cargo = ctx.file.cargo,
        cargo_clippy = ctx.file.cargo_clippy,
        llvm_tools = ctx.attr.llvm_tools,
        linker = ctx.attr.linker,
        rust_objcopy = ctx.file.rust_objcopy,
    )

    # Determine the path and short_path of the sysroot
    sysroot_path = sysroot.sysroot_anchor.dirname
    sysroot_short_path, _, _ = sysroot.sysroot_anchor.short_path.rpartition("/")

    # Variables for make variable expansion
    make_variables = {
        "RUSTC": sysroot.rustc.path,
        "RUSTC_RLOCATIONPATH": rlocationpath(sysroot.rustc, ctx.workspace_name),
        "RUST_DEFAULT_EDITION": ctx.attr.default_edition or "",
        "RUST_SYSROOT": sysroot_path,
        "RUST_SYSROOT_SHORT": sysroot_short_path,
    }

    # Tools which also have a toolchain of their own keep their Make
    # variables here for as long as `rust_toolchain` has their attributes.
    if sysroot.cargo:
        make_variables.update({
            "CARGO": sysroot.cargo.path,
            "CARGO_RLOCATIONPATH": rlocationpath(sysroot.cargo, ctx.workspace_name),
        })

    if sysroot.rustdoc:
        make_variables.update({
            "RUSTDOC": sysroot.rustdoc.path,
            "RUSTDOC_RLOCATIONPATH": rlocationpath(sysroot.rustdoc, ctx.workspace_name),
        })

    if sysroot.rustfmt:
        make_variables.update({
            "RUSTFMT": sysroot.rustfmt.path,
            "RUSTFMT_RLOCATIONPATH": rlocationpath(sysroot.rustfmt, ctx.workspace_name),
        })

    make_variable_info = platform_common.TemplateVariableInfo(make_variables)

    expanded_stdlib_linkflags = _expand_flags(ctx, "stdlib_linkflags", rust_std[rust_common.stdlib_info].srcs, make_variables)
    expanded_extra_rustc_flags = _expand_flags(ctx, "extra_rustc_flags", rust_std[rust_common.stdlib_info].srcs, make_variables)
    expanded_extra_exec_rustc_flags = _expand_flags(ctx, "extra_exec_rustc_flags", rust_std[rust_common.stdlib_info].srcs, make_variables)

    linking_context = cc_common.create_linking_context(
        linker_inputs = depset([
            cc_common.create_linker_input(
                owner = ctx.label,
                user_link_flags = depset(expanded_stdlib_linkflags),
            ),
        ]),
    )

    # Contains linker flags needed to link Rust standard library.
    # These need to be added to linker command lines when the linker is not rustc
    # (rustc does this automatically). Linker flags wrapped in an otherwise empty
    # `CcInfo` to provide the flags in a way that doesn't duplicate them per target
    # providing a `CcInfo`.
    stdlib_linkflags_cc_info = CcInfo(
        compilation_context = cc_common.create_compilation_context(),
        linking_context = linking_context,
    )

    exec_triple = triple(ctx.attr.exec_triple)

    if not exec_triple.system:
        fail("No system was provided for the execution platform. Please update {}".format(
            ctx.label,
        ))

    if ctx.attr.target_triple and ctx.attr.target_json:
        fail("Do not specify both target_triple and target_json, either use a builtin triple or provide a custom specification file. Please update {}".format(
            ctx.label,
        ))

    target_triple = None
    target_json = None
    target_arch = None
    target_os = None
    target_abi = None

    if ctx.attr.target_triple:
        target_triple = triple(ctx.attr.target_triple)
        target_arch = target_triple.arch
        target_os = target_triple.system
        target_abi = target_triple.abi

    elif ctx.attr.target_json:
        # Ensure the data provided is valid json
        target_json_content = json.decode(ctx.attr.target_json)
        target_json = ctx.actions.declare_file("{}.target.json".format(ctx.label.name))

        ctx.actions.write(
            output = target_json,
            content = json.encode_indent(target_json_content, indent = " " * 4),
        )

        if "arch" in target_json_content:
            target_arch = target_json_content["arch"]
        if "os" in target_json_content:
            target_os = target_json_content["os"]
        if "env" in target_json_content:
            target_abi = target_json_content["env"]
    else:
        fail("Either `target_triple` or `target_json` must be provided. Please update {}".format(
            ctx.label,
        ))

    cc_toolchain, feature_configuration = find_cc_toolchain(ctx)

    linker_preference = None
    if ctx.attr.linker_preference:
        linker_preference = ctx.attr.linker_preference
    else:
        value = ctx.attr._linker_preference[BuildSettingInfo].value
        if value != "none":
            linker_preference = value

    linker_wrapper = ctx.attr._linker_wrapper[DefaultInfo]
    if linker_wrapper.files_to_run.executable:
        if linker_preference == "cc":
            fail("`@rules_rust//rust/settings:toolchain_linker_wrapper` wraps `rust_toolchain.linker`, but {} prefers the cc linker.".format(
                ctx.label,
            ))
        linker_preference = "rust"

    # Validate linker_preference configuration
    if linker_preference == "rust":
        if not ctx.attr.linker and not linker_wrapper.files_to_run.executable:
            fail("When `rust_toolchain.linker_preference == \"rust\"`, a `rust_toolchain.linker` must be provided. Please update: {}".format(
                ctx.label,
            ))
    elif linker_preference == "cc":
        if not cc_toolchain:
            fail("When `rust_toolchain.linker_preference == \"cc\"`, a `cc_toolchain` must be configured. Please update: {}".format(
                ctx.label,
            ))

    def make_ccinfo(label, actions, allocator_library, std, link_std_dylib):
        return make_libstd_and_allocator_ccinfo(
            cc_toolchain = cc_toolchain,
            feature_configuration = feature_configuration,
            label = label,
            actions = actions,
            link_std_dylib = link_std_dylib,
            rust_std = rust_std,
            allocator_library = allocator_library,
            std = std,
        )

    def make_local_ccinfo(allocator_library, std, link_std_dylib):
        return make_ccinfo(
            ctx.label,
            ctx.actions,
            struct(cc_info = allocator_library),
            std,
            link_std_dylib,
        )

    # The files an action needs besides the sysroot tree: the standard
    # library's own files (for `$(location)` expansions in the toolchain's
    # flags), the C++ toolchain (so tools like `ar` are available for
    # cross-compilation) and `dlltool`. An action which runs a companion
    # toolchain's tool swaps that toolchain's sysroot in for this one's and
    # adds these files, so it depends on one sysroot only.
    support_files_depsets = [sysroot.extra_files]
    if cc_toolchain and cc_toolchain.all_files:
        support_files_depsets.append(cc_toolchain.all_files)
    if ctx.file.dlltool:
        support_files_depsets.append(depset([ctx.file.dlltool]))

    # rustc runs the wrapper; `linker` stays in the sysroot, which rustc puts on its PATH.
    linker = sysroot.linker
    linker_flavor = None
    if linker_wrapper.files_to_run.executable:
        linker_flavor = _linker_flavor(sysroot.linker, target_arch, target_os, target_abi)
        linker = linker_wrapper.files_to_run.executable
        support_files_depsets.append(depset([linker], transitive = [linker_wrapper.default_runfiles.files]))
    support_files = depset(transitive = support_files_depsets)

    # Parse the version string once so downstream rules can branch on the
    # semver components without re-parsing. `None` for empty or non-semver
    # values (e.g. unset, or channel labels like "nightly" without a version).
    version_semver = semver(ctx.attr.version) if _is_semver_string(ctx.attr.version) else None

    xcode = xcode_action_requirements(ctx.attr.xcode_config, exec_triple, target_triple)

    toolchain = platform_common.ToolchainInfo(
        all_files = depset(transitive = [sysroot.tree_files, support_files]),
        support_files = support_files,
        binary_ext = ctx.attr.binary_ext,
        cargo = sysroot.cargo,
        channel = ctx.attr.channel,
        clippy_driver = sysroot.clippy,
        cargo_clippy = sysroot.cargo_clippy,
        compilation_mode_opts = compilation_mode_opts,
        default_edition = ctx.attr.default_edition,
        dlltool = ctx.file.dlltool,
        dylib_ext = ctx.attr.dylib_ext,
        env = ctx.attr.env,
        exec_triple = exec_triple,
        iso_date = ctx.attr.iso_date,
        libstd_and_allocator_ccinfo = make_local_ccinfo(ctx.attr.allocator_library[CcInfo], "std", False),
        libstd_and_global_allocator_ccinfo = make_local_ccinfo(ctx.attr.global_allocator_library[CcInfo], "std", False),
        nostd_and_global_allocator_ccinfo = make_local_ccinfo(ctx.attr.global_allocator_library[CcInfo], "no_std_with_alloc", False),
        libstd_dylib_and_allocator_ccinfo = make_local_ccinfo(ctx.attr.allocator_library[CcInfo], "std", True),
        libstd_dylib_and_global_allocator_ccinfo = make_local_ccinfo(ctx.attr.global_allocator_library[CcInfo], "std", True),
        make_libstd_and_allocator_ccinfo = make_ccinfo,
        linker = linker,
        linker_flavor = linker_flavor,
        linker_preference = linker_preference,
        linker_type = ctx.attr.linker_type or None,
        coverage_supported = bool(ctx.file.llvm_cov) and ctx.attr.rust_std[rust_common.stdlib_info].has_profiler_builtins,
        llvm_cov = ctx.file.llvm_cov,
        llvm_profdata = ctx.file.llvm_profdata,
        llvm_lib = ctx.files.llvm_lib,
        rust_objcopy = ctx.file.rust_objcopy,
        lto = lto,
        make_variables = make_variable_info,
        rust_doc = sysroot.rustdoc,
        rust_std = sysroot.rust_std,
        rust_std_dylib = ctx.attr.rust_std[rust_common.stdlib_info].std_dylib,
        rust_std_paths = depset([file.dirname for file in sysroot.rust_std.to_list()]),
        rustc = sysroot.rustc,
        rustc_lib = sysroot.rustc_lib,
        rustfmt = sysroot.rustfmt,
        staticlib_ext = ctx.attr.staticlib_ext,
        stdlib_linkflags = stdlib_linkflags_cc_info,
        extra_rustc_flags = expanded_extra_rustc_flags,
        extra_rustc_flags_for_crate_types = ctx.attr.extra_rustc_flags_for_crate_types,
        extra_exec_rustc_flags = expanded_extra_exec_rustc_flags,
        per_crate_rustc_flags = ctx.attr.per_crate_rustc_flags,
        sysroot = sysroot_path,
        sysroot_anchor = sysroot.sysroot_anchor,
        sysroot_files = sysroot.tree_files,
        sysroot_short_path = sysroot_short_path,
        target_arch = target_arch,
        target_flag_value = target_json if target_json else target_triple.str,
        target_json = target_json,
        target_os = target_os,
        target_abi = target_abi,
        target_triple = target_triple,
        version = ctx.attr.version,
        version_semver = version_semver,
        xcode_env = xcode.env,
        xcode_execution_requirements = xcode.execution_requirements,
        require_explicit_unstable_features = _require_explicit_unstable_features(ctx),

        # Experimental and incompatible flags
        _rename_first_party_crates = rename_first_party_crates,
        _third_party_dir = third_party_dir,
        _pipelined_compilation = pipelined_compilation,
        _link_std_dylib = _resolve_link_std_dylib(ctx),
        _experimental_use_cc_common_link = _experimental_use_cc_common_link(ctx),
        _experimental_use_global_allocator = experimental_use_global_allocator,
        _experimental_compile_rustdoc_tests = ctx.attr._experimental_compile_rustdoc_tests[BuildSettingInfo].value,
        _skip_fission_for_rust = ctx.attr._skip_fission_for_rust[BuildSettingInfo].value,
        _experimental_use_coverage_metadata_files = ctx.attr._experimental_use_coverage_metadata_files[BuildSettingInfo].value,
        _experimental_cc_common_supports_path_mapping = ctx.attr._experimental_cc_common_supports_path_mapping[BuildSettingInfo].value,
        _toolchain_generated_sysroot = ctx.attr._toolchain_generated_sysroot[BuildSettingInfo].value,
        _incompatible_do_not_include_data_in_compile_data = ctx.attr._incompatible_do_not_include_data_in_compile_data[IncompatibleFlagInfo].enabled,
        _incompatible_do_not_include_link_inputs_in_rlib_compile_inputs = ctx.attr._incompatible_do_not_include_link_inputs_in_rlib_compile_inputs[IncompatibleFlagInfo].enabled,
        _incompatible_do_not_include_transitive_data_in_compile_inputs = ctx.attr._incompatible_do_not_include_transitive_data_in_compile_inputs[IncompatibleFlagInfo].enabled,
        _incompatible_do_not_propagate_proc_macro_build_infos = ctx.attr._incompatible_do_not_propagate_proc_macro_build_infos[IncompatibleFlagInfo].enabled,
        _no_std = no_std,
        _cap_lints_in_external_repositories = ctx.attr._cap_lints_in_external_repositories[BuildSettingInfo].value,
        _codegen_units = ctx.attr._codegen_units[BuildSettingInfo].value,
        _experimental_use_allocator_libraries_with_mangled_symbols = ctx.attr.experimental_use_allocator_libraries_with_mangled_symbols,
        _experimental_use_allocator_libraries_with_mangled_symbols_setting = ctx.attr._experimental_use_allocator_libraries_with_mangled_symbols_setting[BuildSettingInfo].value,
    )
    return [
        toolchain,
        make_variable_info,
    ]

rust_toolchain = rule(
    implementation = _rust_toolchain_impl,
    fragments = ["cpp"],
    attrs = {
        "allocator_library": attr.label(
            doc = "Target that provides allocator functions when `rust_library` targets are embedded in a `cc_binary`.",
            default = Label("//rust/settings:default_allocator_library"),
        ),
        "binary_ext": attr.string(
            doc = "The extension for binaries created from rustc.",
            mandatory = True,
        ),
        "cargo": attr.label(
            doc = (
                "The location of the `cargo` binary. Can be a direct source or a filegroup containing one item. " +
                "**Deprecated**: register a [`cargo_toolchain`](#cargo_toolchain) for " +
                "`@rules_rust//cargo:toolchain_type` instead. Rules which run Cargo use that toolchain " +
                "when one is registered and fall back to this attribute when none is."
            ),
            allow_single_file = True,
            cfg = "exec",
        ),
        "cargo_clippy": attr.label(
            doc = (
                "The location of the `cargo_clippy` binary. Can be a direct source or a filegroup containing one item. " +
                "**Deprecated**: register a [`clippy_toolchain`](#clippy_toolchain) for " +
                "`@rules_rust//rust/clippy:toolchain_type` instead. Rules which run Clippy use that toolchain " +
                "when one is registered and fall back to this attribute when none is."
            ),
            allow_single_file = True,
            cfg = "exec",
        ),
        "channel": attr.string(
            doc = "The Rust release channel (`stable`, `nightly`, or `beta`).",
            default = "",
        ),
        "clippy_driver": attr.label(
            doc = (
                "The location of the `clippy-driver` binary. Can be a direct source or a filegroup containing one item. " +
                "**Deprecated**: register a [`clippy_toolchain`](#clippy_toolchain) for " +
                "`@rules_rust//rust/clippy:toolchain_type` instead. Rules which run Clippy use that toolchain " +
                "when one is registered and fall back to this attribute when none is."
            ),
            allow_single_file = True,
            cfg = "exec",
        ),
        "debug_info": attr.string_dict(
            doc = "Rustc debug info levels per compilation mode (keyed by `dbg`, `fastbuild`, `opt`).",
            default = {
                "dbg": "2",
                "fastbuild": "0",
                "opt": "0",
            },
        ),
        "default_edition": attr.string(
            doc = (
                "The edition to use for rust_* rules that don't specify an edition. " +
                "If absent, every rule is required to specify its `edition` attribute."
            ),
        ),
        "dlltool": attr.label(
            doc = (
                "The `dlltool` binary rustc uses to generate import libraries. " +
                "If unset, it is derived from the `cc_toolchain`'s linker path, " +
                "which assumes a MinGW binutils layout."
            ),
            allow_single_file = True,
            cfg = "exec",
        ),
        "dylib_ext": attr.string(
            doc = "The extension for dynamic libraries created from rustc.",
            mandatory = True,
        ),
        "env": attr.string_dict(
            doc = "Environment variables to set in actions.",
        ),
        "exec_triple": attr.string(
            doc = (
                "The platform triple for the toolchains execution environment. " +
                "For more details see: https://docs.bazel.build/versions/master/skylark/rules.html#configurations"
            ),
            mandatory = True,
        ),
        "experimental_use_allocator_libraries_with_mangled_symbols": attr.int(
            doc = (
                "Whether to use rust-based allocator libraries with " +
                "mangled symbols. Possible values: [-1, 0, 1]. " +
                "-1 means to use the value of the build setting " +
                "//rust/settings:experimental_use_allocator_libraries_with_mangled_symbols. " +
                "0 means do not use. In that case, rules_rust will try to use " +
                "the c-based allocator libraries that don't support symbol mangling. " +
                "1 means use the rust-based allocator libraries."
            ),
            values = [-1, 0, 1],
            default = -1,
        ),
        "experimental_use_cc_common_link": attr.label(
            default = Label("//rust/settings:experimental_use_cc_common_link"),
            doc = "Label to a boolean build setting that controls whether cc_common.link is used to link rust binaries.",
        ),
        "extra_exec_rustc_flags": attr.string_list(
            doc = "Extra flags to pass to rustc in exec configuration. Subject to location expansion with respect to the srcs of the `rust_std` attribute. Subject to Make variable expansion with respect to RUST_SYSROOT, RUST_SYSROOT_SHORT, RUSTC, etc.",
        ),
        "extra_rustc_flags": attr.string_list(
            doc = "Extra flags to pass to rustc in non-exec configuration. Subject to location expansion with respect to the srcs of the `rust_std` attribute. Subject to Make variable expansion with respect to RUST_SYSROOT, RUST_SYSROOT_SHORT, RUSTC, etc.",
        ),
        "extra_rustc_flags_for_crate_types": attr.string_list_dict(
            doc = "Extra flags to pass to rustc based on crate type",
        ),
        "global_allocator_library": attr.label(
            doc = "Target that provides allocator functions for when a global allocator is present.",
            default = Label("//rust/private/cc:global_allocator_library"),
        ),
        "iso_date": attr.string(
            doc = "The ISO date of the nightly or beta release (e.g. `2026-03-26`). Empty for stable releases.",
            default = "",
        ),
        "link_std_dylib": attr.int(
            doc = (
                "Whether to link libstd dynamically. Possible values: [-1, 0, 1]. " +
                "-1 means to use the value of the build setting " +
                "`@rules_rust//rust/settings:experimental_link_std_dylib`. " +
                "0 means do not link libstd dynamically. " +
                "1 means link libstd dynamically."
            ),
            values = [-1, 0, 1],
            default = -1,
        ),
        "linker": attr.label(
            doc = "The label to an explicit linker to use (e.g. rust-lld, ld, link-ld.exe, etc.). Linker binaries must be runnable in the exec configuration, so cfg = \"exec\" is used. To choose a linker based on the target platform, use a select() when providing this attribute. The select() will be evaluated against the target platform before the exec transition is applied, allowing platform-specific linker selection while ensuring the selected linker is built for the exec platform.",
            cfg = "exec",
            allow_single_file = True,
        ),
        "linker_preference": attr.string(
            doc = "The preferred linker to use. If unspecified, `cc` is preferred and `rust` is used as a fallback whenever `linker` is provided.",
            values = ["cc", "rust"],
        ),
        "linker_type": attr.string(
            doc = "The type of linker invocation: 'direct' (ld, rust-lld) or 'indirect' (via compiler like clang/gcc). If unset, defaults based on linker_preference.",
            values = ["direct", "indirect"],
        ),
        "llvm_cov": attr.label(
            doc = "The location of the `llvm-cov` binary. Can be a direct source or a filegroup containing one item. If None, rust code is not instrumented for coverage.",
            allow_single_file = True,
            cfg = "exec",
        ),
        "llvm_lib": attr.label(
            doc = "The location of the `libLLVM` shared object files. If `llvm_cov` is None, this can be None as well and rust code is not instrumented for coverage.",
            allow_files = True,
            cfg = "exec",
        ),
        "llvm_profdata": attr.label(
            doc = "The location of the `llvm-profdata` binary. Can be a direct source or a filegroup containing one item. If `llvm_cov` is None, this can be None as well and rust code is not instrumented for coverage.",
            allow_single_file = True,
            cfg = "exec",
        ),
        "llvm_tools": attr.label(
            doc = "LLVM tools that are shipped with the Rust toolchain.",
            allow_files = True,
        ),
        "lto": attr.label(
            providers = [RustLtoInfo],
            default = Label("//rust/settings:lto"),
            doc = (
                "A `rust_lto_flag` target that sets the link time optimization mode " +
                "for crates built with this toolchain."
            ),
        ),
        "opt_level": attr.string_dict(
            doc = "Rustc optimization levels.",
            default = {
                "dbg": "0",
                "fastbuild": "0",
                "opt": "3",
            },
        ),
        "per_crate_rustc_flags": attr.string_list(
            doc = "Extra flags to pass to rustc in non-exec configuration",
        ),
        "require_explicit_unstable_features": attr.label(
            default = Label(
                "//rust/settings:require_explicit_unstable_features",
            ),
            doc = ("Label to a boolean build setting that controls whether all uses of unstable " +
                   "Rust features must be explicitly opted in to using `-Zallow-features=...`."),
        ),
        "rust_doc": attr.label(
            doc = (
                "The location of the `rustdoc` binary. Can be a direct source or a filegroup containing one item. " +
                "**Deprecated**: register a [`rustdoc_toolchain`](#rustdoc_toolchain) for " +
                "`@rules_rust//rust/rustdoc:toolchain_type` instead. Rules which run rustdoc use that toolchain " +
                "when one is registered and fall back to this attribute when none is."
            ),
            allow_single_file = True,
            cfg = "exec",
        ),
        "rust_objcopy": attr.label(
            doc = "The location of the `rust-objcopy` binary. Can be a direct source or a filegroup containing one item.",
            allow_single_file = True,
            cfg = "exec",
        ),
        "rust_std": attr.label(
            doc = "The Rust standard library.",
            mandatory = True,
        ),
        "rustc": attr.label(
            doc = "The location of the `rustc` binary. Can be a direct source or a filegroup containing one item.",
            allow_single_file = True,
            cfg = "exec",
            mandatory = True,
        ),
        "rustc_lib": attr.label(
            doc = "The libraries used by rustc during compilation.",
            cfg = "exec",
        ),
        "rustfmt": attr.label(
            doc = "**Deprecated**: Instead see [rustfmt_toolchain](#rustfmt_toolchain)",
            allow_single_file = True,
            cfg = "exec",
        ),
        "staticlib_ext": attr.string(
            doc = "The extension for static libraries created from rustc.",
            mandatory = True,
        ),
        "stdlib_linkflags": attr.string_list(
            doc = (
                "Additional linker flags to use when Rust standard library is linked by a C++ linker " +
                "(rustc will deal with these automatically). Subject to location expansion with respect " +
                "to the srcs of the `rust_std` attribute. Subject to Make variable expansion with respect " +
                "to RUST_SYSROOT, RUST_SYSROOT_SHORT, RUSTC, etc."
            ),
            mandatory = True,
        ),
        "strip_level": attr.string_dict(
            doc = (
                "Rustc strip levels. For all potential options, see " +
                "https://doc.rust-lang.org/rustc/codegen-options/index.html#strip"
            ),
            default = {
                "dbg": "none",
                "fastbuild": "none",
                "opt": "debuginfo",
            },
        ),
        "target_json": attr.string(
            doc = ("Override the target_triple with a custom target specification. " +
                   "For more details see: https://doc.rust-lang.org/rustc/targets/custom.html"),
        ),
        "target_triple": attr.string(
            doc = (
                "The platform triple for the toolchains target environment. " +
                "For more details see: https://docs.bazel.build/versions/master/skylark/rules.html#configurations"
            ),
        ),
        "version": attr.string(
            doc = "The version of the Rust compiler (e.g. `1.94.1`).",
            default = "",
        ),
        "xcode_config": attr.label(
            doc = (
                "The Xcode configuration used to locate the Apple SDK for actions that have no C++ toolchain. " +
                "It only applies when `exec_triple` is macOS and `target_triple` is an Apple target. " +
                "Use `@rules_rust//rust/toolchain:current_xcode_config` for the Xcode Bazel selected."
            ),
            providers = [apple_common.XcodeVersionConfig],
        ),
        "_cap_lints_in_external_repositories": attr.label(
            default = Label("//rust/settings:cap_lints_in_external_repositories"),
        ),
        "_codegen_units": attr.label(
            default = Label("//rust/settings:codegen_units"),
        ),
        "_experimental_cc_common_supports_path_mapping": attr.label(
            default = Label("//rust/settings:experimental_cc_common_supports_path_mapping"),
        ),
        "_experimental_compile_rustdoc_tests": attr.label(
            default = Label("//rust/settings:experimental_compile_rustdoc_tests"),
        ),
        "_experimental_use_allocator_libraries_with_mangled_symbols_setting": attr.label(
            default = Label("//rust/settings:experimental_use_allocator_libraries_with_mangled_symbols"),
            providers = [BuildSettingInfo],
            doc = (
                "Label to a boolean build setting that informs the target build whether to use rust-based " +
                "allocator libraries that mangle symbols."
            ),
        ),
        "_experimental_use_coverage_metadata_files": attr.label(
            default = Label("//rust/settings:experimental_use_coverage_metadata_files"),
        ),
        "_experimental_use_global_allocator": attr.label(
            default = Label("//rust/settings:experimental_use_global_allocator"),
            doc = (
                "Label to a boolean build setting that informs the target build whether a global allocator is being used." +
                "This flag is only relevant when used together with --@rules_rust//rust/settings:experimental_use_global_allocator."
            ),
        ),
        "_incompatible_do_not_include_data_in_compile_data": attr.label(
            default = Label("//rust/settings:incompatible_do_not_include_data_in_compile_data"),
            doc = "Label to a boolean build setting that controls whether to include data files in compile_data.",
        ),
        "_incompatible_do_not_include_link_inputs_in_rlib_compile_inputs": attr.label(
            default = Label("//rust/settings:incompatible_do_not_include_link_inputs_in_rlib_compile_inputs"),
            doc = "Label to a boolean build setting that controls whether actions which do not link take link inputs.",
        ),
        "_incompatible_do_not_include_transitive_data_in_compile_inputs": attr.label(
            default = Label("//rust/settings:incompatible_do_not_include_transitive_data_in_compile_inputs"),
            doc = "Label to a boolean build setting that controls whether to include transitive data dependencies in compile inputs.",
        ),
        "_incompatible_do_not_propagate_proc_macro_build_infos": attr.label(
            default = Label("//rust/settings:incompatible_do_not_propagate_proc_macro_build_infos"),
            doc = "Controls whether build scripts reached through proc-macros are excluded from downstream compilation.",
        ),
        "_link_std_dylib_setting": attr.label(
            default = Label("@rules_rust//rust/settings:experimental_link_std_dylib"),
            doc = "Label to a boolean build setting that controls whether to link libstd dynamically.",
        ),
        "_linker_preference": attr.label(
            default = Label("//rust/settings:toolchain_linker_preference"),
        ),
        "_linker_wrapper": attr.label(
            default = Label("//rust/settings:toolchain_linker_wrapper"),
            doc = "Label to the flag naming the linker wrapper, which rustc runs on the exec platform.",
            cfg = "exec",
        ),
        "_no_std": attr.label(
            default = Label("//rust/settings:no_std"),
        ),
        "_pipelined_compilation": attr.label(
            default = Label("//rust/settings:pipelined_compilation"),
        ),
        "_rename_first_party_crates": attr.label(
            default = Label("//rust/settings:rename_first_party_crates"),
        ),
        "_skip_fission_for_rust": attr.label(
            default = Label("//rust/settings:skip_fission_for_rust"),
        ),
        "_third_party_dir": attr.label(
            default = Label("//rust/settings:third_party_dir"),
        ),
        "_toolchain_generated_sysroot": attr.label(
            default = Label("//rust/settings:toolchain_generated_sysroot"),
            doc = (
                "Label to a boolean build setting that lets the rule knows whether to set --sysroot to rustc. " +
                "This flag is only relevant when used together with --@rules_rust//rust/settings:toolchain_generated_sysroot."
            ),
        ),
    },
    toolchains = use_cc_toolchain(mandatory = False),
    doc = """Declares a Rust toolchain for use.

This is for declaring a custom toolchain, eg. for configuring a particular version of rust or supporting a new platform.

Example:

Suppose the core rust team has ported the compiler to a new target CPU, called `cpuX`. This \
support can be used in Bazel by defining a new toolchain definition and declaration:

```python
load('@rules_rust//rust:toolchain.bzl', 'rust_toolchain')

rust_toolchain(
    name = "rust_cpuX_impl",
    binary_ext = "",
    dylib_ext = ".so",
    exec_triple = "cpuX-unknown-linux-gnu",
    rust_std = "@rust_cpuX//:rust_std",
    rustc = "@rust_cpuX//:rustc",
    rustc_lib = "@rust_cpuX//:rustc_lib",
    staticlib_ext = ".a",
    stdlib_linkflags = ["-lpthread", "-ldl"],
    target_triple = "cpuX-unknown-linux-gnu",
)

toolchain(
    name = "rust_cpuX",
    exec_compatible_with = [
        "@platforms//cpu:cpuX",
        "@platforms//os:linux",
    ],
    target_compatible_with = [
        "@platforms//cpu:cpuX",
        "@platforms//os:linux",
    ],
    toolchain = ":rust_cpuX_impl",
)
```

Then, either add the label of the toolchain rule to `register_toolchains` in the WORKSPACE, or pass \
it to the `"--extra_toolchains"` flag for Bazel, and it will be used.

The toolchain carries what every Rust compile action needs: `rustc`, its libraries and the \
standard library. Companion tools have toolchains of their own, registered alongside it for the \
same platforms: [`rustdoc_toolchain`](#rustdoc_toolchain), [`clippy_toolchain`](#clippy_toolchain), \
[`rustfmt_toolchain`](#rustfmt_toolchain) and [`cargo_toolchain`](#cargo_toolchain). Keeping them \
out of `rust_toolchain` keeps their binaries out of the inputs of every compile action.

To use a platform-specific linker, you can use a `select()` in the `linker` attribute:

```python
rust_toolchain(
    name = "rust_toolchain_impl",
    # ... other attributes ...
    linker = select({
        "@platforms//os:linux": "//tools:rust-lld-linux",
        "@platforms//os:windows": "//tools:rust-lld-windows",
        "//conditions:default": "//tools:rust-lld",
    }),
)
```

The `select()` is evaluated against the target platform before the exec transition is applied, \
allowing platform-specific linker selection while ensuring the selected linker is built for the exec platform.
""",
)
