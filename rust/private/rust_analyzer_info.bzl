"""The description of a crate for rust-analyzer.

Every rule which compiles a crate provides a `RustAnalyzerInfo` carrying the
crate's entry for `rust-project.json`, so the project generator reads the
crate graph out of the analysis phase (`bazel cquery`) without building
anything. Only the artifacts rust-analyzer loads at runtime, the proc-macro
dylibs and the build script outputs, need a build, and `rust_analyzer_aspect`
collects those into output groups.
"""

load("//rust/private:providers.bzl", "RustAnalyzerInfo")
load("//rust/private:utils.bzl", "concat", "deduplicate")

# Paths in a crate's description begin with one of these placeholders. The
# project generator replaces them with the absolute paths of the Bazel
# server it ran against.
WORKSPACE_TEMPLATE = "__WORKSPACE__/"
EXEC_ROOT_TEMPLATE = "__EXEC_ROOT__/"
OUTPUT_BASE_TEMPLATE = "__OUTPUT_BASE__/"

def crate_target(toolchain):
    """The target a `rust_toolchain` compiles for, as it appears in a crate id.

    Args:
        toolchain (ToolchainInfo): A `rust_toolchain`.

    Returns:
        str: The target triple, or the name of the target json file.
    """
    if toolchain.target_json:
        return toolchain.target_json.basename
    return toolchain.target_flag_value

def crate_id(crate_info, target):
    """Returns a unique stable identifier for a crate.

    Keyed on the crate's root module path and the target it is compiled for.
    `rust_library(name = "lib")` and `rust_test(name = "lib_test", crate = ":lib")`
    share a root module and a target, so they produce entries with the SAME
    crate_id and the generator merges them into one rust-analyzer crate with
    the union of deps and the test target's `build.label` (so TestOne
    runnables work). Without that merge, rust-analyzer ends up with two
    crates pointing at the same source file, which its IDE-side runnable
    detection doesn't handle well — test codelens silently vanishes.

    The same source built for two targets, as a crate behind
    `rust_wasm_bindgen`'s transition and on the host, is two crates with
    different `cfg`s and dependencies, so the target keeps them apart: each
    becomes a rust-analyzer crate of its own with its own `target`, instead
    of one crate with the union of their cfgs and whichever target came first.

    Args:
        crate_info (CrateInfo): The crate.
        target (str): The target the crate is compiled for, see `crate_target`.

    Returns:
        (string): This crate's unique stable id.
    """
    return "ID-{}-{}".format(target, crate_info.root.path)

def crate_cfgs(attr):
    """The `cfg`s a rule's attributes set for rust-analyzer.

    Args:
        attr (struct): The attributes of a rule compiling a crate.

    Returns:
        list[str]: `test` and `debug_assertions`, the `crate_features` and the
            `--cfg` flags of `rustc_flags`.
    """

    # Always add `test` & `debug_assertions`. See rust-analyzer source code:
    # https://github.com/rust-analyzer/rust-analyzer/blob/2021-11-15/crates/project_model/src/workspace.rs#L529-L531
    cfgs = ["test", "debug_assertions"]
    cfgs += ['feature="{}"'.format(f) for f in getattr(attr, "crate_features", [])]
    cfgs += [f[6:] for f in getattr(attr, "rustc_flags", []) if f.startswith("--cfg ") or f.startswith("--cfg=")]
    return cfgs

