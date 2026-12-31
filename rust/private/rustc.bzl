# Copyright 2018 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Functionality for constructing actions that invoke the Rust compiler"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load(
    "@bazel_tools//tools/build_defs/cc:action_names.bzl",
    "CPP_LINK_DYNAMIC_LIBRARY_ACTION_NAME",
    "CPP_LINK_EXECUTABLE_ACTION_NAME",
    "CPP_LINK_STATIC_LIBRARY_ACTION_NAME",
    "LINKSTAMP_COMPILE_ACTION_NAME",
)
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_debug_helper.bzl", "create_debug_packager_actions")
load("@rules_cc//cc/common:cc_helper.bzl", "cc_helper", "linker_mode")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_cc//cc/common:debug_package_info.bzl", "DebugPackageInfo")
load(":common.bzl", "rust_common")
load(":lto.bzl", "construct_lto_arguments")
load(
    ":pic_utils.bzl",
    "should_use_pic",
)
load(
    ":providers.bzl",
    "AllocatorLibrariesImplInfo",
    "AllocatorLibrariesInfo",
    "AlwaysEnableMetadataOutputGroupsInfo",
    "LintsInfo",
    "RustcOutputDiagnosticsInfo",
    "UnstableRustFeaturesInfo",
    _BuildInfo = "BuildInfo",
)
load(":rust_analyzer_info.bzl", "rust_analyzer_info")
load(":rustc_resource_set.bzl", "get_rustc_resource_set", "is_codegen_units_enabled")
load(":stamp.bzl", "is_stamping_enabled")
load(
    ":utils.bzl",
    "expand_dict_value_locations",
    "expand_list_element_locations",
    "find_cc_toolchain",
    "get_lib_name_default",
    "get_lib_name_for_windows",
    "get_preferred_artifact",
    "is_exec_configuration",
    "make_static_lib_symlink",
    "matches_prefix_filter",
    "parse_env_strings",
    "relativize",
)

# This feature is disabled unless one of the dependencies is a cc_library.
# Authors of C++ toolchains can place linker flags that should only be applied
# when linking with C objects in a feature with this name, or require this
# feature from other features which needs to be disabled together.
RUST_LINK_CC_FEATURE = "rules_rust_link_cc"

BuildInfo = _BuildInfo

AliasableDepInfo = provider(
    doc = "A provider mapping an alias name to a Crate's information.",
    fields = {
        "dep": "CrateInfo",
        "name": "str",
    },
)

_error_format_values = ["human", "json", "short"]

ErrorFormatInfo = provider(
    doc = "Set the --error-format flag for all rustc invocations",
    fields = {"error_format": "(string) [" + ", ".join(_error_format_values) + "]"},
)

ExtraRustcEnvInfo = provider(
    doc = "Pass each value as an environment variable to non-exec rustc invocations",
    fields = {"extra_rustc_env": "List[string] Extra env to pass to rustc in non-exec configuration"},
)

ExtraExecRustcEnvInfo = provider(
    doc = "Pass each value as an environment variable to exec rustc invocations",
    fields = {"extra_exec_rustc_env": "List[string] Extra env to pass to rustc in exec configuration"},
)

ExtraRustcFlagsInfo = provider(
    doc = "Pass each value as an additional flag to non-exec rustc invocations",
    fields = {"extra_rustc_flags": "List[string] Extra flags to pass to rustc in non-exec configuration"},
)

ExtraExecRustcFlagsInfo = provider(
    doc = "Pass each value as an additional flag to exec rustc invocations",
    fields = {"extra_exec_rustc_flags": "List[string] Extra flags to pass to rustc in exec configuration"},
)

PerCrateRustcFlagsInfo = provider(
    doc = "Pass each value as an additional flag to non-exec rustc invocations for crates matching the provided filter",
    fields = {"per_crate_rustc_flags": "List[string] Extra flags to pass to rustc in non-exec configuration"},
)

UnstableSelfProfileInfo = provider(
    doc = "Passes -Zself-profile and -Zself-profile-events flags to matching rust crates.",
    fields = {
        "events": (
            "List[tuple[str, str]]: A list of `(pattern, event_types)` pairs. The `pattern` " +
            "matches against a target's label (with leading `@//` stripped) or " +
            "its execution path (an empty `pattern` matches all targets). The `event_types` " +
            "specifies comma-separated categories of self-profile events to pass to " +
            "`-Zself-profile-events` (e.g., `all`)."
        ),
    },
)

def _get_rustc_env(attr, toolchain, crate_name):
    """Gathers rustc environment variables

    Args:
        attr (struct): The current target's attributes
        toolchain (rust_toolchain): The current target's rust toolchain context
        crate_name (str): The name of the crate to be compiled

    Returns:
        dict: Rustc environment variables
    """
    version = attr.version if hasattr(attr, "version") else "0.0.0"
    major, minor, patch = version.split(".", 2)
    if "-" in patch:
        patch, pre = patch.split("-", 1)
    else:
        pre = ""

    result = {
        "CARGO_CFG_TARGET_ARCH": "" if toolchain.target_arch == None else toolchain.target_arch,
        "CARGO_CFG_TARGET_OS": "" if toolchain.target_os == None else toolchain.target_os,
        "CARGO_CRATE_NAME": crate_name,
        "CARGO_PKG_AUTHORS": "",
        "CARGO_PKG_DESCRIPTION": "",
        "CARGO_PKG_HOMEPAGE": "",
        "CARGO_PKG_NAME": attr.name,
        "CARGO_PKG_VERSION": version,
        "CARGO_PKG_VERSION_MAJOR": major,
        "CARGO_PKG_VERSION_MINOR": minor,
        "CARGO_PKG_VERSION_PATCH": patch,
        "CARGO_PKG_VERSION_PRE": pre,
    }
    return result

def get_compilation_mode_opts(ctx, toolchain):
    """Gathers rustc flags for the current compilation mode (opt/debug)

    Args:
        ctx (ctx): The current rule's context object
        toolchain (rust_toolchain): The current rule's `rust_toolchain`

    Returns:
        struct: See `_rust_toolchain_impl` for more details
    """
    comp_mode = ctx.var["COMPILATION_MODE"]
    if not comp_mode in toolchain.compilation_mode_opts:
        fail("Unrecognized compilation mode {} for toolchain.".format(comp_mode))

    return toolchain.compilation_mode_opts[comp_mode]

def _are_linkstamps_supported(feature_configuration):
    # Can the C++ toolchain compile linkstamps? rustc is handed the compiled
    # objects directly, so the `linkstamps` feature, which only controls how a
    # C++ link consumes them, is not needed. Toolchains that opt out of legacy
    # features, such as the one from `apple_support`, do not define it.
    return (cc_common.action_is_enabled(feature_configuration = feature_configuration, action_name = LINKSTAMP_COMPILE_ACTION_NAME) and
            # Is Bazel recent enough to support Starlark linkstamps?
            hasattr(cc_common, "register_linkstamp_compile_action"))

def _is_proc_macro(crate_info):
    return "proc-macro" in (crate_info.type, crate_info.wrapped_crate_type)

def collect_deps(
        deps,
        proc_macro_deps,
        aliases,
        toolchain,
        extra_named_deps = None):
    """Walks through dependencies and collects the transitive dependencies.

    Args:
        deps (list): The deps from ctx.attr.deps.
        proc_macro_deps (list): The proc_macro deps from ctx.attr.proc_macro_deps.
        aliases (dict): A dict mapping aliased targets to their actual Crate information.
        toolchain (rust_toolchain): Controls whether proc-macro build scripts propagate.
        extra_named_deps (depset[AliasableDepInfo], optional): Extra named dependencies.

    Returns:
        tuple: Returns a tuple of:
            DepInfo,
            BuildInfo,
            linkstamps (depset[CcLinkstamp]): A depset of CcLinkstamps that need to be compiled and linked into all linked binaries when applicable.

    """
    direct_deps = []

    direct_crates = []
    transitive_crates = []

    transitive_data = []
    transitive_proc_macro_data = []
    direct_proc_macro_outputs = []
    transitive_proc_macro_outputs = []
    transitive_noncrates = []

    direct_build_infos = []
    transitive_build_infos = []
    transitive_proc_macro_build_infos = []

    direct_link_search_paths = []
    transitive_link_search_paths = []

    build_info = None
    linkstamps = []

    direct_crate_outputs = []
    transitive_crate_outputs = []

    direct_metadata_outputs = []
    transitive_metadata_outputs = []

    crate_deps = []
    for dep in deps + proc_macro_deps:
        crate_group = getattr(dep, "crate_group_info", None)
        if crate_group:
            crate_deps.extend(crate_group.dep_variant_infos.to_list())
        else:
            crate_deps.append(dep)

    # Keys are expected to be `Target`s. The `type` check only tolerates
    # protobuf's Rust aspect, which calls this private API
    # (`rustc_compile_action`) with `struct(label = ...)` keys, where
    # `Provider in struct` would otherwise be an error. Struct keys are not a
    # supported interface: callers outside of this repository need a stable
    # `rust_common` API, which is tracked by
    # https://github.com/bazelbuild/rules_rust/issues/601
    aliases = {
        (k[rust_common.crate_info].owner if type(k) == "Target" and rust_common.crate_info in k else k.label): v
        for k, v in aliases.items()
    }
    for dep in crate_deps:
        crate_info = dep.crate_info
        dep_info = dep.dep_info
        cc_info = dep.cc_info
        dep_build_info = dep.build_info

        if cc_info:
            for li in cc_info.linking_context.linker_inputs.to_list():
                linkstamps.extend(li.linkstamps)

        if crate_info:
            # This dependency is a rust_library
            direct_deps.append(AliasableDepInfo(
                name = aliases.get(crate_info.owner, crate_info.name),
                dep = crate_info,
            ))

            is_proc_macro = _is_proc_macro(crate_info)

            # rust-analyzer needs the dylibs and generated sources of the
            # entire project, including crates behind a proc-macro.
            if is_proc_macro:
                direct_proc_macro_outputs.append(crate_info.output)
            dep_proc_macro_outputs = getattr(dep_info, "transitive_proc_macro_outputs", None)
            if dep_proc_macro_outputs:
                transitive_proc_macro_outputs.append(dep_proc_macro_outputs)
            dep_proc_macro_build_infos = getattr(dep_info, "transitive_proc_macro_build_infos", None)
            if dep_proc_macro_build_infos:
                transitive_proc_macro_build_infos.append(dep_proc_macro_build_infos)

            direct_crates.append(crate_info)
            if not is_proc_macro:
                transitive_crates.append(dep_info.transitive_crates)

            if is_proc_macro:
                # This crate's data and its non-macro dependencies' data are proc macro data.
                transitive_proc_macro_data.append(crate_info.data)
                transitive_proc_macro_data.append(dep_info.transitive_data)
            else:
                # This crate's proc macro dependencies' data are proc macro data.
                transitive_proc_macro_data.append(dep_info.transitive_proc_macro_data)

                # Track transitive non-macro data in case a proc macro depends on this crate.
                transitive_data.append(crate_info.data)
                transitive_data.append(dep_info.transitive_data)

            # If this dependency produces metadata, add it to the metadata outputs.
            # If it doesn't (for example a custom library that exports crate_info),
            # we depend on crate_info.output.
            depend_on = crate_info.metadata
            if not crate_info.metadata or not crate_info.metadata_supports_pipelining:
                depend_on = crate_info.output

            # If this dependency is a proc_macro, it still can be used for lib crates
            # that produce metadata.
            # In that case, we don't depend on its metadata dependencies.
            direct_metadata_outputs.append(depend_on)
            if not is_proc_macro:
                transitive_metadata_outputs.append(dep_info.transitive_metadata_outputs)

            direct_crate_outputs.append(crate_info.output)
            if not is_proc_macro:
                transitive_crate_outputs.append(dep_info.transitive_crate_outputs)
                transitive_noncrates.append(dep_info.transitive_noncrates)
                transitive_link_search_paths.append(dep_info.link_search_path_files)

            if is_proc_macro and toolchain._incompatible_do_not_propagate_proc_macro_build_infos:
                transitive_proc_macro_build_infos.append(dep_info.transitive_build_infos)
            else:
                transitive_build_infos.append(dep_info.transitive_build_infos)

            # If the dep is a dylib, include its own CcInfo in transitive_noncrates
            # so downstream binaries get the RPATH and runfiles for the .so
            if crate_info.type == "dylib" and cc_info:
                transitive_noncrates.append(cc_info.linking_context.linker_inputs)
        elif cc_info or dep_build_info:
            if cc_info:
                # This dependency is a cc_library
                transitive_noncrates.append(cc_info.linking_context.linker_inputs)

            if dep_build_info:
                if build_info:
                    fail("Several deps are providing build information, " +
                         "only one is allowed in the dependencies")
                build_info = dep_build_info
                direct_build_infos.append(build_info)
                if build_info.link_search_paths:
                    direct_link_search_paths.append(build_info.link_search_paths)

                # The build script's `compile_data` stays out of `transitive_data`: it reaches the crate's own
                # compile and the actions which link it through `transitive_build_infos`. In `transitive_data`
                # it became proc macro data, an input of every crate which uses a proc macro built on this crate.

        else:
            fail("rust targets can only depend on rust_library, rust_*_library or cc_library " +
                 "targets.")

    return (
        rust_common.dep_info(
            direct_crates = depset(
                direct_deps,
                transitive = [extra_named_deps] if extra_named_deps else [],
            ),
            transitive_crates = depset(
                direct_crates,
                transitive = transitive_crates,
            ),
            transitive_data = depset(
                transitive = transitive_data,
            ),
            transitive_proc_macro_data = depset(
                transitive = transitive_proc_macro_data,
            ),
            transitive_proc_macro_outputs = depset(
                direct_proc_macro_outputs,
                transitive = transitive_proc_macro_outputs,
            ),
            transitive_noncrates = depset(
                transitive = transitive_noncrates,
                order = "topological",  # dylib link flag ordering matters.
            ),
            transitive_crate_outputs = depset(
                direct_crate_outputs,
                transitive = transitive_crate_outputs,
            ),
            transitive_metadata_outputs = depset(
                direct_metadata_outputs,
                transitive = transitive_metadata_outputs,
            ),
            transitive_build_infos = depset(
                direct_build_infos,
                transitive = transitive_build_infos,
            ),
            transitive_proc_macro_build_infos = depset(transitive = transitive_proc_macro_build_infos),
            link_search_path_files = depset(
                direct_link_search_paths,
                transitive = transitive_link_search_paths,
            ),
            dep_env = build_info.dep_env if build_info else None,
        ),
        build_info,
        depset(linkstamps),
    )

def _collect_libs_from_linker_inputs(linker_inputs, use_pic):
    # TODO: We could let the user choose how to link, instead of always preferring to link static libraries.
    return [
        get_preferred_artifact(lib, use_pic)
        for li in linker_inputs
        for lib in li.libraries
    ]

def get_cc_user_link_flags(ctx):
    """Get the current target's linkopt flags

    Args:
        ctx (ctx): The current rule's context object

    Returns:
        depset: The flags passed to Bazel by --linkopt option.
    """
    return ctx.fragments.cpp.linkopts

def _msvc_libpath(arg):
    """Returns the `-LIBPATH:<dir>` spelling of an MSVC library search path argument, or None."""
    if arg.startswith("/clang:"):
        arg = arg[len("/clang:"):]
    if arg[:9].lower() in ("/libpath:", "-libpath:"):
        return "-LIBPATH:" + arg[9:]
    return None

_LinkerConfigInfo = provider(
    doc = """\
What is needed to expand the linker, its arguments and its environment.

Nothing from the C++ toolchain is expanded when this is created. Instances are
passed to `Args.add_all` so `_get_linker_path` and `_get_linker_args` run as
`map_each` callbacks with the action's path mapper.
""",
    fields = {
        "action_name": "str: The C++ link action the linker and its arguments are expanded for. None without a `cc_toolchain`.",
        "feature_configuration": "FeatureConfiguration: The feature configuration of the `cc_toolchain`. None without a `cc_toolchain`.",
        "is_direct_driver": "bool: Whether the linker is a direct driver (e.g. `ld`, `rust-lld`) vs a wrapper (e.g. `gcc`).",
        "rpaths": "depset[str]: Directories where the loader will look for libraries at runtime.",
        "rust_linker": "File: `rust_toolchain.linker` when it is the linker to use. None when the linker comes from the `cc_toolchain`.",
        "variables": "CcToolchainVariables: The link build variables of the `cc_toolchain`. None without a `cc_toolchain`.",
    },
)

def _get_linker_config(ctx, crate_type, toolchain, cc_toolchain, feature_configuration, rpaths, add_flags_for_binary = False):
    """Gathers what is needed to expand the linker, its arguments and its environment.

    Nothing from the C++ toolchain is expanded here. `_get_linker_path` and
    `_get_linker_args` are `Args.add_all` `map_each` callbacks so `cc_common`
    and `File.path` run with the action's path mapper
    (`--experimental_output_paths=strip`).

    Args:
        ctx (ctx): The current target's context object
        crate_type (str): The target crate's type (i.e. "bin", "proc-macro", etc.).
        toolchain (rust_toolchain): The current Rust toolchain.
        cc_toolchain (CcToolchain): cc_toolchain for which we are creating build variables.
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        rpaths (depset): Depset of directories where loader will look for libraries at runtime.
        add_flags_for_binary (bool, optional): Whether to add "bin" link flags to the command regardless of `crate_type`.

    Returns:
        _LinkerConfigInfo: The inputs of `_get_linker_path`, `_get_linker_args` and `_get_linker_env`.
    """
    user_link_flags = get_cc_user_link_flags(ctx)

    cc_linker = None
    action_name = None
    link_variables = None

    if cc_toolchain:
        if crate_type in ("bin") or add_flags_for_binary:
            is_linking_dynamic_library = False
            action_name = CPP_LINK_EXECUTABLE_ACTION_NAME
        elif crate_type in ("dylib"):
            is_linking_dynamic_library = True
            action_name = CPP_LINK_DYNAMIC_LIBRARY_ACTION_NAME
        elif crate_type in ("staticlib"):
            is_linking_dynamic_library = False
            action_name = CPP_LINK_STATIC_LIBRARY_ACTION_NAME
        elif crate_type in ("cdylib", "proc-macro"):
            # Proc macros get compiled as shared libraries to be loaded by the compiler.
            is_linking_dynamic_library = True
            action_name = CPP_LINK_DYNAMIC_LIBRARY_ACTION_NAME
        elif crate_type in ("lib", "rlib"):
            fail("Invalid `crate_type` for linking action: {}".format(crate_type))
        else:
            fail("Unknown `crate_type`: {}".format(crate_type))

        link_variables = cc_common.create_link_variables(
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
            is_linking_dynamic_library = is_linking_dynamic_library,
            runtime_library_search_directories = rpaths,
            user_link_flags = user_link_flags,
        )
        cc_linker = cc_common.get_tool_for_action(
            feature_configuration = feature_configuration,
            action_name = action_name,
        )

    use_rust_linker = not cc_linker or toolchain.linker_preference == "rust"
    if use_rust_linker and not toolchain.linker:
        fail("No linker available for rustc. Either `rust_toolchain.linker` must be set or a `cc_toolchain` configured for the current configuration.")

    return _LinkerConfigInfo(
        feature_configuration = feature_configuration,
        action_name = action_name,
        variables = link_variables,
        rust_linker = toolchain.linker if use_rust_linker else None,
        is_direct_driver = use_rust_linker and toolchain.linker_type == "direct",
        rpaths = rpaths,
    )

def _get_linker_path(linker_config):
    """Expands the linker path. Usable as a `map_each` callback.

    Args:
        linker_config (_LinkerConfigInfo): The linker configuration.

    Returns:
        str: The path of the linker.
    """
    if linker_config.rust_linker:
        return linker_config.rust_linker.path
    return cc_common.get_tool_for_action(
        feature_configuration = linker_config.feature_configuration,
        action_name = linker_config.action_name,
    )

def _get_linker_env(linker_config):
    """Expands the environment variables the C++ toolchain sets for linking.

    Args:
        linker_config (_LinkerConfigInfo): The linker configuration.

    Returns:
        dict: The environment variables, empty without a `cc_toolchain`.
    """
    if linker_config.variables == None:
        return {}
    return cc_common.get_environment_variables(
        feature_configuration = linker_config.feature_configuration,
        action_name = linker_config.action_name,
        variables = linker_config.variables,
    )

def _get_linker_args(linker_config):
    """Expands the linker arguments. Usable as a `map_each` callback.

    The environment is expanded here too, so that the `LIB` directories that
    are passed as arguments are path mapped along with the rest.

    Args:
        linker_config (_LinkerConfigInfo): The linker configuration.

    Returns:
        list[str]: The arguments to pass to the linker.
    """
    return _expand_linker_args(linker_config, _get_linker_env(linker_config))

def _expand_linker_args(linker_config, link_env):
    """Expands the linker arguments.

    Args:
        linker_config (_LinkerConfigInfo): The linker configuration.
        link_env (dict): The result of `_get_linker_env` for `linker_config`.

    Returns:
        list[str]: The arguments to pass to the linker.
    """
    link_args = []
    if linker_config.variables != None:
        link_args.extend(cc_common.get_memory_inefficient_command_line(
            feature_configuration = linker_config.feature_configuration,
            action_name = linker_config.action_name,
            variables = linker_config.variables,
        ))

    if linker_config.rust_linker:
        # Make sure we include RPATHs for Rust ABI dylibs even when no cc_toolchain.
        if linker_config.variables == None and linker_config.rpaths:
            for rpath in linker_config.rpaths.to_list():
                link_args.append("-Wl,-rpath,$ORIGIN/" + rpath)

        # When using rust-lld directly, we still need library search paths from cc_toolchain
        # to find system libraries that rustc's stdlib depends on (like -lgcc_s, -lutil, etc.)
        # Filter link_args to only include flags that help locate libraries.
        if linker_config.variables != None and link_args:
            filtered_args = []
            skip_next = False
            for i, arg in enumerate(link_args):
                if skip_next:
                    skip_next = False
                    continue

                # Strip -Wl, prefix if using direct driver (it's only for compiler drivers)
                processed_arg = arg
                if linker_config.is_direct_driver and arg.startswith("-Wl,"):
                    # Remove -Wl, prefix and split on commas (e.g., "-Wl,-rpath,/path" -> ["-rpath", "/path"])
                    # For now, we'll handle common cases; complex -Wl, args might need more sophisticated handling
                    processed_arg = arg[4:]  # Strip "-Wl,"

                # Handle macOS version flag: convert -mmacos-version-min=X.Y to -macos_version_min X.Y
                if processed_arg.startswith("-mmacos-version-min="):
                    version = processed_arg.split("=", 1)[1]
                    filtered_args.append("-macos_version_min")
                    filtered_args.append(version)
                    # Keep library search path flags

                elif processed_arg.startswith("-L"):
                    filtered_args.append(processed_arg)

                    # Keep MSVC library search paths (clang-cl spells them `/clang:/LIBPATH:`)
                elif _msvc_libpath(processed_arg):
                    filtered_args.append(_msvc_libpath(processed_arg))

                    # Keep sysroot flags (as single or two-part arguments)

                elif processed_arg == "--sysroot" or processed_arg.startswith("--sysroot="):
                    filtered_args.append(processed_arg)
                    if processed_arg == "--sysroot" and i + 1 < len(link_args):
                        # Two-part argument, keep the next arg too
                        filtered_args.append(link_args[i + 1])
                        skip_next = True

                    # Keep dynamic linker flags
                elif processed_arg.startswith("--dynamic-linker") or processed_arg == "--dynamic-linker":
                    filtered_args.append(processed_arg)
                    if processed_arg == "--dynamic-linker" and i + 1 < len(link_args):
                        filtered_args.append(link_args[i + 1])
                        skip_next = True

                    # Keep rpath-related flags
                elif processed_arg.startswith("-rpath") or processed_arg.startswith("--rpath"):
                    filtered_args.append(processed_arg)
            link_args = filtered_args

    if "LIB" in link_env:
        # Needed to ensure that link.exe will use msvcrt.lib from the cc_toolchain,
        # and not a non-hermetic system version.
        # https://github.com/bazelbuild/rules_rust/issues/3256
        # I don't see a good way to stop rustc from adding the non-hermetic library search path,
        # so put our cc_toolchain library search path on the command line where it has
        # precedence over the non-hermetic path injected by rustc.
        link_args.extend([
            "-LIBPATH:" + element
            for element in link_env["LIB"].split(";")
        ])

    return link_args

def get_linker_and_args(ctx, crate_type, toolchain, cc_toolchain, feature_configuration, rpaths, add_flags_for_binary = False):
    """Gathers cc_common linker information

    The values are expanded during analysis, so paths of generated files are
    not path mapped. Rustc actions defer the expansion instead, see
    `_get_linker_config`.

    Args:
        ctx (ctx): The current target's context object
        crate_type (str): The target crate's type (i.e. "bin", "proc-macro", etc.).
        toolchain (rust_toolchain): The current Rust toolchain.
        cc_toolchain (CcToolchain): cc_toolchain for which we are creating build variables.
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        rpaths (depset): Depset of directories where loader will look for libraries at runtime.
        add_flags_for_binary (bool, optional): Whether to add "bin" link flags to the command regardless of `crate_type`.


    Returns:
        tuple: A tuple of the following items:
            - (str): The tool path for given action.
            - (bool): Whether or not the linker is a direct driver (e.g. `ld`) vs a wrapper (e.g. `gcc`).
            - (sequence): A flattened command line flags for given action.
            - (dict): Environment variables to be set for given action.
    """
    linker_config = _get_linker_config(
        ctx,
        crate_type,
        toolchain,
        cc_toolchain,
        feature_configuration,
        rpaths,
        add_flags_for_binary = add_flags_for_binary,
    )
    link_env = _get_linker_env(linker_config)
    return (
        _get_linker_path(linker_config),
        linker_config.is_direct_driver,
        _expand_linker_args(linker_config, link_env),
        link_env,
    )

def _has_generated_path(ctx, values):
    """Checks strings expanded from the C++ toolchain for paths into the output tree.

    Bazel only applies an action's path mapper to `cc_common` once it includes
    https://github.com/bazelbuild/bazel/pull/30789, which
    `--@rules_rust//rust/settings:experimental_cc_common_supports_path_mapping`
    declares. Until then a generated linker (the `cc_wrapper.sh` of
    `apple_support`), linker script or sysroot keeps its configuration
    specific path under `--experimental_output_paths=strip` while the file is
    staged under `bazel-out/cfg`. The environment of an action is never
    mapped.

    Args:
        ctx (ctx): The current target's context object
        values (list): Strings from `cc_common`: the linker, `dlltool`, the link arguments or the link environment.

    Returns:
        bool: True if any value names a generated file.
    """
    output_root = ctx.bin_dir.path.split("/")[0] + "/"
    for value in values:
        if output_root in value.replace("\\", "/"):
            return True
    return False

def _get_dlltool_path(feature_configuration):
    """Derives dlltool's path from the C++ linker. Usable as a `map_each` callback."""
    return dlltool_path_from_linker_path(cc_common.get_tool_for_action(
        feature_configuration = feature_configuration,
        action_name = CPP_LINK_EXECUTABLE_ACTION_NAME,
    ))

# The environment variables rustc reads the Apple deployment target from,
# keyed by the OS names clang accepts in a `-target` triple and in
# `-m<os>-version-min=`.
_APPLE_DEPLOYMENT_TARGET_ENV = {
    "ios": "IPHONEOS_DEPLOYMENT_TARGET",
    "iphoneos": "IPHONEOS_DEPLOYMENT_TARGET",
    "macos": "MACOSX_DEPLOYMENT_TARGET",
    "macosx": "MACOSX_DEPLOYMENT_TARGET",
    "tvos": "TVOS_DEPLOYMENT_TARGET",
    "visionos": "XROS_DEPLOYMENT_TARGET",
    "watchos": "WATCHOS_DEPLOYMENT_TARGET",
    "xros": "XROS_DEPLOYMENT_TARGET",
}

def _split_os_version(os_version):
    """Splits `macosx26.0` into `("macosx", "26.0")`. The version may be empty."""
    for i in range(len(os_version)):
        if os_version[i].isdigit():
            return os_version[:i], os_version[i:]
    return os_version, ""

def apple_deployment_target_env(link_args):
    """Derives the Apple deployment target variable rustc expects from linker arguments.

    An Apple cc_toolchain tells clang its deployment target through the
    `-target` triple (e.g. `arm64-apple-macosx26.0`) or `-m<os>-version-min=`.
    rustc does not read the link args it forwards: it takes the deployment
    target from `MACOSX_DEPLOYMENT_TARGET` and its per-OS siblings and, when
    those are unset, from its own default, which it passes to the linker as
    `-m<os>-version-min=`. clang then warns about the conflicting options on
    every link (bazelbuild/rules_rust#4149).

    As in clang, a version carried by the last `-target` triple wins over
    `-m<os>-version-min=`.

    Args:
        link_args (list): The linker arguments forwarded to rustc.

    Returns:
        dict: The deployment target variable to set for rustc, if any.
    """
    triple = None
    version_min = None
    for i, arg in enumerate(link_args):
        if arg == "-target" and i + 1 < len(link_args):
            triple = link_args[i + 1]
        elif arg.startswith("--target="):
            triple = arg[len("--target="):]
        elif arg.startswith("-m") and "-version-min=" in arg:
            version_min = arg[len("-m"):].split("-version-min=", 1)

    os, version = None, None
    if triple:
        parts = triple.split("-")
        if len(parts) >= 3 and parts[1] == "apple":
            os, version = _split_os_version(parts[2])
    if not version and version_min:
        # `-mios-simulator-version-min=` names the OS before the environment.
        os, version = version_min[0].split("-")[0], version_min[1]

    var = _APPLE_DEPLOYMENT_TARGET_ENV.get(os)
    if not var or not version:
        return {}
    return {var: version}

def symlink_for_ambiguous_lib(actions, toolchain, crate_info, lib):
    """Constructs a disambiguating symlink for a library dependency.

    Args:
      actions (Actions): The rule's context actions object.
      toolchain: The Rust toolchain object.
      crate_info (CrateInfo): The target crate's info.
      lib (File): The library to symlink to.

    Returns:
      (File): The disambiguating symlink for the library.
    """
    # FIXME: Once the relative order part of the native-link-modifiers rustc
    # feature is stable, we should be able to eliminate the need to construct
    # symlinks by passing the full paths to the libraries.
    # https://github.com/rust-lang/rust/issues/81490.

    # Take the absolute value of hash() since it could be negative.
    path_hash = abs(hash(lib.path))
    lib_name = get_lib_name_for_windows(lib) if toolchain.target_abi == "msvc" else get_lib_name_default(lib)

    if toolchain.target_abi == "msvc":
        prefix = ""
        extension = ".lib"
    elif lib_name.endswith(".pic"):
        # Strip the .pic suffix
        lib_name = lib_name[:-4]
        prefix = "lib"
        extension = ".pic.a"
    else:
        prefix = "lib"
        extension = ".a"

    # Ensure the symlink follows the lib<name>.a pattern on Unix-like platforms
    # or <name>.lib on Windows.
    # Add a hash of the original library path to disambiguate libraries with the same basename.
    symlink_name = "{}{}-{}{}".format(prefix, lib_name, path_hash, extension)

    # Add the symlink to a target crate-specific _ambiguous_libs/ subfolder,
    # to avoid possible collisions with sibling crates that may depend on the
    # same ambiguous libraries.
    symlink = actions.declare_file("_ambiguous_libs/" + crate_info.output.basename + "/" + symlink_name)
    actions.symlink(
        output = symlink,
        target_file = lib,
        progress_message = "Creating symlink to ambiguous lib: {}".format(lib.path),
    )
    return symlink

def _disambiguate_libs(actions, toolchain, crate_info, dep_info, use_pic):
    """Constructs disambiguating symlinks for ambiguous library dependencies.

    The symlinks are all created in a _ambiguous_libs/ subfolder specific to
    the target crate to avoid possible collisions with sibling crates that may
    depend on the same ambiguous libraries.

    Args:
      actions (Actions): The rule's context actions object.
      toolchain: The Rust toolchain object.
      crate_info (CrateInfo): The target crate's info.
      dep_info: (DepInfo): The target crate's dependency info.
      use_pic: (boolean): Whether the build should use PIC.

    Returns:
      dict[String, File]: A mapping from ambiguous library paths to their
        disambiguating symlink.
    """
    # FIXME: Once the relative order part of the native-link-modifiers rustc
    # feature is stable, we should be able to eliminate the need to construct
    # symlinks by passing the full paths to the libraries.
    # https://github.com/rust-lang/rust/issues/81490.

    # A dictionary from file paths of ambiguous libraries to the corresponding
    # symlink.
    ambiguous_libs = {}

    # A dictionary maintaining a mapping from preferred library name to the
    # last visited artifact with that name.
    visited_libs = {}
    for link_input in dep_info.transitive_noncrates.to_list():
        for lib in link_input.libraries:
            # FIXME: Dynamic libs are not disambiguated right now, there are
            # cases where those have a non-standard name with version (e.g.,
            # //test/unit/versioned_libs). We hope that the link modifiers
            # stabilization will come before we need to make this work.
            if _is_dylib(lib):
                continue
            artifact = get_preferred_artifact(lib, use_pic)
            name = get_lib_name_for_windows(artifact) if toolchain.target_os.startswith("windows") else get_lib_name_default(artifact)

            # On Linux-like platforms, normally library base names start with
            # `lib`, following the pattern `lib[name].(a|lo)` and we pass
            # -lstatic=name.
            # On Windows, the base name looks like `name.lib` and we pass
            # -lstatic=name.
            # FIXME: Under the native-link-modifiers unstable rustc feature,
            # we could use -lstatic:+verbatim instead.
            needs_symlink_to_standardize_name = (
                toolchain.target_os.startswith(("linux", "mac", "darwin")) and
                artifact.basename.endswith(".a") and not artifact.basename.startswith("lib")
            ) or (
                toolchain.target_os.startswith("windows") and not artifact.basename.endswith(".lib")
            )

            # Detect cases where we need to disambiguate library dependencies
            # by constructing symlinks.
            if (
                needs_symlink_to_standardize_name or
                # We have multiple libraries with the same name.
                (name in visited_libs and visited_libs[name].path != artifact.path)
            ):
                # Disambiguate the previously visited library (if we just detected
                # that it is ambiguous) and the current library. Key the
                # `ambiguous_libs` dict on `short_path` (root-relative,
                # configuration-independent) rather than `path` so that the
                # lookup in `portable_link_flags` keeps matching when path
                # mapping rewrites `.path` to the `bazel-out/cfg/bin/...`
                # prefix at argv-expansion time.
                if name in visited_libs:
                    old_short_path = visited_libs[name].short_path
                    if old_short_path not in ambiguous_libs:
                        ambiguous_libs[old_short_path] = symlink_for_ambiguous_lib(actions, toolchain, crate_info, visited_libs[name])
                ambiguous_libs[artifact.short_path] = symlink_for_ambiguous_lib(actions, toolchain, crate_info, artifact)

            visited_libs[name] = artifact
    return ambiguous_libs

def _depend_on_metadata(crate_info, depend_on_metadata = None):
    """Determines if we can depend on metadata for this crate.

    By default (when pipelining is disabled or when the crate type needs to link against
    objects) we depend on the set of object files (.rlib).
    When pipelining is enabled and the crate type supports depending on metadata,
    we depend on metadata files only (.rmeta).
    Callers can override this: rustdoc tests always depend on objects, and actions that
    only emit metadata (clippy) always depend on metadata.

    Args:
        crate_info (CrateInfo): The Crate to determine this for.
        depend_on_metadata (bool, optional): `True` to always depend on metadata, `False` to always
            depend on objects, `None` to infer it from the crate type.

    Returns:
        Whether we can depend on metadata for this crate.
    """
    if depend_on_metadata != None:
        return depend_on_metadata

    return crate_info.type in ("rlib", "lib")

def collect_inputs(
        ctx,
        file,
        files,
        linkstamps,
        toolchain,
        cc_toolchain,
        feature_configuration,
        crate_info,
        dep_info,
        build_info,
        lint_files,
        stamp = False,
        depend_on_metadata = None,
        experimental_use_cc_common_link = False,
        include_linker_inputs = False,
        include_link_flags = True,
        sysroot_files = None):
    """Gather's the inputs and required input information for a rustc action

    Args:
        ctx (ctx): The rule's context object.
        file (struct): A struct containing files defined in label type attributes marked as `allow_single_file`.
        files (struct): A struct of all inputs (`ctx.files`). When aspects are involved, the rule context
            may not correspond to a rust target, so check that files attributes are present before accessing them.
        linkstamps (depset): A depset of CcLinkstamps that need to be compiled and linked into all linked binaries.
        toolchain (rust_toolchain): The current `rust_toolchain`.
        cc_toolchain (CcToolchainInfo): The current `cc_toolchain`.
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        crate_info (CrateInfo): The Crate information of the crate to process build scripts for.
        dep_info (DepInfo): The target Crate's dependency information.
        build_info (BuildInfo): The target Crate's build settings.
        lint_files (list): List of files with rustc args for the Crate's lint settings.
        stamp (bool, optional): Whether or not to unconditionally include workspace status files in
            `compile_inputs`. Callers that rely on `construct_arguments` gating should pass
            `stamp = False` and attach `[ctx.version_file, ctx.info_file]` only when
            `args.uses_stamp` is True. For more details see
            https://docs.bazel.build/versions/main/user-manual.html#flag--stamp
        depend_on_metadata (bool, optional): Whether dependencies are metadata (`.rmeta`) rather than objects
            (`.rlib`). `True` for actions that only emit metadata, `False` to force objects even for libraries
            (rustdoc tests), `None` to infer it from the crate type.
        experimental_use_cc_common_link (bool, optional): Whether rules_rust uses cc_common.link to link
            rust binaries.
        include_linker_inputs (bool, optional): Whether to include linker inputs in transitive dependencies.
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
        sysroot_files (depset, optional): The sysroot the action runs from, in place of the `rust_toolchain`'s:
            the `all_files` of a `rustdoc_toolchain` or `clippy_toolchain`, which mirror the `rust_toolchain`'s
            tree. The toolchain's `support_files` are added either way, so the action depends on one sysroot.

    Returns:
        tuple: A tuple: A tuple of the following items:
            - (list): A list of all build info `OUT_DIR` File objects
            - (File|None): The `File` of the current build info's `OUT_DIR`,
              or `None` when no build script supplies one.
            - (File): An optional path to a generated environment file from a `cargo_build_script` target
            - (depset[File]): All direct and transitive build flag files from the current build info
            - (list[File]): Linkstamp outputs
            - (dict[String, File]): Ambiguous libs, see `_disambiguate_libs`.
    """
    linker_script = getattr(file, "linker_script", None)

    # TODO: As of writing this comment Bazel used Java CcToolchainInfo.
    # However there is ongoing work to rewrite provider in Starlark.
    # rules_rust is not coupled with Bazel release. Remove conditional and change to
    # _linker_files once Starlark CcToolchainInfo is visible to Bazel.
    # https://github.com/bazelbuild/rules_rust/issues/2425
    # Whether this action runs the linker. One which only produces an rlib or
    # metadata does not.
    links = crate_info.type not in ("lib", "rlib") or include_linker_inputs

    # The linker's files, the C++ runtime libraries and the files build
    # scripts of dependencies provide for linking are only inputs of actions
    # which link.
    link_inputs = links or not toolchain._incompatible_do_not_include_link_inputs_in_rlib_compile_inputs

    # rustc runs `dlltool` to build the import libraries a `windows-gnu` rlib
    # bundles, and without `rust_toolchain.dlltool` it is found next to the
    # C++ toolchain's linker.
    needs_cc_dlltool = toolchain.target_os == "windows" and toolchain.target_abi != "msvc" and not toolchain.dlltool

    if not cc_toolchain or not (link_inputs or needs_cc_dlltool):
        linker_depset = depset()
    elif hasattr(cc_toolchain, "_linker_files"):
        linker_depset = cc_toolchain._linker_files
    else:
        linker_depset = cc_toolchain.linker_files()
    compilation_mode = ctx.var["COMPILATION_MODE"]

    use_pic = should_use_pic(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_type = crate_info.type,
        compilation_mode = compilation_mode,
        toolchain = toolchain,
    )

    # Pass linker inputs only for linking-like actions, not for example where
    # the output is rlib. This avoids quadratic behavior where transitive noncrates are
    # flattened on each transitive rust_library dependency.
    libs_from_linker_inputs = []
    ambiguous_libs = {}
    if links:
        linker_inputs = dep_info.transitive_noncrates.to_list()
        ambiguous_libs = _disambiguate_libs(ctx.actions, toolchain, crate_info, dep_info, use_pic)
        libs_from_linker_inputs = _collect_libs_from_linker_inputs(linker_inputs, use_pic) + [
            additional_input
            for linker_input in linker_inputs
            for additional_input in linker_input.additional_inputs
        ] + ambiguous_libs.values()

    # Compute linkstamps. Use the inputs of the binary as inputs to the
    # linkstamp action to ensure linkstamps are rebuilt whenever binary inputs
    # change.
    linkstamp_outs = []

    transitive_crate_outputs = dep_info.transitive_crate_outputs
    if _depend_on_metadata(crate_info, depend_on_metadata):
        transitive_crate_outputs = dep_info.transitive_metadata_outputs

    nolinkstamp_compile_direct_inputs = []
    if build_info:
        if build_info.rustc_env:
            nolinkstamp_compile_direct_inputs.append(build_info.rustc_env)
        if build_info.flags:
            nolinkstamp_compile_direct_inputs.append(build_info.flags)

    # The old default behavior was to include data files at compile time.
    # This flag controls whether to include data files in compile_data.
    if not toolchain._incompatible_do_not_include_data_in_compile_data and hasattr(files, "data"):
        nolinkstamp_compile_direct_inputs += files.data

    if toolchain.target_json:
        nolinkstamp_compile_direct_inputs.append(toolchain.target_json)

    if linker_script:
        nolinkstamp_compile_direct_inputs.append(linker_script)

    if not cc_toolchain or not link_inputs:
        runtime_libs = depset()
    elif crate_info.type in ["dylib", "cdylib"]:
        # For shared libraries we want to link C++ runtime library dynamically
        # (for example libstdc++.so or libc++.so).
        runtime_libs = cc_toolchain.dynamic_runtime_lib(feature_configuration = feature_configuration)
    else:
        runtime_libs = cc_toolchain.static_runtime_lib(feature_configuration = feature_configuration)

    if sysroot_files == None:
        toolchain_files = [toolchain.all_files]
    else:
        toolchain_files = [sysroot_files, toolchain.support_files]

    nolinkstamp_compile_inputs = depset(
        nolinkstamp_compile_direct_inputs +
        ([] if experimental_use_cc_common_link else libs_from_linker_inputs),
        transitive = [
            crate_info.srcs,
            transitive_crate_outputs,
            crate_info.compile_data,
            dep_info.transitive_proc_macro_data,
        ] + toolchain_files + ([] if experimental_use_cc_common_link else [
            runtime_libs,
            linker_depset,
        ]),
    )

    # Register linkstamps when linking with rustc (when linking with
    # cc_common.link linkstamps are handled by cc_common.link itself).
    if not experimental_use_cc_common_link and crate_info.type in ("bin", "cdylib", "proc-macro"):
        # There is no other way to register an action for each member of a depset than
        # flattening the depset as of 2021-10-12. Luckily, usually there is only one linkstamp
        # in a build, and we only flatten the list on binary targets that perform transitive linking,
        # so it's extremely unlikely that this call to `to_list()` will ever be a performance
        # problem.
        for linkstamp in linkstamps.to_list():
            # The linkstamp output path is based on the binary crate
            # name and the input linkstamp path. This is to disambiguate
            # the linkstamp outputs produced by multiple binary crates
            # that depend on the same linkstamp. We use the same pattern
            # for the output name as the one used by native cc rules.
            out_name = "_objs/" + crate_info.output.basename + "/" + linkstamp.file().path[:-len(linkstamp.file().extension)] + "o"
            linkstamp_out = ctx.actions.declare_file(out_name)
            linkstamp_outs.append(linkstamp_out)
            cc_common.register_linkstamp_compile_action(
                actions = ctx.actions,
                cc_toolchain = cc_toolchain,
                feature_configuration = feature_configuration,
                source_file = linkstamp.file(),
                output_file = linkstamp_out,
                compilation_inputs = linkstamp.hdrs(),
                inputs_for_validation = nolinkstamp_compile_inputs,
                label_replacement = str(ctx.label),
                output_replacement = crate_info.output.path,
            )

    # If stamping is enabled include the volatile and stable status info file
    stamp_info = [ctx.version_file, ctx.info_file] if stamp else []

    compile_inputs = depset(
        linkstamp_outs + stamp_info,
        transitive = [
            nolinkstamp_compile_inputs,
        ],
    )

    build_script_compile_inputs, out_dir, build_env_file, build_flags_files = _process_build_scripts(
        build_info = build_info,
        dep_info = dep_info,
        crate_type = crate_info.type,
        is_test = crate_info.is_test,
        include_link_flags = include_link_flags,
        include_transitive_data = not toolchain._incompatible_do_not_include_transitive_data_in_compile_inputs,
        include_transitive_build_script_data = link_inputs,
    )

    # TODO(parkmycar): Cleanup the handling of lint_files here.
    if lint_files:
        build_flags_files = depset(lint_files, transitive = [build_flags_files])

    # For backwards compatibility, we also check the value of the `rustc_env_files` attribute when
    # `crate_info.rustc_env_files` is not populated.
    build_env_files = crate_info.rustc_env_files if crate_info.rustc_env_files else getattr(files, "rustc_env_files", [])
    if build_env_file:
        build_env_files = list(build_env_files)
        build_env_files.append(build_env_file)
    compile_inputs = depset(build_env_files + lint_files, transitive = [build_script_compile_inputs, compile_inputs])
    return compile_inputs, out_dir, build_env_files, build_flags_files, linkstamp_outs, ambiguous_libs