def _create_single_crate(ctx, attr, srcs, toolchain, crate_info, target, cfgs, dep_info, build_info, proc_macro_dylib):
    """A crate's entry for `rust-project.json`, with placeholders for the roots.

    Args:
        ctx (ctx): The rule or aspect context.
        attr (struct): The attributes of the rule compiling the crate.
        srcs (list[File]): The files of the rule's `srcs`.
        toolchain (ToolchainInfo): The `rust_toolchain` compiling it.
        crate_info (CrateInfo): The crate.
        target (str): See `crate_target`.
        cfgs (list[str]): See `crate_cfgs`.
        dep_info (DepInfo): The crate's dependencies as the compile action has them, or `None`.
        build_info (BuildInfo): The build script output the crate uses, or `None`.
        proc_macro_dylib (File): The dylib of a proc-macro crate, or `None`.

    Returns:
        dict: The entry, as the generator's `CrateSpec` reads it.
    """
    own_id = crate_id(crate_info, target)
    crate = dict()
    crate["crate_id"] = own_id
    crate["display_name"] = crate_info.name
    crate["edition"] = crate_info.edition
    crate["env"] = {}
    crate["crate_type"] = crate_info.type
    crate["is_test"] = crate_info.is_test

    # Switch on external/ to determine if crates are in the workspace or remote.
    # A root module generated for a target of another repository is under
    # `bazel-out`, so the label is asked as well.
    # TODO: Some folks may want to override this for vendored dependencies.
    is_external = crate_info.root.path.startswith("external/") or bool(ctx.label.workspace_name)
    is_generated = not crate_info.root.is_source
    path_prefix = EXEC_ROOT_TEMPLATE if is_external or is_generated else WORKSPACE_TEMPLATE
    crate["is_workspace_member"] = not is_external
    crate["root_module"] = path_prefix + crate_info.root.path
    crate["source"] = {"exclude_dirs": [], "include_dirs": []}

    # We're only interested in the build info for local crates as these are the
    # only ones for which we want build file watching and code lens runnables support.
    if not is_external:
        crate["build"] = {
            # Emit canonical `//pkg:name` form. Bazel's BEP reports action
            # labels in this form, and the flycheck wrapper matches spec
            # labels against BEP labels to find each action's stderr for
            # diagnostics. Without the leading `//`, the match silently
            # fails and the wrapper emits no diagnostics for the crate.
            "label": "//" + ctx.label.package + ":" + ctx.label.name,
            # `ctx.build_file_path` is unavailable with
            # `--incompatible_stop_exporting_build_file_path`, and analysis
            # cannot tell whether the package uses `BUILD.bazel` or `BUILD`,
            # so the generator resolves the BUILD file in this directory.
            "package_dir": WORKSPACE_TEMPLATE + ctx.label.package,
        }

    if is_generated:
        src_map = {src.short_path: src for src in srcs if src.is_source}

        # Only re-anchor into the workspace when every sibling src lives there too.
        has_generated_srcs = any([
            not src.is_source
            for src in srcs
            if src.short_path != crate_info.root.short_path
        ])
        if crate_info.root.short_path in src_map:
            if not has_generated_srcs:
                crate["root_module"] = WORKSPACE_TEMPLATE + src_map[crate_info.root.short_path].path
            crate["source"]["include_dirs"].extend([
                WORKSPACE_TEMPLATE + src_map[crate_info.root.short_path].dirname,
                path_prefix + crate_info.root.dirname,
            ])

    if build_info != None and build_info.out_dir != None:
        out_dir_path = build_info.out_dir.path
        crate["env"].update({"OUT_DIR": EXEC_ROOT_TEMPLATE + out_dir_path})

        # We have to tell rust-analyzer about our out_dir since it's not under the crate root.
        crate["source"]["include_dirs"].extend([
            path_prefix + crate_info.root.dirname,
            EXEC_ROOT_TEMPLATE + out_dir_path,
        ])

    # TODO: The only imagined use case is an env var holding a filename in the workspace passed to a
    # macro like include_bytes!. Other use cases might exist that require more complex logic.
    expand_targets = deduplicate(concat([
        [t for t in getattr(attr, name, []) if type(t) == "Target"]
        for name in ["data", "compile_data"]
    ]))
    crate["env"].update({k: ctx.expand_location(v, expand_targets) for k, v in crate_info.rustc_env.items()})

    # rustc is given the package in the execution root. rust-analyzer reads
    # the workspace, so `include_str!(concat!(env!("CARGO_MANIFEST_DIR"), ..))`
    # only resolves there.
    if not is_external:
        crate["env"]["CARGO_MANIFEST_DIR"] = (WORKSPACE_TEMPLATE + ctx.label.package).rstrip("/")

    # The dependencies are the crates the compile action is given, under
    # the names it is given them by: the truth for any rule, whatever its
    # attributes are called. A dependency is compiled for the target of
    # this crate, except for a proc-macro, which is compiled for the
    # execution platform.
    #
    # A `rust_test` of a library's `crate` shares its root module, and so
    # its id (see `crate_id`); a crate is never its own dependency.
    deps = {}
    aliases = {}
    for aliasable in (dep_info.direct_crates.to_list() if dep_info else []):
        dep_crate = aliasable.dep
        dep_id = crate_id(dep_crate, toolchain.exec_triple.str if dep_crate.type == "proc-macro" else target)
        if dep_id == own_id:
            continue
        deps[dep_id] = True
        if aliasable.name != dep_crate.name:
            aliases[dep_id] = aliasable.name
    crate["deps"] = deps.keys()
    crate["aliases"] = aliases
    crate["cfg"] = cfgs
    crate["target"] = (EXEC_ROOT_TEMPLATE + toolchain.target_json.path) if toolchain.target_json else toolchain.target_flag_value
    if proc_macro_dylib != None:
        crate["proc_macro_dylib_path"] = EXEC_ROOT_TEMPLATE + proc_macro_dylib.path
    return crate

def rust_analyzer_info(
        *,
        ctx,
        attr,
        toolchain,
        crate_info,
        dep_info = None,
        build_info = None,
        cfgs = None,
        proc_macro_dylib = None,
        srcs = None):
    """Describe a crate for rust-analyzer.

    Args:
        ctx (ctx): The rule or aspect context compiling the crate.
        attr (struct): The attributes of the rule compiling the crate.
        toolchain (ToolchainInfo): The `rust_toolchain` compiling it.
        crate_info (CrateInfo): The crate.
        dep_info (DepInfo, optional): The crate's dependencies, as `collect_deps`
            returns them for the compile action. Its `direct_crates` are the
            crate's dependencies in `rust-project.json`, under the names the
            compile action is given them by.
        build_info (BuildInfo, optional): The build script output the crate uses.
        cfgs (list[str], optional): The crate's `cfg`s, see `crate_cfgs`. Read
            from `attr` when unset.
        proc_macro_dylib (File, optional): The dylib of a proc-macro crate.
            `crate_info.output` of a `proc-macro` crate when unset.
        srcs (list[File], optional): The files of the rule's `srcs`, generated
            ones included, to tell a crate root among generated sources from one
            copied beside them. `ctx.files.srcs` when unset; an aspect passes
            `ctx.rule.files.srcs`.

    Returns:
        RustAnalyzerInfo: The description, with the crate's `rust-project.json`
            entry in `spec`.
    """
    if cfgs == None:
        cfgs = crate_cfgs(attr)
    if proc_macro_dylib == None and crate_info.type == "proc-macro":
        proc_macro_dylib = crate_info.output

    if srcs == None:
        srcs = getattr(ctx.files, "srcs", [])

    target = crate_target(toolchain)
    spec = _create_single_crate(ctx, attr, srcs, toolchain, crate_info, target, cfgs, dep_info, build_info, proc_macro_dylib)

    return RustAnalyzerInfo(
        aliases = spec["aliases"],
        build_info = build_info,
        cfgs = cfgs,
        crate = crate_info,
        crate_id = spec["crate_id"],
        env = crate_info.rustc_env,
        proc_macro_dylib = proc_macro_dylib,
        spec = spec,
        target = target,
    )