def _will_emit_object_file(emit):
    for e in emit:
        if type(e) in ["tuple", "list"] and len(e) == 2:
            if e[0] == "obj":
                return True
        elif type(e) == "string" and (e == "obj" or e.startswith("obj=")):
            return True
    return False

def _remove_codegen_units(flag):
    return None if flag.startswith("-Ccodegen-units") else flag

def _should_add_oso_prefix(toolchain):
    """Whether to add -oso_prefix to strip absolute paths from N_OSO entries.

    On macOS, ld64 embeds absolute paths in N_OSO stab entries which breaks
    build reproducibility. The -oso_prefix flag strips a prefix from these
    entries.

    Both Apple's ld64 and lld-macho support -oso_prefix. For indirect linker
    drivers (cc/clang), the flag is passed as -Wl,-oso_prefix,<prefix>.

    Args:
        toolchain (rust_toolchain): The current Rust toolchain.

    Returns:
        bool: True if -oso_prefix should be added.
    """
    if not toolchain.target_os.startswith(("mac", "darwin", "ios")):
        return False

    return True

def _extract_allowed_unstable_features_from_flags(rust_flags, all_allowed_unstable_features):
    other_flags = []
    for flag in rust_flags:
        if type(flag) == "string":
            if flag.startswith("-Zallow-features="):
                all_allowed_unstable_features.extend(flag.removeprefix("-Zallow-features=").split(","))
            else:
                other_flags.append(flag)
        else:
            # It's a tuple/list (format_string, File), or at least not a string.
            # We assume it's not a -Zallow-features flag.
            other_flags.append(flag)
    return other_flags

# buildifier: disable=make-location
def has_location_expansion(values):
    """Return True if any string in `values` contains a Bazel location-expansion directive.

    Args:
        values: Iterable of strings (e.g. `rustc_flags`, or `rustc_env.values()`).

    Returns:
        bool: True if any value contains `$(location ...)`, `$(locations ...)`,
        `$(execpath ...)`, or `$(execpaths ...)`.
    """
    for value in values:
        for directive in ("$(location ", "$(locations ", "$(execpath ", "$(execpaths "):
            if directive in value:
                return True
    return False

def _args_map_bin_dir(file):
    """Extract `bazel-out/<config>/bin` from a File whose path lives in the configuration's bin directory.

    Evaluated at action-execution time so that Bazel's path mapping (`--experimental_output_paths=strip`) can
    rewrite the `<config>` segment to `cfg` before we slice it off.
    """
    return "/".join(file.path.split("/", 3)[:3])

def dlltool_path_from_linker_path(linker_path):
    """Derives the path to `dlltool`, which MinGW ships next to the linker.

    Args:
        linker_path (str): Path to the cc_toolchain's linker executable.

    Returns:
        str: The derived path, or None if `linker_path` has no directory component.
    """
    sep = max(linker_path.rfind("/"), linker_path.rfind("\\"))
    if sep < 0:
        return None

    suffix = linker_path[-4:].lower()
    return "{}dlltool{}".format(linker_path[:sep + 1], suffix if suffix == ".exe" else "")

_PROCESS_WRAPPER_SUBST_TOKENS = (
    "${pwd}",
    "${cargo_manifest_dir}",
    "${exec_root}",
    "${output_base}",
    "${out_dir}",
)

def _has_stamp_placeholder(env_dict):
    """Returns True if any env value may contain a `{KEY}` stamp placeholder.

    `process_wrapper` substitutes `{KEY}` workspace status entries before
    `${...}` substitution tokens (see `util/process_wrapper/options.rs`), so a
    generic `${` prefix cannot be stripped (values such as `${BUILD_USER}` are
    still stamp-substituted). Only the known `process_wrapper` `${...}` tokens
    are stripped before scanning for a `{...}` pair, assuming no custom
    `--workspace_status_command` emits keys literally named `pwd`,
    `cargo_manifest_dir`, `exec_root`, `output_base`, or `out_dir`.

    Args:
        env_dict (dict[str, str]): Environment variables to inspect.

    Returns:
        bool: True if any value contains `{...}` after stripping known tokens.
    """
    for value in env_dict.values():
        cleaned = value
        for token in _PROCESS_WRAPPER_SUBST_TOKENS:
            # Replace with a space rather than "" so nested patterns like
            # "${cargo_manifest_${pwd}dir}" cannot splice into another known token.
            cleaned = cleaned.replace(token, " ")
        idx = cleaned.find("{")
        if idx != -1 and cleaned.find("}", idx + 1) != -1:
            return True
    return False

def construct_arguments(
        *,
        ctx,
        attr,
        file,
        toolchain,
        cc_toolchain,
        feature_configuration,
        crate_info,
        dep_info,
        linkstamp_outs,
        ambiguous_libs,
        output_hash,
        rust_flags,
        out_dir,
        build_env_files,
        build_flags_files,
        tool_file = None,
        tool_path = None,
        sysroot_anchor = None,
        tool_flags = [],
        emit = ["dep-info", "link"],
        force_all_deps_direct = False,
        add_flags_for_binary = False,
        include_link_flags = True,
        stamp = False,
        remap_path_prefix = ".",
        use_json_output = False,
        build_metadata = False,
        depend_on_metadata = None,
        skip_expanding_rustc_env = False,
        require_explicit_unstable_features = False,
        error_format = None,
        allowed_unstable_rust_features = None,
        link_std_dylib = False,
        bin_link_flags = None):
    """Builds an Args object containing common rustc flags

    Args:
        ctx (ctx): The rule's context object
        attr (struct): The attributes for the target. These may be different from ctx.attr in an aspect context.
        file (struct): A struct containing files defined in label type attributes marked as `allow_single_file`.
        toolchain (rust_toolchain): The current target's `rust_toolchain`
        cc_toolchain (CcToolchain): The CcToolchain for the current target.
        feature_configuration (FeatureConfiguration): Class used to construct command lines from CROSSTOOL features.
        crate_info (CrateInfo): The CrateInfo provider of the target crate
        dep_info (DepInfo): The DepInfo provider of the target crate
        linkstamp_outs (list): Linkstamp outputs of native dependencies
        ambiguous_libs (dict): Ambiguous libs, see `_disambiguate_libs`
        output_hash (str): The hashed path of the crate root
        rust_flags (list or Args): Additional flags to pass to rustc. Accepts
            either a plain `list[str | (str, File)]` (folded into the main
            `rustc_flags` `Args` so flags intermix with the rest of the
            command line, with any `-Zallow-features=` entries extracted and
            merged with `unstable_rust_features_config`) or a
            `ctx.actions.args()` `Args` object (returned on the `args` struct
            as `extra_rustc_flags` and appended to `args.all` as a separate
            entry, since `Args` cannot be merged with one another). The
            `Args` form is opaque at analysis time, so any
            `-Zallow-features=` it carries passes through to rustc
            unchanged — callers that need it merged with
            `unstable_rust_features_config` should keep using the list form.
            Use the `Args` form when the caller needs `Args.add_all` features
            such as `map_each`. For individual `File`-derived flags that must
            be rewritten by Bazel path mapping, they can be passed as
            `(format_string, File)` tuples within the list form (e.g.
            `("-Zsplit-dwarf-out-dir=%s", dwo_outputs)`).
        out_dir (File, optional): The build script's output directory.
            When provided, the directory is handed to `process_wrapper`
            via an explicit `--out-dir <path>` arg sourced from a
            `File`-typed `Args` entry. `process_wrapper` then
            materializes `OUT_DIR=${pwd}/<path>` in the child process's
            environment. Routing the path through a `File`-typed arg lets
            Bazel's path mapping (`--experimental_output_paths=strip`)
            rewrite it to the `bazel-out/cfg/bin/...` prefix at argv-
            expansion time when the action advertises
            `supports-path-mapping`. When omitted (or `None`), no
            `OUT_DIR` env var is set; callers (such as `rustdoc`) that
            need different `OUT_DIR` semantics—e.g. setting it from a
            `short_path` for actions that run from runfiles—can populate
            the returned `env` dict themselves.
        build_env_files (list): Files containing rustc environment variables, for instance from `cargo_build_script` actions.
        build_flags_files (depset): The output files of a `cargo_build_script` actions containing rustc build flags
        tool_path (str): Path to rustc. Used as a fallback when `tool_file` is
            not provided. When `tool_file` is provided, this string is ignored.
        tool_file (File, optional): The `File` representing the tool to invoke
            (e.g. `toolchain.rustc`, `clippy_executable`). When provided, it is
            added to the `Args` as a `File` so that Bazel's path mapping
            (`--experimental_output_paths=strip`) can rewrite its location.
            Falls back to `tool_path` (a plain string) when `None`.
        sysroot_anchor (File, optional): The anchor of the sysroot to pass as `--sysroot`, when the tool runs
            from a companion toolchain's sysroot rather than the `rust_toolchain`'s. Defaults to the latter.
        tool_flags (list, optional): Flags of the tool's own toolchain, such as
            `rustdoc_toolchain.extra_rustdoc_flags`, added after the `rust_toolchain`'s `extra_rustc_flags`
            and before `rust_flags`, so that targets and the command line can override them.
        emit (list): Values for the --emit flag to rustc.
        force_all_deps_direct (bool, optional): Whether to pass the transitive rlibs with --extern
            to the commandline as opposed to -L.
        add_flags_for_binary (bool, optional): Whether to add "bin" link flags to the command regardless of `emit` and `crate_type`.
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
        stamp (bool, optional): Whether or not workspace status stamping is enabled. When True,
            workspace status flags are only added to `process_wrapper_flags` (and `args.uses_stamp`
            is set to True) if `build_env_files` is non-empty or a value in `env` or
            `ctx.configuration.default_shell_env` may contain a `{KEY}` stamp placeholder.
            Environment entries mutated by the caller after `construct_arguments` returns are not
            scanned. For more details see
            https://docs.bazel.build/versions/main/user-manual.html#flag--stamp
        remap_path_prefix (str, optional): A value used to remap `${pwd}`, `${exec_root}`, and `${output_base}` to.
            If set to None, no remapping will be applied. On macOS, also adds `-oso_prefix` to strip absolute paths
            from N_OSO linker entries.
        use_json_output (bool): Have rustc emit json and process_wrapper parse json messages to output rendered output.
        build_metadata (bool): Generate CLI arguments for building *only* .rmeta files. This requires use_json_output.
        depend_on_metadata (bool, optional): Whether dependencies are metadata (`.rmeta`) rather than objects
            (`.rlib`). `True` for actions that only emit metadata, `False` to force objects even if metadata is
            available, `None` to infer it from the crate type.
        skip_expanding_rustc_env (bool): Whether to skip expanding CrateInfo.rustc_env_attr
        require_explicit_unstable_features (bool): Whether to require all unstable features to be explicitly opted in to using `-Zallow-features=...`.
        error_format (str, optional): Error format to pass to the `--error-format` command line argument. If set to None, uses the "_error_format" entry in `attr`.
        allowed_unstable_rust_features (list, optional): List of unstable Rust language features allowed for this target.
        link_std_dylib (bool): Whether to dynamically link the Rust standard library using `--prefer-dynamic`.
        bin_link_flags (File, optional): Binary-scoped build-script arguments, selected by `cargo_bin_name`.

    Returns:
        tuple: A tuple of the following items
            - (struct): A struct of arguments used to run the `Rustc` action
                - process_wrapper_flags (Args): Arguments for the process wrapper
                - rustc_path (Args): Arguments for invoking rustc via the process wrapper
                - rustc_flags (Args): Rust flags for the Rust compiler
                - uses_stamp (bool): Whether workspace status files (`ctx.version_file` and
                    `ctx.info_file`) were passed to `process_wrapper` and must be included in
                    the action's inputs
                - all (list): A list of all `Args` objects in the order listed above.
                    This is to be passed to the `arguments` parameter of actions
            - (dict): Common rustc environment variables (mutations made by callers after
                `construct_arguments` returns are not scanned for stamp placeholders)
    """
    if build_metadata and not use_json_output:
        fail("build_metadata requires parse_json_output")

    output_dir = crate_info.output.dirname
    linker_script = getattr(file, "linker_script", None)

    env = _get_rustc_env(attr, toolchain, crate_info.name)

    # Wrapper args first
    process_wrapper_flags = ctx.actions.args()

    for build_env_file in build_env_files:
        process_wrapper_flags.add("--env-file", build_env_file)

    process_wrapper_flags.add_all(build_flags_files, before_each = "--arg-file")
    if bin_link_flags:
        process_wrapper_flags.add("--bin-arg-file", bin_link_flags)
        process_wrapper_flags.add("--cargo-bin-name", getattr(attr, "cargo_bin_name", "") or ctx.label.name)

    all_allowed_unstable_features = []
    if getattr(ctx.attr, "unstable_rust_features_config", None):
        all_allowed_unstable_features.extend(ctx.attr.unstable_rust_features_config[UnstableRustFeaturesInfo].unstable_rust_features_config(ctx.label))

    if allowed_unstable_rust_features != None:
        all_allowed_unstable_features.extend(allowed_unstable_rust_features)

    # Certain rust build processes expect to find files from the environment
    # variable `$CARGO_MANIFEST_DIR`. Examples of this include pest, tera,
    # asakuma.
    #
    # The compiler and by extension proc-macros see the current working
    # directory as the Bazel exec root. This is what `$CARGO_MANIFEST_DIR`
    # would default to but is often the wrong value (e.g. if the source is in a
    # sub-package or if we are building something in an external repository).
    # Hence, we need to set `CARGO_MANIFEST_DIR` explicitly.
    #
    # Since we cannot get the `exec_root` from starlark, we cheat a little and
    # use `${pwd}` which resolves the `exec_root` at action execution time.
    process_wrapper_flags.add("--subst", "pwd=${pwd}")
    process_wrapper_flags.add("--subst", "exec_root=${exec_root}")
    process_wrapper_flags.add("--subst", "output_base=${output_base}")

    if crate_info.root.is_source:
        # Both ctx.label.workspace_root and ctx.label.package are relative paths
        # and either can be empty strings. Avoid trailing/double slashes in the path.
        components = "${{pwd}}/{}/{}".format(ctx.label.workspace_root, ctx.label.package).split("/")
        env["CARGO_MANIFEST_DIR"] = "/".join([c for c in components if c])
    else:
        # transform_sources stages source inputs and compile_data under the binary
        # output tree whenever the crate has a generated input. Keep the manifest
        # directory next to those transformed inputs so proc macros can find them.
        # Derive the directory from a File so Bazel can apply path mapping.
        # `expand_directories = False` because rustdoc's `crate_info.output` is
        # a declared directory (the HTML tree) — we want its dirname, not its
        # contents.
        process_wrapper_flags.add_all(
            [crate_info.output],
            before_each = "--subst",
            format_each = "cargo_manifest_dir=%s",
            map_each = _get_dirname,
            expand_directories = False,
        )
        env["CARGO_MANIFEST_DIR"] = "${pwd}/${cargo_manifest_dir}"

    if out_dir != None:
        # Hand `OUT_DIR` to `process_wrapper` as an explicit
        # `--out-dir <path>` arg sourced from a `File`-typed `Args`
        # entry. `process_wrapper` then materializes
        # `OUT_DIR=${pwd}/<path>` in the child process's environment.
        # Bazel only rewrites argv strings that originate from `File`
        # objects, so this routing lets path mapping
        # (`--experimental_output_paths=strip`) rewrite the value to
        # the `bazel-out/cfg/bin/...` prefix when the action
        # advertises `supports-path-mapping`. Setting `OUT_DIR`
        # directly in the action's `env` dict would not work because
        # Bazel does not path-map env values.
        process_wrapper_flags.add_all(
            [out_dir],
            before_each = "--out-dir",
            expand_directories = False,
        )

    # Build script flag files reference `OUT_DIR`s through tokens written by
    # `cargo_build_script_runner` (see `redact_paths` there). The producing
    # script's own directory is `${out_dir}`, resolved per flag file right
    # here; any other build script's directory, forwarded through a `DEP_*`
    # variable, is `${out_dir:<short_path>}`, resolved from the
    # `--subst` entries added below. Every value is sourced from a `File`-typed
    # `Args` entry so Bazel path mapping (`--experimental_output_paths=strip`)
    # rewrites it, and neither the tokens nor the keys carry the configuration
    # segment of a path, so otherwise identical mapped actions are shared
    # across configurations (https://github.com/bazelbuild/rules_rust/issues/4355).
    #
    # `${out_dir}` is bound per file rather than globally because a graph can
    # contain the same build script in multiple configurations; a global or
    # label-keyed token would resolve some of those flags to the wrong
    # directory (https://github.com/bazelbuild/rules_rust/pull/4050).
    flag_out_dirs = {}
    for dep_build_info in dep_info.transitive_build_infos.to_list():
        if dep_build_info.out_dir:
            for flag_file in [
                dep_build_info.flags,
                dep_build_info.linker_flags,
                dep_build_info.link_search_paths,
                # Not every `BuildInfo` sets these, e.g. `cargo_dep_env`.
                getattr(dep_build_info, "cdylib_link_flags", None),
                getattr(dep_build_info, "bin_link_flags", None),
            ]:
                if flag_file:
                    flag_out_dirs[flag_file] = dep_build_info.out_dir
    for flag_file in build_flags_files.to_list() + ([bin_link_flags] if bin_link_flags else []):
        if flag_file in flag_out_dirs:
            process_wrapper_flags.add("--arg-file-out-dir")
            process_wrapper_flags.add(flag_file)
            process_wrapper_flags.add_all([flag_out_dirs[flag_file]], expand_directories = False)

    # `${out_dir:<short_path>}` for every transitive build script. The key is
    # the `out_dir`'s `short_path`, the same one `cargo_build_script` hands to
    # the runner alongside the real path. Two configurations of one build
    # script yield the same key; `process_wrapper` rejects a token that would
    # resolve ambiguously instead of picking one.
    for dep_build_info in dep_info.transitive_build_infos.to_list():
        if dep_build_info.out_dir:
            process_wrapper_flags.add_all(
                [dep_build_info.out_dir],
                before_each = "--subst",
                format_each = "out_dir:{}=%s".format(dep_build_info.out_dir.short_path),
                expand_directories = False,
            )

    # Arguments for launching rustc from the process wrapper. When a `File` is
    # provided via `tool_file`, add it directly so Bazel's path mapping can
    # rewrite the location; otherwise fall back to the bare string `tool_path`.
    rustc_path = ctx.actions.args()
    rustc_path.add("--")
    if tool_file != None:
        rustc_path.add(tool_file)
    else:
        rustc_path.add(tool_path)

    # If we're emitting an object file, remove any `-Ccodegen-units=` flags.
    # The build rules expect to see a single object file, not the multiple
    # object files that are produced when `-Ccodegen-units` (with a setting
    # greater than 1) is used.
    map_flag = _remove_codegen_units if _will_emit_object_file(emit) else None

    # Rustc arguments
    rustc_flags = ctx.actions.args()
    rustc_flags.set_param_file_format("multiline")
    rustc_flags.use_param_file("@%s", use_always = True)
    rustc_flags.add_all([(crate_info.root, crate_info.root_path)], map_each = _get_crate_root_path)
    rustc_flags.add(crate_info.name, format = "--crate-name=%s")
    rustc_flags.add(crate_info.type, format = "--crate-type=%s")

    if error_format == None:
        error_format = get_error_format(attr, "_error_format")

    if use_json_output:
        # If --error-format was set to json, we just pass the output through
        # Otherwise process_wrapper uses the "rendered" field.
        process_wrapper_flags.add("--rustc-output-format", "json" if error_format == "json" else "rendered")

        # Configure rustc json output by adding artifact notifications.
        # These will always be filtered out by process_wrapper and will be use to terminate
        # rustc when appropriate.
        json = ["artifacts"]
        if error_format == "short":
            json.append("diagnostic-short")
        elif error_format == "human" and toolchain.target_os != "windows":
            # If the os is not windows, we can get colorized output.
            json.append("diagnostic-rendered-ansi")

        rustc_flags.add_joined(json, format_joined = "--json=%s", join_with = ",")

        error_format = "json"

    if build_metadata:
        # Configure process_wrapper to terminate rustc when metadata are emitted
        process_wrapper_flags.add("--rustc-quit-on-rmeta", "true")
        if crate_info.rustc_rmeta_output:
            process_wrapper_flags.add("--output-file", crate_info.rustc_rmeta_output)
    elif crate_info.rustc_output:
        process_wrapper_flags.add("--output-file", crate_info.rustc_output)

    rustc_flags.add(error_format, format = "--error-format=%s")

    # Mangle symbols to disambiguate crates with the same name. Used for
    # rust_library (multiple versions of a crate) and rust_test (shares a
    # crate name with the underlying binary/library it tests).
    #
    # For final artifacts intended for distribution outside of Bazel, such as
    # rust_binary, rust_static_library and rust_shared_library, output_hash
    # is None and these flags are not added.
    if output_hash:
        rustc_flags.add(output_hash, format = "--codegen=metadata=-%s")
        rustc_flags.add(output_hash, format = "--codegen=extra-filename=-%s")

    # When every output is passed by path, `--out-dir` only holds rustc's
    # temporaries (`*.rcgu.o` and friends), which are named after the crate.
    # Give such actions a private directory, so two crates with the same name
    # in one package and configuration (e.g. two `rust_binary` targets with the
    # same `crate_name`, or two build scripts) never write or delete each
    # other's temporaries when actions run unsandboxed. The metadata action
    # keeps the shared directory: it writes its `.rmeta` there by name.
    private_out_dir = bool(
        output_dir and
        emit and
        not build_metadata and
        not crate_info.output.is_directory and
        all([kind in ("dep-info", "link") or type(kind) in ["tuple", "list"] for kind in emit]),
    )
    if private_out_dir:
        rustc_flags.add_all(
            [crate_info.output],
            map_each = _get_private_out_dir_path,
            format_each = "--out-dir=%s",
        )
    elif output_dir:
        # Emit `--out-dir=<place-to-put-outputs>`. Semantics depend on whether
        # `crate_info.output` is a file (rustc: rlib/binary) or a directory
        # (rustdoc: HTML tree):
        #   - File output -> the containing directory (`.dirname`); rustc writes
        #     the file there.
        #   - Directory output -> the directory path itself (`.path`); rustdoc
        #     writes its HTML tree into it.
        # Routing through `add_all([crate_info.output], map_each=...)` lets Bazel
        # path mapping (`--experimental_output_paths=strip`) rewrite the value
        # at execution time. `expand_directories = False` so directory-typed
        # outputs pass through as a single argv entry.
        rustc_flags.add_all(
            [crate_info.output],
            map_each = _get_out_dir_path,
            format_each = "--out-dir=%s",
            expand_directories = False,
        )

    compilation_mode = get_compilation_mode_opts(ctx, toolchain)
    rustc_flags.add(compilation_mode.opt_level, format = "--codegen=opt-level=%s")
    rustc_flags.add(compilation_mode.debug_info, format = "--codegen=debuginfo=%s")
    rustc_flags.add(compilation_mode.strip_level, format = "--codegen=strip=%s")

    # For determinism to help with build distribution and such
    if remap_path_prefix != None:
        # `--remap-path-prefix` flags are applied in reverse order. We need to
        # specify the outermost directory (output_base) first, so that it's
        # remapped last. Otherwise we can end up with a partial rewrite where
        # "/path/to/output_base/execroot" becomes "./execroot" rather than ".".
        rustc_flags.add("--remap-path-prefix=${{output_base}}={}".format(remap_path_prefix))
        rustc_flags.add("--remap-path-prefix=${{pwd}}={}".format(remap_path_prefix))
        rustc_flags.add("--remap-path-prefix=${{exec_root}}={}".format(remap_path_prefix))

    emit_without_paths = []
    for kind in emit:
        if kind == "link" and (private_out_dir or crate_info.type == "bin" or getattr(attr, "lib_name", "")):
            rustc_flags.add(crate_info.output, format = "--emit=link=%s")
        elif kind == "dep-info" and private_out_dir:
            # rustc writes dep-info before it creates `--out-dir`, so keep it at
            # its default path in the output's directory.
            rustc_flags.add_all(
                [crate_info.output],
                map_each = _get_out_dir_path,
                format_each = "--emit=dep-info=%s/" + crate_info.name + ("-" + output_hash if output_hash else "") + ".d",
            )
        elif type(kind) in ["tuple", "list"] and len(kind) == 2:
            # 'kind' is a (string, File) tuple/list. Passing the File object directly to
            # Args.add allows Bazel to perform path mapping on the path.
            rustc_flags.add(kind[1], format = "--emit=" + kind[0] + "=%s")
        else:
            emit_without_paths.append(kind)

    if emit_without_paths:
        rustc_flags.add_joined(emit_without_paths, format_joined = "--emit=%s", join_with = ",")
    if error_format != "json":
        # Color is not compatible with json output.
        rustc_flags.add("--color=always")
    rustc_flags.add(toolchain.target_flag_value, format = "--target=%s")
    if hasattr(attr, "crate_features"):
        rustc_flags.add_all(getattr(attr, "crate_features"), before_each = "--cfg", format_each = 'feature="%s"')
    if linker_script:
        rustc_flags.add(linker_script, format = "--codegen=link-arg=-T%s")

    # Tell Rustc where to find the standard library (or libcore). Use the
    # underlying `File`s with a `map_each` so Bazel's path mapping
    # (`--experimental_output_paths=strip`) can rewrite the dirnames.
    rustc_flags.add_all(
        toolchain.rust_std,
        before_each = "-L",
        map_each = _get_dirname,
        uniquify = True,
    )

    # Gather data path from crate_info since it is inherited from real crate for rust_doc and rust_test
    # Deduplicate data paths due to https://github.com/bazelbuild/bazel/issues/14681
    data_paths = depset(direct = getattr(attr, "data", []), transitive = [crate_info.compile_data_targets]).to_list()

    add_edition_flags(rustc_flags, crate_info)
    _add_lto_flags(ctx, toolchain, rustc_flags, crate_info)
    _add_codegen_units_flags(toolchain, emit, rustc_flags)

    # Use linker_type to determine whether to use direct or indirect linker invocation
    # If linker_type is not explicitly set, infer from which linker is actually being used
    ld_is_direct_driver = False

    # Requirements the action needs beyond its arguments and environment.
    execution_requirements = {}

    # Generated paths that come out of `cc_common` as strings are only path
    # mapped by a Bazel that includes
    # https://github.com/bazelbuild/bazel/pull/30789. An action that has one
    # that is not mapped can not be path mapped either.
    cc_common_maps_paths = toolchain._experimental_cc_common_supports_path_mapping
    has_unmapped_link_paths = False

    # gcc runs dlltool internally when acting as the linker, but rustc drives the linker directly so
    # it needs dlltool's path: apply outside the link-emit gate below since rlib compiles need it too.
    if toolchain.target_os == "windows" and toolchain.target_abi != "msvc":
        if toolchain.dlltool:
            rustc_flags.add(toolchain.dlltool, format = "--codegen=dlltool=%s")
        elif cc_toolchain:
            rustc_flags.add_all(
                [feature_configuration],
                map_each = _get_dlltool_path,
                format_each = "--codegen=dlltool=%s",
            )
            if not cc_common_maps_paths:
                has_unmapped_link_paths = _has_generated_path(ctx, [_get_dlltool_path(feature_configuration) or ""])

    # Link!
    if ("link" in emit and crate_info.type not in ["rlib", "lib"]) or add_flags_for_binary:
        # Rust's built-in linker can handle linking wasm files. We don't want to attempt to use the cc
        # linker since it won't understand.
        compilation_mode = ctx.var["COMPILATION_MODE"]
        if toolchain.target_arch not in ("wasm32", "wasm64"):
            if output_dir:
                use_pic = should_use_pic(
                    cc_toolchain = cc_toolchain,
                    feature_configuration = feature_configuration,
                    crate_type = crate_info.type,
                    compilation_mode = compilation_mode,
                    toolchain = toolchain,
                )
                rpaths = _compute_rpaths(toolchain, output_dir, dep_info, use_pic, link_std_dylib, crate_info.output, ctx.workspace_name)
            else:
                rpaths = depset()

            linker_config = _get_linker_config(
                ctx,
                crate_info.type,
                toolchain,
                cc_toolchain,
                feature_configuration,
                rpaths,
                add_flags_for_binary = add_flags_for_binary,
            )
            ld_is_direct_driver = linker_config.is_direct_driver

            link_env = _get_linker_env(linker_config)
            env.update(link_env)

            # The environment of an action is never path mapped, so a
            # generated path in it rules mapping out on any Bazel.
            if _has_generated_path(ctx, link_env.values()):
                has_unmapped_link_paths = True

            # `rust_toolchain.linker` is a `File` and is always mapped.
            link_args = _expand_linker_args(linker_config, link_env)
            if not cc_common_maps_paths and _has_generated_path(
                ctx,
                ([] if linker_config.rust_linker else [_get_linker_path(linker_config)]) + link_args,
            ):
                has_unmapped_link_paths = True

            # With no cc_toolchain nothing tells rustc where the Apple SDK is.
            # Ask Bazel for it the way the Apple C++ toolchain does. An
            # `SDKROOT` from `--action_env` means the user picked the SDK.
            if not cc_toolchain and "SDKROOT" not in ctx.configuration.default_shell_env:
                env.update(toolchain.xcode_env)
                execution_requirements.update(toolchain.xcode_execution_requirements)

            # rustc only learns the Apple deployment target from its environment,
            # so mirror the one the cc_toolchain encodes in its link args. A value
            # from `--action_env` is kept; `rustc_env` and the toolchain's `env`
            # are applied below and override this one.
            for key, value in apple_deployment_target_env(link_args).items():
                if key not in ctx.configuration.default_shell_env:
                    env[key] = value

            # The C++ linker and the link arguments are expanded in `map_each`
            # callbacks so that generated paths in them are path mapped.
            if linker_config.rust_linker:
                rustc_flags.add(linker_config.rust_linker, format = "--codegen=linker=%s")
            else:
                rustc_flags.add_all(
                    [linker_config],
                    map_each = _get_linker_path,
                    format_each = "--codegen=linker=%s",
                )

            # Split link args into individual "--codegen=link-arg=" flags to handle nested spaces.
            # Additional context: https://github.com/rust-lang/rust/pull/36574
            rustc_flags.add_all(
                [linker_config],
                map_each = _get_linker_args,
                format_each = "--codegen=link-arg=%s",
            )

            if remap_path_prefix != None and _should_add_oso_prefix(
                toolchain,
            ):
                if ld_is_direct_driver:
                    rustc_flags.add("--codegen=link-arg=-oso_prefix")
                    rustc_flags.add("${pwd}/", format = "--codegen=link-arg=%s")
                else:
                    rustc_flags.add("--codegen=link-arg=-Wl,-oso_prefix,${pwd}/")

        _add_native_link_flags(
            rustc_flags,
            dep_info,
            linkstamp_outs,
            ambiguous_libs,
            crate_info.type,
            toolchain,
            cc_toolchain,
            feature_configuration,
            compilation_mode,
            ld_is_direct_driver,
            include_link_flags = include_link_flags,
        )

        # On macOS, set the dylib install name to @rpath/<basename> so that
        # consumers find it via RPATH rather than the exec-root build path.
        if crate_info.type == "dylib" and toolchain.target_os in ["macos", "darwin"]:
            rustc_flags.add("--codegen=link-arg=-Wl,-install_name,@rpath/" + crate_info.output.basename)

    use_metadata = _depend_on_metadata(crate_info, depend_on_metadata)

    # These always need to be added, even if not linking this crate.
    add_crate_link_flags(rustc_flags, dep_info, force_all_deps_direct, use_metadata)

    needs_extern_proc_macro_flag = _is_proc_macro(crate_info) and crate_info.edition != "2015"
    if needs_extern_proc_macro_flag:
        rustc_flags.add("--extern")
        rustc_flags.add("proc_macro")

    # Use Bazel's standard instrumentation filter (--instrumentation_filter)
    # so that only targets matching the filter get instrumented, consistent
    # with how coverage works for other languages (Java, C++).
    # For rust_test targets with a `crate` attribute, also check if the
    # underlying crate should be instrumented. Rust compiles the crate
    # sources directly into the test binary, so the test must be built
    # with -Cinstrument-coverage for the crate's code to produce coverage.
    is_coverage_instrumented = ctx.coverage_instrumented()
    if not is_coverage_instrumented and crate_info.is_test and hasattr(ctx.attr, "crate") and ctx.attr.crate:
        is_coverage_instrumented = ctx.coverage_instrumented(ctx.attr.crate)
    if toolchain.coverage_supported and ctx.configuration.coverage_enabled and is_coverage_instrumented:
        # https://doc.rust-lang.org/rustc/instrument-coverage.html
        rustc_flags.add("--codegen=instrument-coverage")

        # Crates with generated sources are compiled from the output tree
        # (see `transform_sources`), so the coverage mapping records their
        # files with a `bazel-out/<config>/bin/` prefix. Bazel's lcov
        # merger silently drops all coverage for such crates, so we remap
        # the prefix away. The prefix is derived from the crate's own
        # output File (rather than `ctx.bin_dir`) so that Bazel's path
        # mapping (`--experimental_output_paths=strip`) can rewrite the
        # `<config>` segment to `cfg` before the value reaches rustc —
        # `ctx.bin_dir` is a `root`, not a `File`, and is not subject to
        # path-mapping rewriting. Skipped for rustdoc (which passes
        # `remap_path_prefix=None`), since rustdoc only supports
        # `--remap-path-prefix` behind `-Zunstable-options`.
        if remap_path_prefix != None:
            rustc_flags.add_all(
                [crate_info.output],
                format_each = "--remap-path-prefix=%s/=",
                map_each = _args_map_bin_dir,
            )

    if link_std_dylib:
        rustc_flags.add("--codegen=prefer-dynamic")

    # Make bin crate data deps available to tests.
    for data in getattr(attr, "data", []):
        if rust_common.crate_info in data:
            dep_crate_info = data[rust_common.crate_info]
            if dep_crate_info.type == "bin":
                # Trying to make CARGO_BIN_EXE_{} canonical across platform by strip out extension if exists
                env_basename = dep_crate_info.output.basename[:-(1 + len(dep_crate_info.output.extension))] if len(dep_crate_info.output.extension) > 0 else dep_crate_info.output.basename
                env["CARGO_BIN_EXE_" + env_basename] = dep_crate_info.output.short_path

    # Add environment variables from the Rust toolchain.
    env.update(toolchain.env)

    # Update environment with user provided variables.
    if skip_expanding_rustc_env:
        env.update(crate_info.rustc_env)
    else:
        env.update(expand_dict_value_locations(
            ctx,
            crate_info.rustc_env,
            data_paths,
            {},
        ))

    # Ensure the sysroot is set for the target platform. Compute the dirname
    # from the underlying `sysroot_anchor` `File` via `map_each` so Bazel's
    # path mapping can rewrite it.
    if toolchain._toolchain_generated_sysroot:
        rustc_flags.add_all(
            [sysroot_anchor or toolchain.sysroot_anchor],
            map_each = _get_dirname,
            format_each = "--sysroot=%s",
        )

    if toolchain._rename_first_party_crates:
        env["RULES_RUST_THIRD_PARTY_DIR"] = toolchain._third_party_dir

    # extra_rustc_env applies to the target configuration, not the exec configuration.
    if hasattr(ctx.attr, "_extra_rustc_env") and not is_exec_configuration(ctx):
        env.update(ctx.attr._extra_rustc_env[ExtraRustcEnvInfo].extra_rustc_env)

    if hasattr(ctx.attr, "_extra_exec_rustc_env") and is_exec_configuration(ctx):
        env.update(ctx.attr._extra_exec_rustc_env[ExtraExecRustcEnvInfo].extra_exec_rustc_env)

    # Strip any `-Zallow-features=` entries out of the toolchain's extra
    # rustc flags into `all_allowed_unstable_features` and, when
    # `unstable_rust_features_config` is configured to a concrete list,
    # re-emit a single deduplicated `-Zallow-features=<merged>` arg so
    # the union of toolchain-wide, target-level, and config-level
    # features is enforced. When the config is unset or `__all__`,
    # stripped features are silently dropped — matching the historical
    # behavior where `__all__` (or no config) means "no restriction".
    extra_rustc_flags = _extract_allowed_unstable_features_from_flags(
        collect_extra_rustc_flags(ctx, toolchain, crate_info.root, crate_info.type),
        all_allowed_unstable_features,
    )
    if getattr(ctx.attr, "unstable_rust_features_config", None) and not "__all__" in all_allowed_unstable_features:
        deduped_allowed = {f: None for f in all_allowed_unstable_features}.keys()
        extra_rustc_flags.append("-Zallow-features=" + ",".join(deduped_allowed))

        # require_explicit_unstable_features makes no sense when all features are allowed anyway
        if require_explicit_unstable_features:
            process_wrapper_flags.add("--require-explicit-unstable-features", "true")
    rustc_flags.add_all(extra_rustc_flags, map_each = map_flag)
    rustc_flags.add_all(tool_flags, map_each = map_flag)

    if is_no_std(ctx, toolchain, crate_info.is_test):
        rustc_flags.add('--cfg=feature="no_std"')

    # Add user-provided `rust_flags` last, so they can override the flags above,
    # but before the target-provided authored_rustc_flags.
    #
    # `rust_flags` is either a plain `list[str | (format_string, File)]` or a
    # `ctx.actions.args()` `Args` object.
    #
    # - Lists are folded into the main `rustc_flags` `Args` here, with any
    #   `-Zallow-features=` entries extracted into
    #   `all_allowed_unstable_features` so they can be merged with
    #   `unstable_rust_features_config` and re-emitted as a single arg below.
    #
    # - `Args` inputs cannot be merged with another `Args` and are opaque at
    #   analysis time, so we capture the caller's `Args` here and append it as a
    #   separate entry in `args.all` (after the main `rustc_flags` `Args`,
    #   consistent with the existing "later flags win" semantics). Any
    #   `-Zallow-features=` baked into an `Args` value passes through to rustc
    #   unchanged — callers that need it merged with
    #   `unstable_rust_features_config` should keep using the list form.
    rust_flags_args = None
    if type(rust_flags) == "Args":
        rust_flags_args = rust_flags
    elif rust_flags:
        for flag in _extract_allowed_unstable_features_from_flags(rust_flags, all_allowed_unstable_features):
            if type(flag) in ["tuple", "list"] and len(flag) == 2:
                rustc_flags.add_all(
                    [flag[1]],
                    format_each = flag[0],
                    expand_directories = False,
                )
            else:
                if map_flag:
                    flag = map_flag(flag)
                if flag != None:
                    rustc_flags.add(flag)

    # Add target specific flags last, so they can override previous flags
    authored_rustc_flags = getattr(attr, "rustc_flags", [])
    rustc_flags.add_all(
        expand_list_element_locations(
            ctx,
            authored_rustc_flags,
            data_paths,
            {},
        ),
        map_each = map_flag,
    )

    # Cargo caps the lints of every package the user cannot edit (registry and
    # git dependencies) at `allow`, so lint flags only ever report on the
    # user's own code:
    # https://github.com/rust-lang/cargo/blob/0.101.0/src/compiler/mod.rs#L1219-L1232
    # The closest equivalent here is a target outside the main repository.
    #
    # `--cap-lints` may be repeated and rustc honors the first one:
    # https://github.com/rust-lang/rust/blob/1.85.0/compiler/rustc_session/src/config.rs#L1565-L1570
    # https://github.com/rust-lang/rust/blob/1.85.0/compiler/rustc_session/src/config.rs#L1659
    # The cap is added last so any flag above takes precedence
    # (`--cap-lints=warn` is what `cargo -vv` uses).
    if toolchain._cap_lints_in_external_repositories and ctx.label.repo_name:
        rustc_flags.add("--cap-lints=allow")

    # Needed for bzlmod-aware runfiles resolution.
    env["REPOSITORY_NAME"] = ctx.label.repo_name

    # Only pass workspace status files to process_wrapper when stamping is
    # enabled and an env file or env value can actually consume `{KEY}` stamp
    # placeholders. This avoids invalidating `Rustc` action caches whenever
    # `stable-status.txt` differs for binaries that only need C++ linkstamps.
    rustc_needs_stamp = stamp and (
        bool(build_env_files) or
        _has_stamp_placeholder(env) or
        _has_stamp_placeholder(ctx.configuration.default_shell_env)
    )
    if rustc_needs_stamp:
        process_wrapper_flags.add("--volatile-status-file", ctx.version_file)
        process_wrapper_flags.add("--stable-status-file", ctx.info_file)

    # Create a struct which keeps the arguments separate so each may be tuned or
    # replaced where necessary. `Args` objects cannot be merged with one
    # another, so a caller-supplied `rust_flags` `Args` lives on the
    # struct as `extra_rustc_flags` and is appended to `all` so it
    # survives independently end-to-end.
    all_args = [process_wrapper_flags, rustc_path, rustc_flags]
    if rust_flags_args != None:
        all_args.append(rust_flags_args)

    # Path mapping must be disabled whenever any input string carries a
    # `$(location ...)` / `$(execpath ...)` macro: location expansion
    # runs outside path mapping and would produce configuration-specific
    # paths inside env values that the sandbox layout no longer matches.
    # Check both `authored_rustc_flags` and `attr.rustc_env` (raw). We
    # cannot rely on `crate_info.rustc_env`: `rust_test` pre-expands its
    # own `rustc_env` inside the rule impl (see `rust.bzl`), so the
    # markers are gone by the time they reach `crate_info`.
    target_has_location_expansion = has_location_expansion(authored_rustc_flags)
    if not target_has_location_expansion:
        rustc_env_attr = getattr(attr, "rustc_env", None)
        if rustc_env_attr:
            target_has_location_expansion = has_location_expansion(rustc_env_attr.values())

    # A crate compiled through another rule (`rust_test(crate = ...)`,
    # `rust_doc_test`) carries an already expanded `crate_info.rustc_env`:
    # the markers are gone but the expansion left a literal output root
    # behind. Path mapping never rewrites environment values, so such an
    # action cannot be mapped either.
    if not target_has_location_expansion:
        target_has_location_expansion = any(["bazel-out/" in value for value in env.values()])

    args = struct(
        process_wrapper_flags = process_wrapper_flags,
        rustc_path = rustc_path,
        rustc_flags = rustc_flags,
        extra_rustc_flags = rust_flags_args,
        supports_path_mapping = not target_has_location_expansion and not has_unmapped_link_paths,
        execution_requirements = execution_requirements,
        uses_stamp = rustc_needs_stamp,
        all = all_args,
    )

    return args, env

def collect_extra_rustc_flags(ctx, toolchain, crate_root, crate_type):
    """Gather all 'extra' rustc flags from the target's attributes and toolchain.

    Args:
        ctx (ctx): The current rule's context object.
        toolchain (rust_toolchain): The current Rust toolchain.
        crate_root (File): The root file of the crate.
        crate_type (str): The crate type.

    Returns:
        List[str]: Extra rustc flags.
    """
    flags = []

    if crate_type in toolchain.extra_rustc_flags_for_crate_types.keys():
        flags.extend(toolchain.extra_rustc_flags_for_crate_types[crate_type])

    is_exec = is_exec_configuration(ctx)

    flags.extend(toolchain.extra_exec_rustc_flags if is_exec else toolchain.extra_rustc_flags)

    if hasattr(ctx.attr, "_extra_rustc_flags") and not is_exec:
        flags.extend(ctx.attr._extra_rustc_flags[ExtraRustcFlagsInfo].extra_rustc_flags)

    if hasattr(ctx.attr, "_extra_rustc_flag") and not is_exec:
        flags.extend(ctx.attr._extra_rustc_flag[ExtraRustcFlagsInfo].extra_rustc_flags)

    if hasattr(ctx.attr, "_per_crate_rustc_flag") and not is_exec:
        per_crate_rustc_flags = ctx.attr._per_crate_rustc_flag[PerCrateRustcFlagsInfo].per_crate_rustc_flags
        flags.extend(_collect_per_crate_rustc_flags(ctx, crate_root, per_crate_rustc_flags))

    if hasattr(ctx.attr, "_extra_exec_rustc_flags") and is_exec:
        flags.extend(ctx.attr._extra_exec_rustc_flags[ExtraExecRustcFlagsInfo].extra_exec_rustc_flags)

    if hasattr(ctx.attr, "_extra_exec_rustc_flag") and is_exec:
        flags.extend(ctx.attr._extra_exec_rustc_flag[ExtraExecRustcFlagsInfo].extra_exec_rustc_flags)

    return flags

def setup_zself_profile(ctx, crate_info):
    """Sets up rustc self-profiling if enabled by zself_profile_events.

    Args:
        ctx (ctx): The current rule's context object.
        crate_info (CrateInfo): The CrateInfo provider of the target crate.

    Returns:
        tuple: A tuple containing:
            - File: The declared self-profile directory, or None if disabled.
            - list[str]: The self-profile flags to pass to rustc.
    """
    if not getattr(ctx.attr, "zself_profile_events", None) or UnstableSelfProfileInfo not in ctx.attr.zself_profile_events:
        return None, []

    events_info = ctx.attr.zself_profile_events[UnstableSelfProfileInfo].events

    is_self_profile_enabled = False
    event_types_to_use = None

    # Check if the current crate matches any of the specified prefix filters.
    # Matching works by comparing against the target's label or its execution path.
    for pattern, event_types in events_info:
        if matches_prefix_filter(ctx.label, crate_info.root.path, pattern):
            is_self_profile_enabled = True
            event_types_to_use = event_types
            break

    if not is_self_profile_enabled:
        return None, []

    profiling_dir = ctx.actions.declare_directory(crate_info.output.basename + "_self-profile", sibling = crate_info.output)

    profiling_flags = ["-Zself-profile=%s" % profiling_dir.path]
    if event_types_to_use:
        profiling_flags.append("-Zself-profile-events=%s" % event_types_to_use)

    return profiling_dir, profiling_flags

def rustc_compile_action(
        *,
        ctx,
        attr,
        toolchain,
        rust_flags = [],
        output_hash = None,
        force_all_deps_direct = False,
        crate_info_dict = None,
        skip_expanding_rustc_env = False,
        include_coverage = True,
        allowed_unstable_rust_features = None,
        extra_named_deps = None,
        stripped_binary = None,
        dwp_file = None):
    """Create and run a rustc compile action based on the current rule's attributes

    Args:
        ctx (ctx): The rule's context object
        attr (struct): Attributes to use for the rust compile action
        toolchain (rust_toolchain): The current `rust_toolchain`
        output_hash (str, optional): The hashed path of the crate root. Defaults to None.
        rust_flags (list, optional): Additional flags to pass to rustc. Defaults to [].
        force_all_deps_direct (bool, optional): (deprecated) Whether to pass the transitive rlibs with --extern
            to the commandline as opposed to -L. Aspects and extensions that need this should maintain an
            explicit depset of named dependencies and pass it via `extra_named_deps` instead.
        crate_info_dict: A mutable dict used to create CrateInfo provider
        skip_expanding_rustc_env (bool, optional): Whether to expand CrateInfo.rustc_env
        include_coverage (bool, optional): Whether to generate coverage information or not.
        allowed_unstable_rust_features (list, optional): A list of unstable Rust language features
            that are allowed to be used in the crate.
        extra_named_deps (depset[AliasableDepInfo], optional): Extra named dependencies, passed
            to the compiler via --extern instead of -L. This function takes care not to flatten
            this depset at analysis time.
        stripped_binary (File, optional): Predeclared `.stripped` output file for `rust_binary`. Defaults to None.
        dwp_file (File, optional): Predeclared `.dwp` output file for `rust_binary`. Defaults to None.

    Returns:
        list: A list of the following providers:
            - (CrateInfo): info for the crate we just built; same as `crate_info` parameter.
            - (DepInfo): The transitive dependencies of this crate.
            - (DefaultInfo): The output file for this crate, and its runfiles.
            - (RustAnalyzerInfo): The crate's description for rust-analyzer.
    """
    deps = crate_info_dict.pop("deps")
    proc_macro_deps = crate_info_dict.pop("proc_macro_deps")
    srcs = crate_info_dict.pop("srcs")

    crate_info = rust_common.create_crate_info(
        deps = depset(deps),
        proc_macro_deps = depset(proc_macro_deps),
        srcs = depset(srcs),
        extra_named_deps = extra_named_deps or depset([]),
        **crate_info_dict
    )

    build_metadata = crate_info.metadata
    rustc_output = crate_info.rustc_output
    rustc_rmeta_output = crate_info.rustc_rmeta_output

    # Determine whether to use cc_common.link:
    #  * either if experimental_use_cc_common_link is 1,
    #  * or if experimental_use_cc_common_link is -1 and
    #    the toolchain experimental_use_cc_common_link is true.
    experimental_use_cc_common_link = False
    if hasattr(ctx.attr, "experimental_use_cc_common_link"):
        if ctx.attr.experimental_use_cc_common_link == 0:
            experimental_use_cc_common_link = False
        elif ctx.attr.experimental_use_cc_common_link == 1:
            experimental_use_cc_common_link = True
        elif ctx.attr.experimental_use_cc_common_link == -1:
            experimental_use_cc_common_link = toolchain._experimental_use_cc_common_link

    # The bootstrap process wrapper has to come out of a single `rustc`
    # invocation. A separate C++ link would also need the Rust allocator
    # libraries, and building those needs the bootstrap process wrapper.
    if _runs_rustc_directly(ctx):
        experimental_use_cc_common_link = False

    dep_info, build_info, linkstamps = collect_deps(
        deps = deps,
        proc_macro_deps = proc_macro_deps,
        aliases = crate_info.aliases,
        toolchain = toolchain,
        extra_named_deps = extra_named_deps,
    )
    extra_disabled_features = [RUST_LINK_CC_FEATURE]
    if crate_info.type in ["bin", "cdylib"] and dep_info.transitive_noncrates.to_list():
        # One or more of the transitive deps is a cc_library / cc_import
        extra_disabled_features = []
    cc_toolchain, feature_configuration = find_cc_toolchain(ctx, extra_disabled_features)
    if not cc_toolchain or not _are_linkstamps_supported(feature_configuration = feature_configuration):
        linkstamps = depset([])

    # `cc_common.link` needs a C++ toolchain.
    if experimental_use_cc_common_link and not cc_toolchain:
        fail((
            "{} is linked with `cc_common.link` but no C++ toolchain is available for it. Either register one for the " +
            "target platform, set `experimental_use_cc_common_link = 0` on the target, point " +
            "`rust_toolchain.experimental_use_cc_common_link` at a disabled setting, or disable " +
            "`--@rules_rust//rust/settings:experimental_use_cc_common_link`."
        ).format(ctx.label))

    # Determine if the build is currently running with --stamp
    stamp = is_stamping_enabled(ctx, attr)

    # Add flags for any 'rustc' lints that are specified.
    #
    # An explicit lint configuration belongs to the crate in either
    # configuration, including first-party build scripts and procedural macros.
    lint_files = []
    if hasattr(ctx.attr, "lint_config") and ctx.attr.lint_config:
        rust_flags = rust_flags + ctx.attr.lint_config[LintsInfo].rustc_lint_flags
        lint_files = lint_files + ctx.attr.lint_config[LintsInfo].rustc_lint_files

    profiling_dir, profiling_flags = setup_zself_profile(ctx, crate_info)
    rust_flags = rust_flags + profiling_flags

    compile_inputs, out_dir, build_env_files, build_flags_files, linkstamp_outs, ambiguous_libs = collect_inputs(
        ctx = ctx,
        file = ctx.file,
        files = ctx.files,
        linkstamps = linkstamps,
        toolchain = toolchain,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_info = crate_info,
        dep_info = dep_info,
        build_info = build_info,
        lint_files = lint_files,
        # Workspace status files are added per action below based on
        # `args.uses_stamp` / `args_metadata.uses_stamp`.
        stamp = False,
        experimental_use_cc_common_link = experimental_use_cc_common_link,
    )

    # The types of rustc outputs to emit.
    # If we build metadata, we need to keep the command line of the two invocations
    # (rlib and rmeta) as similar as possible, otherwise rustc rejects the rmeta as
    # a candidate.
    # Because of that we need to add emit=metadata to both the rlib and rmeta invocation.
    #
    # When cc_common linking is enabled, emit a `.o` file, which is later
    # passed to the cc_common.link action.
    emit = ["dep-info", "link"]
    if build_metadata:
        emit.append("metadata")
    if experimental_use_cc_common_link:
        emit = ["obj"]

    # The full action must not write the `.rmeta` that the metadata action declares,
    # or on Windows (no sandbox) it hits the read-only file left by that action.
    emit_full = emit
    full_rmeta = None
    if build_metadata and not experimental_use_cc_common_link:
        full_rmeta = ctx.actions.declare_file("_rmeta_full/" + build_metadata.basename, sibling = build_metadata)
        emit_full = [("metadata", full_rmeta) if kind == "metadata" else kind for kind in emit]

    # Declares the outputs of the rustc compile action.
    # By default this is the binary output; if cc_common.link is used, this is
    # the main `.o` file (`output_o` below).
    outputs = [crate_info.output]

    # The `.o` output file, only used for linking via cc_common.link.
    # When output_hash is set (e.g. for rust_test targets), include it in the
    # filename to avoid collisions with other targets sharing the same crate name.
    output_o = None
    if "obj" in emit:
        obj_ext = ".o"
        obj_basename = crate_info.name + ("-%s" % output_hash if output_hash else "")
        output_o = ctx.actions.declare_file(obj_basename + obj_ext, sibling = crate_info.output)
        outputs = [output_o]
        emit.remove("obj")
        emit.append(("obj", output_o))

    # Determine whether to pass `--require-explicit-unstable-features true` to the process wrapper:
    require_explicit_unstable_features = False
    if hasattr(ctx.attr, "require_explicit_unstable_features"):
        if ctx.attr.require_explicit_unstable_features == 0:
            require_explicit_unstable_features = False
        elif ctx.attr.require_explicit_unstable_features == 1:
            require_explicit_unstable_features = True
        elif ctx.attr.require_explicit_unstable_features == -1:
            require_explicit_unstable_features = toolchain.require_explicit_unstable_features

    if (
        ctx.fragments.cpp.fission_active_for_current_compilation_mode() and
        not toolchain._skip_fission_for_rust and
        not cc_toolchain
    ):
        fail(
            "Split debug info (fission) was requested, which requires a configured `cc_toolchain`, " +
            "but no `cc_toolchain` was found for target {}. ".format(ctx.label) +
            "To skip fission for Rust objects and suppress this error, set `--@rules_rust//rust/settings:skip_fission_for_rust`.",
        )

    use_split_debuginfo = False
    if _should_create_per_object_debug_info(feature_configuration, ctx.fragments.cpp):
        if toolchain._skip_fission_for_rust:
            use_split_debuginfo = False
        elif toolchain.channel == "nightly":
            use_split_debuginfo = True
        else:
            fail(
                "Split debug info (fission) was requested, but `-Zsplit-dwarf-out-dir` requires a nightly Rust toolchain " +
                "(current toolchain channel is \"{}\"). ".format(toolchain.channel) +
                "To skip fission for Rust objects and suppress this error, set `--@rules_rust//rust/settings:skip_fission_for_rust`.",
            )
    if use_split_debuginfo:
        rust_flags = rust_flags + [
            "--codegen=split-debuginfo=unpacked",
            "--codegen=debuginfo=full",
        ]
        fission_directory = crate_info.name + "_fission"
        if output_hash:
            fission_directory = fission_directory + "-" + output_hash
        dwo_outputs = ctx.actions.declare_directory(fission_directory, sibling = crate_info.output)
        rust_flags.append(("-Zsplit-dwarf-out-dir=%s", dwo_outputs))

    if hasattr(ctx.attr, "link_std_dylib"):
        link_std_dylib = toolchain._link_std_dylib or ctx.attr.link_std_dylib
    else:
        link_std_dylib = toolchain._link_std_dylib

    # The bootstrap process wrapper is built by running `rustc` directly, so
    # nothing expands `${pwd}`-style placeholders for that action.
    runs_rustc_directly = _runs_rustc_directly(ctx)

    args, env_from_args = construct_arguments(
        ctx = ctx,
        attr = attr,
        file = ctx.file,
        toolchain = toolchain,
        tool_file = toolchain.rustc,
        cc_toolchain = cc_toolchain,
        emit = emit_full,
        remap_path_prefix = None if runs_rustc_directly else ".",
        feature_configuration = feature_configuration,
        crate_info = crate_info,
        dep_info = dep_info,
        linkstamp_outs = linkstamp_outs,
        ambiguous_libs = ambiguous_libs,
        output_hash = output_hash,
        rust_flags = rust_flags,
        out_dir = out_dir,
        build_env_files = build_env_files,
        build_flags_files = build_flags_files,
        bin_link_flags = getattr(build_info, "bin_link_flags", None) if build_info and crate_info.type == "bin" and not crate_info.is_test else None,
        force_all_deps_direct = force_all_deps_direct,
        stamp = stamp,
        use_json_output = bool(build_metadata) or bool(rustc_output) or bool(rustc_rmeta_output),
        skip_expanding_rustc_env = skip_expanding_rustc_env,
        require_explicit_unstable_features = require_explicit_unstable_features,
        allowed_unstable_rust_features = allowed_unstable_rust_features,
        link_std_dylib = link_std_dylib,
    )

    args_metadata = None
    if build_metadata:
        args_metadata, _ = construct_arguments(
            ctx = ctx,
            attr = attr,
            file = ctx.file,
            toolchain = toolchain,
            tool_file = toolchain.rustc,
            cc_toolchain = cc_toolchain,
            emit = emit,
            feature_configuration = feature_configuration,
            crate_info = crate_info,
            dep_info = dep_info,
            linkstamp_outs = linkstamp_outs,
            ambiguous_libs = ambiguous_libs,
            output_hash = output_hash,
            rust_flags = rust_flags,
            out_dir = out_dir,
            build_env_files = build_env_files,
            build_flags_files = build_flags_files,
            force_all_deps_direct = force_all_deps_direct,
            stamp = stamp,
            use_json_output = True,
            build_metadata = True,
            require_explicit_unstable_features = require_explicit_unstable_features,
            allowed_unstable_rust_features = allowed_unstable_rust_features,
            link_std_dylib = link_std_dylib,
        )

    env = dict(ctx.configuration.default_shell_env)

    # this is the final list of env vars
    env.update(env_from_args)

    if runs_rustc_directly:
        # `CARGO_MANIFEST_DIR` is always `${pwd}`-relative.
        env.pop("CARGO_MANIFEST_DIR", None)
        for key, value in env.items():
            if _has_placeholder(value):
                fail("`{}={}` cannot be expanded for {} because it runs `rustc` with no process wrapper.".format(
                    key,
                    value,
                    ctx.label,
                ))

    # For a cdylib that might be added as a dependency to a cc_* target on Windows, it is important to include the
    # interface library that rustc generates in the output files.
    interface_library = None
    if toolchain.target_os == "windows" and crate_info.type == "cdylib":
        # Rustc generates the import library with a `.dll.lib` extension rather than the usual `.lib` one that msvc
        # expects (see https://github.com/rust-lang/rust/pull/29520 for more context).
        interface_library = ctx.actions.declare_file(crate_info.output.basename + ".lib", sibling = crate_info.output)
        outputs.append(interface_library)

    # The action might generate extra output that we don't want to include in the `DefaultInfo` files.
    action_outputs = list(outputs)
    if full_rmeta:
        action_outputs.append(full_rmeta)
    if rustc_output:
        action_outputs.append(rustc_output)
    if profiling_dir:
        action_outputs.append(profiling_dir)

    # Get the compilation mode for the current target.
    compilation_mode = get_compilation_mode_opts(ctx, toolchain)

    # Rustc generates a pdb file (on Windows) or a dsym folder (on Apple platforms) so provide it in an output group
    # for crate types that benefit from having debug information in a separate file.
    pdb_file = None
    dsym_folder = None
    if crate_info.type in ("cdylib", "bin") and not experimental_use_cc_common_link:
        if toolchain.target_abi == "msvc" and compilation_mode.strip_level == "none":
            pdb_file = ctx.actions.declare_file(crate_info.output.basename[:-len(crate_info.output.extension)] + "pdb", sibling = crate_info.output)
            action_outputs.append(pdb_file)
        elif toolchain.target_os.startswith(("mac", "darwin", "ios")):
            dsym_folder = ctx.actions.declare_directory(crate_info.output.basename + ".dSYM", sibling = crate_info.output)
            action_outputs.append(dsym_folder)

    if use_split_debuginfo:
        action_outputs.append(dwo_outputs)  # buildifier: disable=uninitialized

    if ctx.executable._process_wrapper:
        rustc_inputs = depset([ctx.version_file, ctx.info_file], transitive = [compile_inputs]) if args.uses_stamp else compile_inputs

        # Run as normal
        ctx.actions.run(
            executable = ctx.executable._process_wrapper,
            inputs = rustc_inputs,
            outputs = action_outputs,
            env = env,
            arguments = args.all,
            mnemonic = "Rustc",
            progress_message = "Compiling Rust {} %{{label}} (Rustc)".format(crate_info.type),
            toolchain = "@rules_rust//rust:toolchain_type",
            resource_set = get_rustc_resource_set(toolchain),
            execution_requirements = _execution_requirements(args),
        )
        if args_metadata:
            metadata_inputs = depset([ctx.version_file, ctx.info_file], transitive = [compile_inputs]) if args_metadata.uses_stamp else compile_inputs
            ctx.actions.run(
                executable = ctx.executable._process_wrapper,
                inputs = metadata_inputs,
                outputs = [build_metadata] + [x for x in [rustc_rmeta_output] if x],
                env = env,
                arguments = args_metadata.all,
                mnemonic = "RustcMetadata",
                progress_message = "Compiling Rust metadata {} %{{label}} (RustcMetadata)".format(crate_info.type),
                toolchain = "@rules_rust//rust:toolchain_type",
                execution_requirements = _execution_requirements(args_metadata),
            )
    elif hasattr(ctx.executable, "_bootstrap_process_wrapper"):
        # Run without process_wrapper
        if build_env_files or build_flags_files or args.uses_stamp or build_metadata:
            fail("build_env_files, build_flags_files, stamp, build_metadata are not supported when building without process_wrapper")
        if runs_rustc_directly:
            bootstrap_executable = toolchain.rustc
            bootstrap_arguments = [args.rustc_flags]
        else:
            # The bootstrap process wrapper takes the same arguments as the
            # real one.
            bootstrap_executable = ctx.executable._bootstrap_process_wrapper
            bootstrap_arguments = [args.process_wrapper_flags, args.rustc_path, args.rustc_flags]
        ctx.actions.run(
            executable = bootstrap_executable,
            inputs = compile_inputs,
            outputs = action_outputs,
            env = env,
            arguments = bootstrap_arguments,
            mnemonic = "Rustc",
            progress_message = "Compiling Rust (without process_wrapper) {} %{{label}} (Rustc)".format(crate_info.type),
            toolchain = "@rules_rust//rust:toolchain_type",
            resource_set = get_rustc_resource_set(toolchain),
            execution_requirements = _execution_requirements(args),
        )
    else:
        fail("No process wrapper was defined for {}".format(ctx.label))

    cco_args = {}
    if experimental_use_cc_common_link:
        # Wrap the main `.o` file into a compilation output suitable for
        # cc_common.link. The main `.o` file is useful in both PIC and non-PIC
        # modes.
        cco_args["objects"] = depset([output_o])
        cco_args["pic_objects"] = depset([output_o])
    if use_split_debuginfo:
        cco_args["dwo_objects"] = depset([dwo_outputs])  # buildifier: disable=uninitialized
        cco_args["pic_dwo_objects"] = depset([dwo_outputs])  # buildifier: disable=uninitialized
    compilation_outputs = cc_common.create_compilation_outputs(**cco_args)
    debug_context = cc_common.create_debug_context(compilation_outputs)
    linking_outputs = None
    dep_cc_infos = None
    if experimental_use_cc_common_link:
        dep_cc_infos = _collect_dep_cc_infos(ctx, toolchain, crate_info, link_std_dylib)
        linking_contexts = [cc_info.linking_context for cc_info in dep_cc_infos]

        # In the cc_common.link action we need to pass the name of the final
        # binary (output) relative to the package of this target.
        # We compute it by stripping the path to the package directory,
        # which is a prefix of the path of `crate_info.output`.

        # The path to the package dir, including a trailing "/".
        package_dir = ctx.bin_dir.path + "/"

        # For external repositories, workspace root is not part of the output
        # path when sibling repository layout is used (the repository name is
        # part of the bin_dir). This scenario happens when the workspace root
        # starts with "../"
        if ctx.label.workspace_root and not ctx.label.workspace_root.startswith("../"):
            package_dir = package_dir + ctx.label.workspace_root + "/"
        if ctx.label.package:
            package_dir = package_dir + ctx.label.package + "/"

        if not crate_info.output.path.startswith(package_dir):
            fail("The package dir path", package_dir, "should be a prefix of the crate_info.output.path", crate_info.output.path)

        output_relative_to_package = crate_info.output.path[len(package_dir):]

        # Compile actions that produce shared libraries create output of the form "libfoo.so" for linux and macos;
        # cc_common.link expects us to pass "foo" to the name parameter. We cannot simply use crate_info.name because
        # the name of the crate does not always match the name of output file, e.g a crate named foo-bar will produce
        # a (lib)foo_bar output file.
        if crate_info.type == "cdylib":
            output_lib = crate_info.output.basename
            if toolchain.target_os != "windows":
                # Strip the leading "lib" prefix
                output_lib = output_lib[3:]

            # Strip the file extension
            output_lib = output_lib[:-(1 + len(crate_info.output.extension))]

            # Remove the basename (which contains the undesired 'lib' prefix and the file extension)
            output_relative_to_package = output_relative_to_package[:-len(crate_info.output.basename)]

            # Append the name of the library
            output_relative_to_package = output_relative_to_package + output_lib

        additional_linker_outputs = []
        if crate_info.type in ("cdylib", "bin") and cc_common.is_enabled(feature_configuration = feature_configuration, feature_name = "generate_pdb_file"):
            pdb_file = ctx.actions.declare_file(crate_info.output.basename[:-len(crate_info.output.extension)] + "pdb", sibling = crate_info.output)
            additional_linker_outputs.append(pdb_file)

        linking_outputs = cc_common.link(
            actions = ctx.actions,
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
            linking_contexts = linking_contexts,
            compilation_outputs = compilation_outputs,
            name = output_relative_to_package,
            stamp = ctx.attr.stamp,
            main_output = crate_info.output,
            output_type = "executable" if crate_info.type == "bin" else "dynamic_library",
            additional_outputs = additional_linker_outputs,
        )

        outputs = [crate_info.output]

    coverage_runfiles = []
    if toolchain.coverage_supported and ctx.configuration.coverage_enabled and crate_info.is_test:
        coverage_runfiles = [toolchain.llvm_cov, toolchain.llvm_profdata] + toolchain.llvm_lib
        collect_cc_coverage = getattr(ctx.executable, "_collect_cc_coverage", None)
        if not collect_cc_coverage:
            collect_cc_coverage = getattr(ctx.file, "_collect_cc_coverage", None)

        if collect_cc_coverage:
            coverage_runfiles.append(collect_cc_coverage)

    experimental_use_coverage_metadata_files = toolchain._experimental_use_coverage_metadata_files

    runfiles = ctx.runfiles(
        files = getattr(ctx.files, "data", []) +
                ([] if experimental_use_coverage_metadata_files else coverage_runfiles) +
                # Include any generated Rust ABI dylibs as required runfiles.
                ([crate_info.output] if crate_info.type == "dylib" else []) +
                # Include the stdlib dylib when dynamically linking the standard library.
                ([toolchain.rust_std_dylib] if link_std_dylib and toolchain.rust_std_dylib else []),
    )
    transitive_runfiles = []
    crate_attr = getattr(ctx.attr, "crate", None)
    for runfiles_attr in (
        getattr(ctx.attr, "srcs", []),
        getattr(ctx.attr, "deps", []),
        getattr(ctx.attr, "link_deps", []),
        getattr(ctx.attr, "data", []),
        [crate_attr] if crate_attr else [],
    ):
        if not runfiles_attr:
            continue
        for target in runfiles_attr:
            transitive_runfiles.append(target[DefaultInfo].default_runfiles)
    dep_dylib_files = []
    if crate_info.type in ["bin", "cdylib", "dylib", "staticlib"]:
        dep_dylib_files = [
            library_to_link.dynamic_library
            for dep in getattr(ctx.attr, "deps", []) + getattr(ctx.attr, "link_deps", [])
            if CcInfo in dep
            for linker_input in dep[CcInfo].linking_context.linker_inputs.to_list()
            for library_to_link in linker_input.libraries
            if _is_dylib(library_to_link) and library_to_link.dynamic_library
        ]
        transitive_runfiles.append(ctx.runfiles(files = dep_dylib_files))

    # On Windows there is no RPATH equivalent. Create symlinks of dylib files
    # next to the binary so the Windows loader can find them. Bazel deduplicates
    # identical symlink actions when multiple binaries in a package share a dylib dep.
    if toolchain.target_os == "windows" and (crate_info.type == "bin" or crate_info.is_test):
        win_dylibs = list(dep_dylib_files)
        if link_std_dylib:
            if toolchain.rust_std_dylib:
                win_dylibs.append(toolchain.rust_std_dylib)
        for dylib in win_dylibs:
            if dylib.dirname != crate_info.output.dirname:
                symlink = ctx.actions.declare_file(dylib.basename, sibling = crate_info.output)
                ctx.actions.symlink(output = symlink, target_file = dylib)
                outputs.append(symlink)

    runfiles = runfiles.merge_all(transitive_runfiles)

    executable = crate_info.output if crate_info.type == "bin" or crate_info.is_test else None

    instrumented_files_kwargs = {
        "dependency_attributes": ["deps", "crate"],
        "extensions": ["rs"],
        "source_attributes": ["srcs"],
    }

    if experimental_use_coverage_metadata_files:
        instrumented_files_kwargs.update({
            "metadata_files": coverage_runfiles + [executable] if executable else [],
        })

    providers = [
        DefaultInfo(
            # nb. This field is required for cc_library to depend on our output.
            files = depset(outputs),
            runfiles = runfiles,
            executable = executable,
        ),
    ]

    # When invoked by aspects (and when running `bazel coverage`), the
    # baseline_coverage.dat created here will conflict with the baseline_coverage.dat of the
    # underlying target, which is a build failure. So we add an option to disable it so that this
    # function can be invoked from aspects for rules that have its own InstrumentedFilesInfo.
    if include_coverage:
        providers.append(
            coverage_common.instrumented_files_info(
                ctx,
                **instrumented_files_kwargs
            ),
        )

    if crate_info_dict != None:
        # Persist only rustc-specific env; the merged `env` above also carries
        # ctx.configuration.default_shell_env, which must not leak through
        # CrateInfo -- it would otherwise clobber cc_toolchain link_env in
        # downstream rust_test(crate = ...) (see bazelbuild/rules_rust#3989).
        crate_info_dict.update({
            "rustc_env": env_from_args,
        })
        crate_info = rust_common.create_crate_info(
            deps = depset(deps),
            proc_macro_deps = depset(proc_macro_deps),
            srcs = depset(srcs),
            extra_named_deps = extra_named_deps or depset([]),
            **crate_info_dict
        )

    # The crate's entry in `rust-project.json`, read out of the analysis
    # phase by `@rules_rust//tools/rust_analyzer`. Its dependencies are the
    # ones this action is given, so a caller has nothing to describe. See
    # `rust_analyzer_info.bzl`.
    analyzer_info = rust_analyzer_info(
        ctx = ctx,
        attr = attr,
        toolchain = toolchain,
        crate_info = crate_info,
        dep_info = dep_info,
        build_info = build_info,
    )

    if crate_info.type in ["staticlib", "cdylib"]:
        # These rules are not supposed to be depended on by other rust targets, and
        # as such they shouldn't provide a CrateInfo. However, one may still want to
        # write a rust_test for them, so we provide the CrateInfo wrapped in a provider
        # that rust_test understands.
        providers.extend([rust_common.test_crate_info(crate = crate_info), dep_info])
    else:
        providers.extend([crate_info, dep_info])
    providers.append(analyzer_info)

    use_pic = should_use_pic(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_type = crate_info.type,
        compilation_mode = ctx.var["COMPILATION_MODE"],
        toolchain = toolchain,
    )
    providers += establish_cc_info(ctx, attr, crate_info, toolchain, cc_toolchain, feature_configuration, interface_library, use_pic, debug_context)
    providers += _establish_debug_package_info(
        ctx = ctx,
        crate_info = crate_info,
        toolchain = toolchain,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        compilation_outputs = compilation_outputs,
        linking_outputs = linking_outputs,
        dep_cc_infos = dep_cc_infos,
        link_std_dylib = link_std_dylib,
        use_pic = use_pic,
        stripped_file = stripped_binary,
        dwp_file = dwp_file,
    )

    output_group_info = {}

    if pdb_file:
        output_group_info["pdb_file"] = depset([pdb_file])
    if dsym_folder:
        output_group_info["dsym_folder"] = depset([dsym_folder])
    if build_metadata:
        output_group_info["build_metadata"] = depset([build_metadata])
        if rustc_rmeta_output:
            output_group_info["rustc_rmeta_output"] = depset([rustc_rmeta_output])
    if rustc_output:
        output_group_info["rustc_output"] = depset([rustc_output])
    if profiling_dir:
        output_group_info["self_profile"] = depset([profiling_dir])
    if output_group_info:
        providers.append(OutputGroupInfo(**output_group_info))

    # A bit unfortunate, but sidecar the lints info so rustdoc can access the
    # set of lints from the target it is documenting.
    if hasattr(ctx.attr, "lint_config") and ctx.attr.lint_config:
        providers.append(ctx.attr.lint_config[LintsInfo])

    return providers

def _execution_requirements(args):
    """The execution requirements of a `Rustc` action.

    Args:
        args (struct): The arguments from `construct_arguments`.

    Returns:
        dict: The requirements, or `None` when there are none.
    """
    requirements = dict(args.execution_requirements)
    if args.supports_path_mapping:
        requirements["supports-path-mapping"] = ""
    return requirements or None

def _runs_rustc_directly(ctx):
    """Whether `Rustc` actions of the current target run `rustc` with no wrapper at all.

    Args:
        ctx (ctx): The current target's context object.

    Returns:
        bool: True for the rule that builds the bootstrap process wrapper.
    """
    return (
        not ctx.executable._process_wrapper and
        hasattr(ctx.executable, "_bootstrap_process_wrapper") and
        not ctx.executable._bootstrap_process_wrapper
    )

def _has_placeholder(value):
    """Whether a string holds a placeholder that only a process wrapper can expand."""
    return "${pwd}" in value or "${exec_root}" in value or "${output_base}" in value

def is_no_std(ctx, toolchain, crate_is_test):
    return not (is_exec_configuration(ctx) or crate_is_test or toolchain._no_std == "off")

def _should_use_rustc_allocator_libraries(toolchain):
    use_or_default = toolchain._experimental_use_allocator_libraries_with_mangled_symbols
    if use_or_default not in [-1, 0, 1]:
        fail("unexpected value of experimental_use_allocator_libraries_with_mangled_symbols (should be one of [-1, 0, 1]): " + use_or_default)
    if use_or_default == -1:
        return toolchain._experimental_use_allocator_libraries_with_mangled_symbols_setting
    return bool(use_or_default)

def _collect_dep_cc_infos(ctx, toolchain, crate_info, link_std_dylib):
    """Collects CcInfo providers for the standard library, allocator, and dependencies.

    Args:
        ctx (ctx): The calling rule's context object.
        toolchain (rust_toolchain): The current target's `rust_toolchain`.
        crate_info (CrateInfo): The `CrateInfo` provider of the target crate.
        link_std_dylib (bool): Whether the standard library is dynamically linked.

    Returns:
        list[CcInfo]: `CcInfo` providers for malloc, std/alloc, stdlib linkflags, and crate dependencies.
    """
    malloc_library = ctx.attr._custom_malloc or ctx.attr.malloc
    cc_infos = [
        cc_info
        for cc_info in [
            malloc_library[CcInfo],
            _get_std_and_alloc_info(ctx, toolchain, crate_info, link_std_dylib),
            toolchain.stdlib_linkflags,
        ]
        if cc_info
    ]
    for dep in crate_info.deps.to_list():
        if dep.cc_info:
            cc_infos.append(dep.cc_info)
    return cc_infos

def _establish_debug_package_info(
        ctx,
        crate_info,
        toolchain,
        cc_toolchain,
        feature_configuration,
        compilation_outputs,
        linking_outputs,
        dep_cc_infos,
        link_std_dylib,
        use_pic,
        stripped_file,
        dwp_file):
    """Creates `.stripped` and `.dwp` actions for `rust_binary` targets and returns `DebugPackageInfo`.

    Mirrors `cc_binary` behavior in `rules_cc` so `rust_binary` targets expose
    `%{name}.stripped` and `%{name}.dwp` implicit outputs and provide `DebugPackageInfo`.

    Args:
        ctx (ctx): The calling rule's context object.
        crate_info (CrateInfo): The `CrateInfo` provider of the target crate.
        toolchain (rust_toolchain): The current target's `rust_toolchain`.
        cc_toolchain (CcToolchainInfo): The current `CcToolchainInfo`.
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        compilation_outputs (CcCompilationOutputs): The current crate's compilation outputs (`dwo` outputs).
        linking_outputs (CcLinkingOutputs): Outputs from `cc_common.link`, if used (for LTO `.dwo` artifacts).
        dep_cc_infos (list[CcInfo], optional): Precomputed dependency `CcInfo` list, if already collected.
        link_std_dylib (bool): Whether the standard library is dynamically linked.
        use_pic (bool): Whether the build uses PIC.
        stripped_file (File, optional): Predeclared `.stripped` output file, or `None` if not applicable.
        dwp_file (File, optional): Predeclared `.dwp` output file, or `None` if not applicable.

    Returns:
        list[DebugPackageInfo]: A single-element list with `DebugPackageInfo` for eligible
            `rust_binary` targets, or an empty list otherwise.
    """
    if not stripped_file or not dwp_file:
        return []

    if not cc_toolchain or not hasattr(cc_toolchain, "_strip_files"):
        ctx.actions.symlink(output = stripped_file, target_file = crate_info.output)
        ctx.actions.write(output = dwp_file, content = "")
        return []

    cc_helper.create_strip_action(
        ctx,
        cc_toolchain,
        ctx.fragments.cpp,
        crate_info.output,
        stripped_file,
        feature_configuration,
    )
    if dep_cc_infos == None:
        dep_cc_infos = _collect_dep_cc_infos(ctx, toolchain, crate_info, link_std_dylib)
    cc_debug_context = cc_helper.merge_cc_debug_contexts(
        compilation_outputs,
        dep_cc_infos,
    )

    # create_debug_packager_actions packages all transitive .dwo files into dwp_file,
    # or writes an empty dwp_file when fission/split-debuginfo is disabled.
    dwo_files = create_debug_packager_actions(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        dwp_output = dwp_file,
        cc_compilation_outputs = compilation_outputs,
        cc_debug_context = cc_debug_context,
        feature_configuration = feature_configuration,
        linking_mode = linker_mode.LINKING_STATIC,
        use_pic = use_pic,
        lto_artifacts = linking_outputs.all_lto_artifacts() if linking_outputs else (),
    )
    should_create_per_object_debug_info = _should_create_per_object_debug_info(
        feature_configuration,
        ctx.fragments.cpp,
    )
    debug_package_kwargs = {"dwo_files": dwo_files} if dwo_files != None else {}

    return [
        DebugPackageInfo(
            target_label = ctx.label,
            stripped_file = stripped_file,
            unstripped_file = crate_info.output,
            dwp_file = dwp_file if should_create_per_object_debug_info else None,
            **debug_package_kwargs
        ),
    ]

def _should_create_per_object_debug_info(feature_configuration, cpp_configuration):
    if not feature_configuration:
        return False

    # cc_helper.should_create_per_object_debug_info calls
    # feature_configuration.is_enabled(), which does not exist on Bazel 7's
    # native FeatureConfiguration objects.
    if hasattr(feature_configuration, "is_enabled") and hasattr(cc_helper, "should_create_per_object_debug_info"):
        return cc_helper.should_create_per_object_debug_info(feature_configuration, cpp_configuration)
    return (
        cpp_configuration.fission_active_for_current_compilation_mode() and
        cc_common.is_enabled(feature_configuration = feature_configuration, feature_name = "per_object_debug_info")
    )

def _get_std_and_alloc_info(ctx, toolchain, crate_info, link_std_dylib):
    # Handles standard libraries and allocator shims.
    #
    # The standard libraries vary across two dimensions:
    # * "std" vs "nostd" flavors,
    # * dynamically vs statically linked.
    #
    # The allocator libraries vary along two dimensions:
    # * the type of rust allocator used (default or global)
    # * the mechanism providing the libraries (via the rust rules
    #   allocator_libraries attribute, or via the rust toolchain allocator
    #   attributes).
    #
    # When provided, the allocator_libraries attribute takes precedence over the
    # toolchain allocator attributes.
    if link_std_dylib and not toolchain.libstd_dylib_and_allocator_ccinfo:
        fail("link_std_dylib was requested but no std dylib is available for this toolchain target.")

    libs = None
    attr_allocator_library = None
    attr_global_allocator_library = None
    if _should_use_rustc_allocator_libraries(toolchain) and hasattr(ctx.attr, "allocator_libraries"):
        libs = ctx.attr.allocator_libraries[AllocatorLibrariesInfo]
        attr_allocator_library = libs.allocator_library
        attr_global_allocator_library = libs.global_allocator_library
    if is_exec_configuration(ctx):
        if attr_allocator_library:
            if link_std_dylib:
                return libs.libstd_dylib_and_allocator_ccinfo
            return libs.libstd_and_allocator_ccinfo
        if link_std_dylib:
            return toolchain.libstd_dylib_and_allocator_ccinfo
        return toolchain.libstd_and_allocator_ccinfo
    if toolchain._experimental_use_global_allocator:
        if is_no_std(ctx, toolchain, crate_info.is_test):
            if attr_global_allocator_library:
                return libs.nostd_and_global_allocator_ccinfo
            return toolchain.nostd_and_global_allocator_ccinfo
        else:
            if attr_global_allocator_library:
                if link_std_dylib:
                    return libs.libstd_dylib_and_global_allocator_ccinfo
                return libs.libstd_and_global_allocator_ccinfo
            if link_std_dylib:
                return toolchain.libstd_dylib_and_global_allocator_ccinfo
            return toolchain.libstd_and_global_allocator_ccinfo
    if attr_allocator_library:
        if link_std_dylib:
            return libs.libstd_dylib_and_allocator_ccinfo
        return libs.libstd_and_allocator_ccinfo
    if link_std_dylib:
        return toolchain.libstd_dylib_and_allocator_ccinfo
    return toolchain.libstd_and_allocator_ccinfo

def _is_dylib(dep):
    """Determine if the dependency represents a dynamic library.

    Args:
        dep (LibraryToLink): The `LibraryToLink` component of a target (e.g. from `CcInfo`)

    Returns:
        bool: True if the dependency should be thought of as a dynamic library.
    """
    return not bool(dep.static_library or dep.pic_static_library)

def _collect_nonstatic_linker_inputs(cc_info, include_final_link_requirements):
    nonstatic_linker_inputs = []
    for linker_input in cc_info.linking_context.linker_inputs.to_list():
        dylibs = [
            lib
            for lib in linker_input.libraries
            if _is_dylib(lib)
        ]
        user_link_flags = linker_input.user_link_flags if include_final_link_requirements else []
        additional_inputs = linker_input.additional_inputs if include_final_link_requirements else []
        if dylibs or user_link_flags or additional_inputs:
            nonstatic_linker_inputs.append(cc_common.create_linker_input(
                owner = linker_input.owner,
                libraries = depset(dylibs),
                user_link_flags = depset(user_link_flags),
                additional_inputs = depset(additional_inputs),
            ))
    return nonstatic_linker_inputs

def _add_lto_flags(ctx, toolchain, args, crate):
    """Adds flags to an Args object to configure LTO for 'rustc'.

    Args:
        ctx (ctx): The calling rule's context object.
        toolchain (rust_toolchain): The current target's `rust_toolchain`.
        args (Args): A reference to an Args object
        crate (CrateInfo): A CrateInfo provider
    """
    lto_args = construct_lto_arguments(ctx, toolchain, crate)
    args.add_all(lto_args)

def _add_codegen_units_flags(toolchain, emit, args):
    """Adds flags to an Args object to configure codegen_units for 'rustc'.

    https://doc.rust-lang.org/rustc/codegen-options/index.html#codegen-units

    Args:
        toolchain (rust_toolchain): The current target's `rust_toolchain`.
        emit (list): Values for the --emit flag to rustc.
        args (Args): A reference to an Args object
    """

    # If we're emitting an object file, the build rules expect to see a single
    # object file.
    if _will_emit_object_file(emit):
        args.add("-Ccodegen-units=1")
        return

    if not is_codegen_units_enabled(toolchain):
        return

    args.add("-Ccodegen-units={}".format(toolchain._codegen_units))

def establish_cc_info(ctx, attr, crate_info, toolchain, cc_toolchain, feature_configuration, interface_library, use_pic, debug_context = None):
    """If the produced crate is suitable yield a CcInfo to allow for interop with cc rules

    Args:
        ctx (ctx): The rule's context object
        attr (struct): Attributes to use in gathering CcInfo
        crate_info (CrateInfo): The CrateInfo provider of the target crate
        toolchain (rust_toolchain): The current `rust_toolchain`
        cc_toolchain (CcToolchainInfo): The current `CcToolchainInfo`
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        interface_library (File): Optional interface library for cdylib crates on Windows.
        use_pic: (boolean): Whether the build should use PIC.
        debug_context (CcDebugContextInfo): The current debug context.

    Returns:
        list: A list containing the `CcInfo` provider and optionally `AllocatorLibrariesImplInfo`
            provider used when this crate is used as the rust allocator library implementation.
    """

    # A test will not need to produce CcInfo as nothing can depend on test targets
    if crate_info.is_test:
        return []

    # Only generate CcInfo for particular crate types
    if crate_info.type not in ("dylib", "staticlib", "cdylib", "rlib", "lib"):
        return []

    dot_a = None
    library_to_link = None

    if crate_info.type == "staticlib":
        if cc_toolchain:
            kwargs = {}
            if use_pic:
                kwargs["pic_static_library"] = crate_info.output
            else:
                kwargs["static_library"] = crate_info.output

            library_to_link = cc_common.create_library_to_link(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                alwayslink = getattr(attr, "alwayslink", False),
                **kwargs
            )
    elif crate_info.type in ("rlib", "lib"):
        # bazel hard-codes a check for endswith((".a", ".pic.a",
        # ".lib")) in create_library_to_link, so we work around that
        # by creating a symlink to the .rlib with a .a extension.
        dot_a = make_static_lib_symlink(ctx.label.package, ctx.actions, crate_info.output)

        kwargs = {}
        if use_pic:
            kwargs["pic_static_library"] = dot_a
        else:
            kwargs["static_library"] = dot_a

        library_to_link = cc_common.create_library_to_link(
            actions = ctx.actions,
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
            alwayslink = getattr(attr, "alwayslink", False),
            **kwargs
        )
    elif crate_info.type == "cdylib":
        if cc_toolchain:
            library_to_link = cc_common.create_library_to_link(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                dynamic_library = crate_info.output,
                interface_library = interface_library,
            )
    elif crate_info.type == "dylib":
        if cc_toolchain:
            library_to_link = cc_common.create_library_to_link(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                dynamic_library = crate_info.output,
            )
    else:
        fail("Unexpected case")

    link_input = cc_common.create_linker_input(
        owner = crate_info.owner or ctx.label,
        libraries = depset([library_to_link]) if library_to_link else depset(),
    )

    linking_context = cc_common.create_linking_context(
        # TODO - What to do for no_std?
        linker_inputs = depset([link_input]),
    )

    cc_infos = [
        CcInfo(
            linking_context = linking_context,
            debug_context = debug_context,
        ),
        toolchain.stdlib_linkflags,
    ]

    # Flattening is okay since crate_info.deps only records direct deps.
    for dep in crate_info.deps.to_list():
        if dep.cc_info:
            # Static dependencies are bundled into both crate types. Shared libraries
            # remain final-link dependencies, as do a staticlib's user link flags.
            if crate_info.type in ["cdylib", "staticlib"]:
                nonstatic_linker_inputs = _collect_nonstatic_linker_inputs(
                    dep.cc_info,
                    include_final_link_requirements = crate_info.type == "staticlib",
                )
                if nonstatic_linker_inputs:
                    linking_context = cc_common.create_linking_context(
                        linker_inputs = depset(nonstatic_linker_inputs),
                    )
                    cc_infos.append(CcInfo(linking_context = linking_context))
            else:
                cc_infos.append(dep.cc_info)

    if crate_info.type in ("rlib", "lib"):
        # We're an rlib or lib, which uses the default toolchain setting for std dylib linking.
        libstd_and_allocator_cc_info = _get_std_and_alloc_info(ctx, toolchain, crate_info, toolchain._link_std_dylib)
        if libstd_and_allocator_cc_info:
            # TODO: if we already have an rlib in our deps, we could skip this
            cc_infos.append(libstd_and_allocator_cc_info)

    providers = [cc_common.merge_cc_infos(cc_infos = cc_infos)]
    if crate_info.type == "staticlib":
        # The static archive is the output.
        dot_a = crate_info.output
    if dot_a:
        providers.append(AllocatorLibrariesImplInfo(static_archive = dot_a))
    return providers

def add_edition_flags(args, crate):
    """Adds the Rust edition flag to an arguments object reference

    Args:
        args (Args): A reference to an Args object
        crate (CrateInfo): A CrateInfo provider
    """
    if crate.edition != "2015":
        args.add(crate.edition, format = "--edition=%s")

def _process_build_scripts(
        build_info,
        dep_info,
        crate_type,
        is_test = False,
        include_link_flags = True,
        include_transitive_data = False,
        include_transitive_build_script_data = True):
    """Gathers the outputs from a target's `cargo_build_script` action.

    Args:
        build_info (BuildInfo): The target Build's dependency info.
        dep_info (DepInfo): The Depinfo provider form the target Crate's set of inputs.
        crate_type (str): The consuming crate type.
        is_test (bool): Whether the consumer is a test harness.
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
        include_transitive_data (bool, optional): Whether to include transitive data dependencies in compile inputs.
        include_transitive_build_script_data (bool, optional): Whether to include the `compile_data` of the build
            scripts of dependencies. Only an action which links needs it.

    Returns:
        tuple: A tuple: A tuple of the following items:
            - (depset[File]): A list of all build info `OUT_DIR` File objects
            - (File|None): The `File` for the current build info's `OUT_DIR`,
              or `None` when no build script supplies one. Exposed so that
              consumers can pass it through `Args.add_all`, which lets
              Bazel's path mapping (`--experimental_output_paths=strip`)
              rewrite the path at argv-expansion time.
            - (File): An optional path to a generated environment file from a `cargo_build_script` target
            - (depset[File]): All direct and transitive build flags from the current build info.
    """
    direct_inputs = []
    transitive_inputs = [dep_info.link_search_path_files]
    if include_transitive_data:
        transitive_inputs.append(dep_info.transitive_data)

    # Arguments to the commandline line wrapper that are going to be used
    # to create the final command line
    out_dir = None
    build_env_file = None
    build_flags_files = []

    # We include the direct dep build_info because crates which use cargo build scripts may need to e.g. include_str! a generated file.
    if build_info:
        if build_info.out_dir:
            out_dir = build_info.out_dir
            direct_inputs.append(build_info.out_dir)
        build_env_file = build_info.rustc_env
        if build_info.flags:
            build_flags_files.append(build_info.flags)
        if build_info.linker_flags and include_link_flags:
            build_flags_files.append(build_info.linker_flags)
            direct_inputs.append(build_info.linker_flags)

        # `cargo::rustc-link-arg-bins` applies only to binary targets, and (like
        # cargo) only from the crate's own build script — not transitively.
        if crate_type == "bin" and not is_test and getattr(build_info, "bin_link_flags", None):
            direct_inputs.append(build_info.bin_link_flags)

        transitive_inputs.append(build_info.compile_data)

    # We include transitive dep build_infos because cargo build scripts may generate files which get linked into the final binary.
    # Every `out_dir` stays an input of every action, as the search paths passed to each rustc invocation point into
    # them. The `compile_data` of a dependency's build script is only for linking.
    for dep_build_info in dep_info.transitive_build_infos.to_list():
        if dep_build_info.out_dir:
            direct_inputs.append(dep_build_info.out_dir)
        if include_transitive_build_script_data:
            transitive_inputs.append(dep_build_info.compile_data)

        # `cargo::rustc-cdylib-link-arg` applies only to cdylib targets, and (like
        # cargo, see rust-lang/cargo#9562) propagates transitively to them. The
        # crate's own build script is included here via `transitive_build_infos`.
        if crate_type == "cdylib" and not is_test and getattr(dep_build_info, "cdylib_link_flags", None):
            build_flags_files.append(dep_build_info.cdylib_link_flags)
            direct_inputs.append(dep_build_info.cdylib_link_flags)

    out_dir_compile_inputs = depset(
        direct_inputs,
        transitive = transitive_inputs,
    )

    return (
        out_dir_compile_inputs,
        out_dir,
        build_env_file,
        depset(build_flags_files, transitive = [dep_info.link_search_path_files]),
    )

def _compute_rpaths(toolchain, output_dir, dep_info, use_pic, link_std_dylib, output_file = None, workspace_name = ""):
    """Determine the artifact's rpaths relative to the bazel root for runtime linking of shared libraries.

    Args:
        toolchain (rust_toolchain): The current `rust_toolchain`
        output_dir (str): The output directory of the current target
        dep_info (DepInfo): The current target's dependency info
        use_pic: If set, prefers pic_static_library over static_library.
        link_std_dylib (bool): If the current target should link the stdlib as a dynamic library.
        output_file (File): The output binary file, used for runfiles-tree RPATHs.
        workspace_name (str): The workspace name, used for runfiles-tree RPATHs.

    Returns:
        depset: A set of relative paths from the output directory to each dependency
    """

    # Windows has no rpath equivalent, so always return an empty depset.
    # Fuchsia assembles shared libraries during packaging.
    if toolchain.target_os == "windows" or toolchain.target_os == "fuchsia":
        return depset([])

    dylibs = [
        get_preferred_artifact(lib, use_pic)
        for linker_input in dep_info.transitive_noncrates.to_list()
        for lib in linker_input.libraries
        if _is_dylib(lib)
    ]

    # Include std dylib if dylib linkage is enabled
    if link_std_dylib:
        # TODO: Make toolchain.rust_std to only include libstd.so
        # When dylib linkage is enabled, toolchain.rust_std should only need to
        # include libstd.so. Hence, no filtering needed.
        if toolchain.rust_std_dylib:
            dylibs.append(toolchain.rust_std_dylib)

    if not dylibs:
        return depset([])

    # For darwin, dylibs compiled by Bazel will fail to be resolved at runtime
    # without a version of Bazel that includes
    # https://github.com/bazelbuild/bazel/pull/13427. This is known to not be
    # included in Bazel 4.1 and below.
    if toolchain.target_os not in ["linux", "darwin", "macos", "android"]:
        fail("Runtime linking is not supported on {}, but found {}".format(
            toolchain.target_os,
            dep_info.transitive_noncrates,
        ))

    # RPATHs must cover three execution scenarios:
    #
    # A) Binary runs from exec root (local, sandboxed, or as symlink).
    # $ORIGIN is the exec-root dir. Exec-root-relative RPATHs resolve.
    #
    # B) Binary runs from exec root but dylibs are only in the runfiles tree.
    #  $ORIGIN is the exec-root dir, and the runfiles tree is at
    # $ORIGIN/<basename>.runfiles/.
    #
    # C) Binary runs from inside the runfiles tree. $ORIGIN is inside
    # <basename>.runfiles/<workspace>/pkg/. Short-path-relative RPATHs
    # navigate within the runfiles tree.

    # (A) Exec-root RPATHs.
    rpaths = [
        relativize(lib_dir, output_dir)
        for lib_dir in _get_dir_names(dylibs)
    ]

    if output_file and workspace_name:
        # (B) Runfiles-from-outside RPATHs.
        runfiles_base = output_file.basename + ".runfiles"
        runfiles_dirs = {}
        for f in dylibs:
            short_dir = paths.dirname(f.short_path)
            if f.short_path.startswith("../"):
                # External repo: short_path is "../<repo>/<path>", runfiles
                # tree places it at "<repo>/<path>" at the runfiles root.
                runfiles_dirs[paths.join(runfiles_base, short_dir[3:])] = None
            else:
                # Main repo: runfiles tree places it under "<workspace>/".
                runfiles_dirs[paths.join(runfiles_base, workspace_name, short_dir)] = None
        rpaths.extend(runfiles_dirs.keys())

        # (C) Short-path RPATHs (binary running inside runfiles tree).
        output_short_dir = paths.dirname(output_file.short_path)
        for f in dylibs:
            rpath = relativize(paths.dirname(f.short_path), output_short_dir)
            if rpath not in rpaths:
                rpaths.append(rpath)

    return depset(rpaths)

def _get_dir_names(files):
    """Returns a list of directory names from the given list of File objects

    Args:
        files (list): A list of File objects

    Returns:
        list: A list of directory names for all files
    """
    dirs = {}
    for f in files:
        dirs[f.dirname] = None
    return dirs.keys()

def add_crate_link_flags(args, dep_info, force_all_deps_direct = False, use_metadata = False):
    """Adds link flags to an Args object reference

    Args:
        args (Args): An arguments object reference
        dep_info (DepInfo): The current target's dependency info
        force_all_deps_direct (bool, optional): Whether to pass the transitive rlibs with --extern
            to the commandline as opposed to -L.
        use_metadata (bool, optional): Build command line arguments using metadata for crates that provide it.
    """

    direct_crates = depset(
        transitive = [
            dep_info.direct_crates,
            dep_info.transitive_crates,
        ],
    ) if force_all_deps_direct else dep_info.direct_crates

    crate_to_link_flags = _crate_to_link_flag_metadata if use_metadata else _crate_to_link_flag
    args.add_all(direct_crates, uniquify = True, map_each = crate_to_link_flags)

    args.add_all(
        dep_info.transitive_crates,
        map_each = _get_crate_dirname,
        uniquify = True,
        format_each = "-Ldependency=%s",
    )

def _crate_to_link_flag_metadata(crate):
    """A helper macro used by `add_crate_link_flags` for adding crate link flags to a Arg object

    Args:
        crate (CrateInfo|AliasableDepInfo): A CrateInfo or an AliasableDepInfo provider

    Returns:
        list: Link flags for the given provider
    """

    # This is AliasableDepInfo, we should use the alias as a crate name
    if hasattr(crate, "dep"):
        name = crate.name
        crate_info = crate.dep
    else:
        name = crate.name
        crate_info = crate

    lib_or_meta = crate_info.metadata
    if not crate_info.metadata or not crate_info.metadata_supports_pipelining:
        lib_or_meta = crate_info.output
    return ["--extern={}={}".format(name, lib_or_meta.path)]

def _crate_to_link_flag(crate):
    """A helper macro used by `add_crate_link_flags` for adding crate link flags to a Arg object

    Args:
        crate (CrateInfo|AliasableDepInfo): A CrateInfo or an AliasableDepInfo provider

    Returns:
        list: Link flags for the given provider
    """

    # This is AliasableDepInfo, we should use the alias as a crate name
    if hasattr(crate, "dep"):
        name = crate.name
        crate_info = crate.dep
    else:
        name = crate.name
        crate_info = crate
    return ["--extern={}={}".format(name, crate_info.output.path)]

def _get_crate_dirname(crate):
    """A helper macro used by `add_crate_link_flags` for getting the directory name of the current crate's output path

    Args:
        crate (CrateInfo): A CrateInfo provider from the current rule

    Returns:
        str: The directory name of the the output File that will be produced.
    """
    return crate.output.dirname

def portable_link_flags(
        lib,
        use_pic,
        ambiguous_libs,
        get_lib_name,
        for_darwin = False,
        flavor_msvc = False):
    """_summary_

    Args:
        lib (_type_): _description_
        use_pic (_type_): _description_
        ambiguous_libs (_type_): _description_
        get_lib_name (_type_): _description_
        for_darwin (bool, optional): _description_. Defaults to False.
        flavor_msvc (bool, optional): _description_. Defaults to False.

    Returns:
        _type_: _description_
    """
    artifact = get_preferred_artifact(lib, use_pic)
    if ambiguous_libs and artifact.short_path in ambiguous_libs:
        artifact = ambiguous_libs[artifact.short_path]
    if lib.static_library or lib.pic_static_library:
        # To ensure appropriate linker library argument order, in the presence
        # of both native libraries that depend on rlibs and rlibs that depend
        # on native libraries, we use an approach where we "sandwich" the
        # rust libraries between two similar sections of all of native
        # libraries:
        # n1 n2 ... r1 r2 ... n1 n2 ...
        # A         B         C
        # This way any dependency from a native library to a rust library
        # is resolved from A to B, and any dependency from a rust library to
        # a native one is resolved from B to C.
        # The question of resolving dependencies from a native library from A
        # to any rust library is addressed in a different place, where we
        # create symlinks to the rlibs, pretending they are native libraries,
        # and adding references to these symlinks in the native section A.
        # We rely in the behavior of -Clink-arg to put the linker args
        # at the end of the linker invocation constructed by rustc.

        # We skip adding `-Clink-arg=-l` for libstd and libtest from the standard library, as
        # these two libraries are present both as an `.rlib` and a `.so` format.
        # On linux, Rustc adds a -Bdynamic to the linker command line before the libraries specified
        # with `-Clink-arg`, which leads to us linking against the `.so`s but not putting the
        # corresponding value to the runtime library search paths, which results in a
        # "cannot open shared object file: No such file or directory" error at execution time.
        # We can fix this by adding a `-Clink-arg=-Bstatic` on linux, but we don't have that option for
        # macos. The proper solution for this issue would be to remove `libtest-{hash}.so` and `libstd-{hash}.so`
        # from the toolchain. However, it is not enough to change the toolchain's `rust_std_{...}` filegroups
        # here: https://github.com/bazelbuild/rules_rust/blob/a9d5d894ad801002d007b858efd154e503796b9f/rust/private/repository_utils.bzl#L144
        # because rustc manages to escape the sandbox and still finds them at linking time.
        # We need to modify the repository rules to erase those files completely.
        if "lib/rustlib" in artifact.path and (
            artifact.basename.startswith("libtest-") or artifact.basename.startswith("libstd-") or
            artifact.basename.startswith("test-") or artifact.basename.startswith("std-")
        ):
            return [] if for_darwin else ["-lstatic=%s" % get_lib_name(artifact)]

        if flavor_msvc:
            return [
                "-lstatic=%s" % get_lib_name(artifact),
                "-Clink-arg={}".format(artifact.basename),
            ]
        else:
            return [
                "-lstatic=%s" % get_lib_name(artifact),
                "-Clink-arg=-l{}".format(get_lib_name(artifact)),
            ]
    elif _is_dylib(lib):
        return [
            "-ldylib=%s" % get_lib_name(artifact),
        ]

    return []

def _add_user_link_flags(ret, linker_input):
    ret.extend(["--codegen=link-arg={}".format(flag) for flag in linker_input.user_link_flags])

def _make_link_flags_windows(make_link_flags_args, flavor_msvc, use_direct_driver):
    linker_input, use_pic, ambiguous_libs, include_link_flags = make_link_flags_args
    ret = []
    prefix = "" if use_direct_driver else "-Wl,"
    for lib in linker_input.libraries:
        if lib.alwayslink:
            if flavor_msvc:
                ret.append("-Clink-arg=/WHOLEARCHIVE:%s" % get_preferred_artifact(lib, use_pic).path)
            else:
                ret.extend([
                    ("-Clink-arg=%s--whole-archive" % prefix),
                    ("-Clink-arg=%s" % get_preferred_artifact(lib, use_pic).path),
                    ("-Clink-arg=%s--no-whole-archive" % prefix),
                ])
        elif include_link_flags:
            get_lib_name = get_lib_name_for_windows if flavor_msvc else get_lib_name_default
            ret.extend(portable_link_flags(lib, use_pic, ambiguous_libs, get_lib_name, flavor_msvc = flavor_msvc))

    # Windows toolchains can inherit POSIX defaults like -pthread from C deps,
    # which fails to link with the MinGW/LLD toolchain. Drop them here.
    for flag in linker_input.user_link_flags:
        if flag in ("-pthread", "-lpthread"):
            continue
        ret.append("--codegen=link-arg={}".format(flag))
    return ret

def _make_link_flags_windows_msvc(make_link_flags_args, use_direct_driver):
    return _make_link_flags_windows(make_link_flags_args, flavor_msvc = True, use_direct_driver = use_direct_driver)

def _make_link_flags_windows_gnu(make_link_flags_args, use_direct_driver):
    return _make_link_flags_windows(make_link_flags_args, flavor_msvc = False, use_direct_driver = use_direct_driver)

def _make_link_flags_darwin(make_link_flags_args, use_direct_driver):
    linker_input, use_pic, ambiguous_libs, include_link_flags = make_link_flags_args
    ret = []
    prefix = "" if use_direct_driver else "-Wl,"
    for lib in linker_input.libraries:
        if lib.alwayslink:
            ret.extend([
                ("-Clink-arg=%s-force_load" % (prefix)),
                ("-Clink-arg=%s%s" % (prefix, get_preferred_artifact(lib, use_pic).path)),
            ])
        elif include_link_flags:
            ret.extend(portable_link_flags(lib, use_pic, ambiguous_libs, get_lib_name_default, for_darwin = True))
    _add_user_link_flags(ret, linker_input)
    return ret

def _make_link_flags_default(make_link_flags_args, use_direct_driver):
    linker_input, use_pic, ambiguous_libs, include_link_flags = make_link_flags_args
    ret = []
    prefix = "" if use_direct_driver else "-Wl,"
    for lib in linker_input.libraries:
        if lib.alwayslink:
            ret.extend([
                ("-Clink-arg=%s--whole-archive" % prefix),
                ("-Clink-arg=%s" % get_preferred_artifact(lib, use_pic).path),
                ("-Clink-arg=%s--no-whole-archive" % prefix),
            ])
        elif include_link_flags:
            ret.extend(portable_link_flags(lib, use_pic, ambiguous_libs, get_lib_name_default))
    _add_user_link_flags(ret, linker_input)
    return ret

def _make_link_flags_default_indirect(make_link_flags_args):
    return _make_link_flags_default(make_link_flags_args, False)

def _make_link_flags_default_direct(make_link_flags_args):
    return _make_link_flags_default(make_link_flags_args, True)

def _make_link_flags_darwin_indirect(make_link_flags_args):
    return _make_link_flags_darwin(make_link_flags_args, False)

def _make_link_flags_darwin_direct(make_link_flags_args):
    return _make_link_flags_darwin(make_link_flags_args, True)

def _make_link_flags_windows_msvc_indirect(make_link_flags_args):
    return _make_link_flags_windows_msvc(make_link_flags_args, False)

def _make_link_flags_windows_msvc_direct(make_link_flags_args):
    return _make_link_flags_windows_msvc(make_link_flags_args, True)

def _make_link_flags_windows_gnu_indirect(make_link_flags_args):
    return _make_link_flags_windows_gnu(make_link_flags_args, False)

def _make_link_flags_windows_gnu_direct(make_link_flags_args):
    return _make_link_flags_windows_gnu(make_link_flags_args, True)

def _get_make_link_flag_funcs(target_os, target_abi, use_direct_link_driver):
    """Select the appropriate functions for producing link arguments and library names.

    Args:
        target_os (str): The target platform triple system component.
        target_abi (str): The target platform triple abi component.
        use_direct_link_driver (bool): Whether or not linking is done directly via
            a link driver (`rust-lld`, `lld`, `lld-link.exe`, etc) vs indirectly via
            a compiler (`gcc`, `clang`, `clang-cl.exe`, etc)

    Returns:
        tuple:
            - callable: The function for producing link args.
            - callable: The function for formatting link library names.
    """
    get_lib_name = get_lib_name_default

    if target_os == "windows":
        if target_abi == "msvc":
            make_link_flags = _make_link_flags_windows_msvc_direct if use_direct_link_driver else _make_link_flags_windows_msvc_indirect
            get_lib_name = get_lib_name_for_windows
        else:
            make_link_flags = _make_link_flags_windows_gnu_direct if use_direct_link_driver else _make_link_flags_windows_gnu_indirect
    elif target_os.startswith(("mac", "darwin", "ios")):
        make_link_flags = _make_link_flags_darwin_direct if use_direct_link_driver else _make_link_flags_darwin_indirect
    else:
        make_link_flags = _make_link_flags_default_direct if use_direct_link_driver else _make_link_flags_default_indirect

    return (make_link_flags, get_lib_name)

def _libraries_dirnames(make_link_flags_args):
    link_input, use_pic, _, _ = make_link_flags_args

    # De-duplicate names.
    return depset([get_preferred_artifact(lib, use_pic).dirname for lib in link_input.libraries]).to_list()

def _add_native_link_flags(
        args,
        dep_info,
        linkstamp_outs,
        ambiguous_libs,
        crate_type,
        toolchain,
        cc_toolchain,
        feature_configuration,
        compilation_mode,
        use_direct_link_driver,
        include_link_flags = True):
    """Adds linker flags for all dependencies of the current target.

    Args:
        args (Args): The Args struct for a ctx.action
        dep_info (DepInfo): Dependency Info provider
        linkstamp_outs (list): Linkstamp outputs of native dependencies
        ambiguous_libs (dict): Ambiguous libs, see `_disambiguate_libs`
        crate_type: Crate type of the current target
        toolchain (rust_toolchain): The current `rust_toolchain`
        cc_toolchain (CcToolchainInfo): The current `cc_toolchain`
        feature_configuration (FeatureConfiguration): feature configuration to use with cc_toolchain
        compilation_mode (bool): The compilation mode for this build.
        use_direct_link_driver (bool): Whether the linker is a direct driver (e.g. `ld`, `wasm-ld`) vs a wrapper (e.g. `clang`, `gcc`).
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
    """

    use_pic = should_use_pic(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_type = crate_type,
        compilation_mode = compilation_mode,
        toolchain = toolchain,
    )

    make_link_flags, get_lib_name = _get_make_link_flag_funcs(
        target_os = toolchain.target_os,
        target_abi = toolchain.target_abi,
        use_direct_link_driver = use_direct_link_driver,
    )

    # TODO(hlopko): Remove depset flattening by using lambdas once we are on >=Bazel 5.0
    make_link_flags_args = [(arg, use_pic, ambiguous_libs, include_link_flags) for arg in dep_info.transitive_noncrates.to_list()]
    args.add_all(make_link_flags_args, map_each = _libraries_dirnames, uniquify = True, format_each = "-Lnative=%s")
    if ambiguous_libs:
        # If there are ambiguous libs, the disambiguation symlinks to them are
        # all created in the same directory. Add it to the library search
        # path. Pass a `File` (not a `dirname` string) through `add_all` +
        # `map_each = _get_dirname` so Bazel can rewrite this argv entry
        # under path mapping; otherwise, raw `.dirname` strings remain at
        # the un-mapped `bazel-out/<config>/bin/...` location and the
        # path-mapped Rustc action can't find the symlinks.
        args.add_all(
            [ambiguous_libs.values()[0]],
            map_each = _get_dirname,
            format_each = "-Lnative=%s",
        )

    args.add_all(make_link_flags_args, map_each = make_link_flags)

    args.add_all(linkstamp_outs, format_each = "-Clink-args=%s")

    if cc_toolchain:
        if crate_type in ["dylib", "cdylib"]:
            # For shared libraries we want to link C++ runtime library dynamically
            # (for example libstdc++.so or libc++.so).
            args.add_all(
                cc_toolchain.dynamic_runtime_lib(feature_configuration = feature_configuration),
                map_each = _get_dirname,
                format_each = "-Lnative=%s",
            )
            if include_link_flags:
                args.add_all(
                    cc_toolchain.dynamic_runtime_lib(feature_configuration = feature_configuration),
                    map_each = get_lib_name,
                    format_each = "-ldylib=%s",
                )
        else:
            # For all other crate types we want to link C++ runtime library statically
            # (for example libstdc++.a or libc++.a).
            args.add_all(
                cc_toolchain.static_runtime_lib(feature_configuration = feature_configuration),
                map_each = _get_dirname,
                format_each = "-Lnative=%s",
            )
            if include_link_flags:
                args.add_all(
                    cc_toolchain.static_runtime_lib(feature_configuration = feature_configuration),
                    map_each = get_lib_name,
                    format_each = "-lstatic=%s",
                )

def _get_out_dir_path(file):
    """Return the path suitable for `--out-dir=<value>`.

    For a file output (rlib/binary), the containing directory. For a directory
    output (rustdoc HTML tree), the directory itself — rustdoc writes into
    `<--out-dir>/<crate_name>/`, and we want that inside the declared directory.

    Args:
        file (File): The crate's output File.

    Returns:
        str: Directory path to hand to `--out-dir=`.
    """
    return file.path if file.is_directory else file.dirname

def _get_private_out_dir_path(file):
    """Return an `--out-dir=<value>` private to the action producing `file`.

    rustc names its temporaries after the crate, so their paths are already
    long, and on Windows `link.exe` cannot open them once their absolute path
    exceeds `MAX_PATH`. The directory therefore sits directly under the
    output root and is named after a hash of the output's root-relative path:
    its length does not grow with the package path or a target name that
    contains `/`, and outputs in different packages still get different
    directories.

    Args:
        file (File): The action's primary output File.

    Returns:
        str: `<output root>/_rustc/<hash of file.short_path>`.
    """
    return "{}/_rustc/{}".format(file.root.path, repr(abs(hash(file.short_path))))

def _get_crate_root_path(args):
    """Get the path to the crate root.

    Args:
        args (tuple[File, str]): A tuple containing:
            - File: The crate root file or directory.
            - str: The path to the root source file if the first element is a directory.

    Returns:
        str: The path to the crate root.
    """
    file, root_path = args
    if file.is_directory:
        return paths.join(file.path, root_path)
    else:
        return file.path

def _get_dirname(file):
    """A helper function for `_add_native_link_flags`.

    Args:
        file (File): The target file

    Returns:
        str: Directory name of `file`
    """
    return file.dirname

def _collect_per_crate_rustc_flags(ctx, crate_root, per_crate_rustc_flags):
    """Return all matching per-crate rustc flags.

    Args:
        ctx (ctx): The source rule's context object
        crate_root (File): The root file of the crate
        per_crate_rustc_flags (list): A list of per_crate_rustc_flag values

    Returns:
        List[str]: matching per-crate rustc flags
    """

    flags = []

    for per_crate_rustc_flag in per_crate_rustc_flags:
        at_index = per_crate_rustc_flag.find("@")
        if at_index == -1:
            fail("per_crate_rustc_flag '{}' does not follow the expected format: prefix_filter@flag".format(per_crate_rustc_flag))

        prefix_filter = per_crate_rustc_flag[:at_index]
        flag = per_crate_rustc_flag[at_index + 1:]
        if not flag:
            fail("per_crate_rustc_flag '{}' does not follow the expected format: prefix_filter@flag".format(per_crate_rustc_flag))

        if matches_prefix_filter(ctx.label, crate_root.path, prefix_filter):
            flags.append(flag)

    return flags

def _error_format_impl(ctx):
    """Implementation of the `error_format` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the ErrorFormatInfo provider
    """
    raw = ctx.build_setting_value
    if raw not in _error_format_values:
        fail("{} expected a value in `{}` but got `{}`".format(
            ctx.label,
            _error_format_values,
            raw,
        ))
    return [ErrorFormatInfo(error_format = raw)]

error_format = rule(
    doc = (
        "Change the [--error-format](https://doc.rust-lang.org/rustc/command-line-arguments.html#option-error-format) " +
        "flag from the command line with `--@rules_rust//rust/settings:error_format`. See rustc documentation for valid values."
    ),
    implementation = _error_format_impl,
    build_setting = config.string(flag = True),
)

def get_error_format(attr, attr_name):
    if hasattr(attr, attr_name):
        return getattr(attr, attr_name)[ErrorFormatInfo].error_format
    return "human"

def _always_enable_metadata_output_groups_impl(ctx):
    """Implementation of the `always_enable_metadata_output_groups` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the AlwaysEnableMetadataOutputGroupsInfo provider
    """
    return [AlwaysEnableMetadataOutputGroupsInfo(
        always_enable_metadata_output_groups = ctx.build_setting_value,
    )]

always_enable_metadata_output_groups = rule(
    doc = (
        "Setting this flag from the command line with `--@rules_rust//rust/settings:always_enable_metadata_output_groups` " +
        "will cause all rules to generate the `metadata` and `rustc_rmeta_output` output groups, " +
        "rather than the default behavior of only generated them for libraries when pipelined " +
        "compilation is enabled."
    ),
    implementation = _always_enable_metadata_output_groups_impl,
    build_setting = config.bool(flag = True),
)

def _rustc_output_diagnostics_impl(ctx):
    """Implementation of the `rustc_output_diagnostics` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the RustcOutputDiagnosticsInfo provider
    """
    return [RustcOutputDiagnosticsInfo(
        rustc_output_diagnostics = ctx.build_setting_value,
    )]

rustc_output_diagnostics = rule(
    doc = (
        "Setting this flag from the command line with `--@rules_rust//rust/settings:rustc_output_diagnostics` " +
        "makes rules_rust save rustc json output(suitable for consumption by rust-analyzer) in a file. " +
        "These are accessible via the `rustc_rmeta_output` (for pipelined compilation or if " +
        "`always_enable_metadata_output_groups` is enabled) and `rustc_output` output groups. " +
        "You can find these using `bazel cquery`"
    ),
    implementation = _rustc_output_diagnostics_impl,
    build_setting = config.bool(flag = True),
)

def _extra_rustc_env_impl(ctx):
    env_vars = parse_env_strings(ctx.build_setting_value)
    return ExtraRustcEnvInfo(extra_rustc_env = env_vars)

extra_rustc_env = rule(
    doc = (
        "Add additional environment variables to rustc in non-exec configuration using " +
        "`--@rules_rust//rust/settings:extra_rustc_env=FOO=bar`. Multiple values may be specified."
    ),
    implementation = _extra_rustc_env_impl,
    build_setting = config.string_list(flag = True),
)

def _extra_rustc_flags_impl(ctx):
    return ExtraRustcFlagsInfo(extra_rustc_flags = ctx.build_setting_value)

extra_rustc_flags = rule(
    doc = (
        "Add additional rustc_flags from the command line with `--@rules_rust//rust/settings:extra_rustc_flags`. " +
        "This flag should only be used for flags that need to be applied across the entire build. For options that " +
        "apply to individual crates, use the rustc_flags attribute on the individual crate's rule instead. NOTE: " +
        "These flags not applied to the exec configuration (proc-macros, cargo_build_script, etc); " +
        "use `--@rules_rust//rust/settings:extra_exec_rustc_flags` to apply flags to the exec configuration."
    ),
    implementation = _extra_rustc_flags_impl,
    build_setting = config.string_list(flag = True),
)

def _extra_rustc_flag_impl(ctx):
    return ExtraRustcFlagsInfo(extra_rustc_flags = [f for f in ctx.build_setting_value if f != ""])

extra_rustc_flag = rule(
    doc = (
        "Add additional rustc_flag from the command line with `--@rules_rust//rust/settings:extra_rustc_flag`. " +
        "Multiple uses are accumulated and appended after the extra_rustc_flags."
    ),
    implementation = _extra_rustc_flag_impl,
    build_setting = config.string_list(flag = True, repeatable = True),
)

def _extra_exec_rustc_flags_impl(ctx):
    return ExtraExecRustcFlagsInfo(extra_exec_rustc_flags = ctx.build_setting_value)

extra_exec_rustc_flags = rule(
    doc = (
        "Add additional rustc_flags in the exec configuration from the command line with `--@rules_rust//rust/settings:extra_exec_rustc_flags`. " +
        "This flag should only be used for flags that need to be applied across the entire build. " +
        "These flags only apply to the exec configuration (proc-macros, cargo_build_script, etc)."
    ),
    implementation = _extra_exec_rustc_flags_impl,
    attrs = {"scope": attr.string(default = "universal")},
    build_setting = config.string_list(flag = True),
)

def _extra_exec_rustc_env_impl(ctx):
    env_vars = parse_env_strings(ctx.build_setting_value)
    return ExtraExecRustcEnvInfo(extra_exec_rustc_env = env_vars)

extra_exec_rustc_env = rule(
    doc = (
        "Add additional environment variables to rustc in non-exec configuration using " +
        "`--@rules_rust//rust/settings:extra_exec_rustc_env=FOO=bar`. Multiple values may be specified."
    ),
    implementation = _extra_exec_rustc_env_impl,
    build_setting = config.string_list(flag = True),
)

def _extra_exec_rustc_flag_impl(ctx):
    return ExtraExecRustcFlagsInfo(extra_exec_rustc_flags = [f for f in ctx.build_setting_value if f != ""])

extra_exec_rustc_flag = rule(
    doc = (
        "Add additional rustc_flags in the exec configuration from the command line with `--@rules_rust//rust/settings:extra_exec_rustc_flag`. " +
        "Multiple uses are accumulated and appended after the extra_exec_rustc_flags."
    ),
    implementation = _extra_exec_rustc_flag_impl,
    attrs = {"scope": attr.string(default = "universal")},
    build_setting = config.string_list(flag = True, repeatable = True),
)

def _per_crate_rustc_flag_impl(ctx):
    return PerCrateRustcFlagsInfo(per_crate_rustc_flags = [f for f in ctx.build_setting_value if f != ""])

per_crate_rustc_flag = rule(
    doc = (
        "Add additional rustc_flag to matching crates from the command line with `--@rules_rust//rust/settings:per_crate_rustc_flag`. " +
        "The expected flag format is prefix_filter@flag, where any crate with a label or execution path starting with the prefix filter will be built with the given flag. " +
        "The label matching uses the canonical form of the label (i.e //package:label_name). " +
        "The execution path is the relative path to your workspace directory including the base name (including extension) of the crate root. " +
        "This flag is not applied to the exec configuration (proc-macros, cargo_build_script, etc). " +
        "Multiple uses are accumulated."
    ),
    implementation = _per_crate_rustc_flag_impl,
    build_setting = config.string_list(flag = True, repeatable = True),
)

def _no_std_impl(ctx):
    value = str(ctx.attr._no_std[BuildSettingInfo].value)
    if is_exec_configuration(ctx):
        return [config_common.FeatureFlagInfo(value = "off")]
    return [config_common.FeatureFlagInfo(value = value)]

no_std = rule(
    doc = (
        "No std; we need this so that we can distinguish between host and exec"
    ),
    attrs = {
        "_no_std": attr.label(default = "//rust/settings:no_std"),
    },
    implementation = _no_std_impl,
)

def _zself_profile_events_impl(ctx):
    events = []
    for val in ctx.build_setting_value:
        if not val:
            continue
        if "@" in val:
            pattern, event_types = val.split("@", 1)
            events.append((pattern, event_types))
        else:
            fail("zself_profile_events '{}' does not follow the expected format: prefix_filter@comma_separated_flag".format(val))
    return [UnstableSelfProfileInfo(events = events)]

zself_profile_events = rule(
    doc = (
        "Passes -Zself-profile and -Zself-profile-events flags to matching Rust crates." +
        "This feature allows end-users to profile rustc compiler performance on specific crates " +
        "using rustc's self-profiler. Because these flags are unstable, using them requires a " +
        "nightly compiler toolchain. The setting is configured from the command line via " +
        "`--@rules_rust//rust/settings:zself_profile_events`." +
        "The expected value format is `<prefix_filter>@<events_specification>`. Multiple uses of " +
        "this flag are accumulated, however only first <events_specification> will be applied for same" +
        "<prefix_filter>." +
        "If the target prefix matches with <prefix_filter>, `-Zself-profile` and `-Zself-profile-events` " +
        "with values as `<crate_name>.self-profile/` and <events_specification> respectively " +
        "is passed to rustc compiler. The generated profile files (e.g., `.mm_profdata`) are placed" +
        "under `bazel-out/bin/path/to/package/crate_name_self-profile/` which can be seen by passing" +
        " `--output_groups=self_profile` flag." +
        "blaze build //my/project:my_lib \\" +
        "--@rules_rust//rust/settings:zself_profile_events=//my/project@all \\" +
        "--output_groups=self_profile"
    ),
    implementation = _zself_profile_events_impl,
    build_setting = config.string_list(flag = True, repeatable = True),
)
