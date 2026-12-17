"""The description of a crate for rust-analyzer."""

load("//rust/private:providers.bzl", "RustAnalyzerInfo")
load("//rust/private:utils.bzl", "concat", "deduplicate", "find_toolchain")

# Paths in the generated JSON file begin with one of these placeholders.
# The `rust-analyzer` driver will replace them with absolute paths.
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
    share a root module and a target, so they produce specs with the SAME
    crate_id and `consolidate_crate_specs` merges them into one rust-analyzer
    crate with the union of deps and the test target's `build.label` (so
    TestOne runnables work). Without that merge, rust-analyzer ends up with
    two crates pointing at the same source file, which its IDE-side runnable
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

def _create_single_crate(ctx, attrs, info):
    """Creates a crate in the rust-project.json format.

    Args:
        ctx (ctx): The rule context.
        attrs (dict): A mapping of attributes.
        info (RustAnalyzerInfo): RustAnalyzerInfo for the current crate.

    Returns:
        (dict) The crate rust-project.json representation
    """
    crate_name = info.crate.name
    crate = dict()
    own_id = crate_id(info.crate, info.target)
    crate["crate_id"] = own_id
    crate["display_name"] = crate_name
    crate["edition"] = info.crate.edition
    crate["env"] = {}
    crate["crate_type"] = info.crate.type
    crate["is_test"] = info.crate.is_test

    # Switch on external/ to determine if crates are in the workspace or remote.
    # TODO: Some folks may want to override this for vendored dependencies.
    is_external = info.crate.root.path.startswith("external/")
    is_generated = not info.crate.root.is_source
    path_prefix = EXEC_ROOT_TEMPLATE if is_external or is_generated else WORKSPACE_TEMPLATE
    crate["is_workspace_member"] = not is_external
    crate["root_module"] = path_prefix + info.crate.root.path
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
        srcs = getattr(ctx.rule.files, "srcs", [])
        src_map = {src.short_path: src for src in srcs if src.is_source}

        # Only re-anchor into the workspace when every sibling src lives there too.
        has_generated_srcs = any([
            not src.is_source
            for src in srcs
            if src.short_path != info.crate.root.short_path
        ])
        if info.crate.root.short_path in src_map:
            if not has_generated_srcs:
                crate["root_module"] = WORKSPACE_TEMPLATE + src_map[info.crate.root.short_path].path
            crate["source"]["include_dirs"].extend([
                WORKSPACE_TEMPLATE + src_map[info.crate.root.short_path].dirname,
                path_prefix + info.crate.root.dirname,
            ])

    if info.build_info != None and info.build_info.out_dir != None:
        out_dir_path = info.build_info.out_dir.path
        crate["env"].update({"OUT_DIR": EXEC_ROOT_TEMPLATE + out_dir_path})

        # We have to tell rust-analyzer about our out_dir since it's not under the crate root.
        crate["source"]["include_dirs"].extend([
            path_prefix + info.crate.root.dirname,
            EXEC_ROOT_TEMPLATE + out_dir_path,
        ])

    # TODO: The only imagined use case is an env var holding a filename in the workspace passed to a
    # macro like include_bytes!. Other use cases might exist that require more complex logic.
    expand_targets = deduplicate(concat([getattr(attrs, attr, []) for attr in ["data", "compile_data"]]))

    crate["env"].update({k: ctx.expand_location(v, expand_targets) for k, v in info.env.items()})

    # Omit when a crate appears to depend on itself (e.g. foo_test crates).
    # It can happen a single source file is present in multiple crates - there can
    # be a `rust_library` with a `lib.rs` file, and a `rust_test` for the `test`
    # module in that file. Tests can declare more dependencies than what library
    # had. Therefore we had to collect all RustAnalyzerInfos for a given crate
    # and take deps from all of them.

    # There's one exception - if the dependency is the same crate name as the
    # the crate being processed, we don't add it as a dependency to itself. This is
    # common and expected - `rust_test.crate` pointing to the `rust_library`.
    #
    # A dependency is compiled for the target of this crate, except for the
    # proc-macro dependencies, which are compiled in the exec configuration
    # and carry that target in their info.
    dep_ids = [crate_id(dep.crate, dep.target or info.target) for dep in info.deps]
    crate["deps"] = [dep_id for dep_id in dep_ids if dep_id != own_id]
    crate["aliases"] = info.aliases
    crate["cfg"] = info.cfgs
    toolchain = find_toolchain(ctx)
    crate["target"] = (EXEC_ROOT_TEMPLATE + toolchain.target_json.path) if toolchain.target_json else toolchain.target_flag_value
    if info.proc_macro_dylib != None:
        crate["proc_macro_dylib_path"] = EXEC_ROOT_TEMPLATE + info.proc_macro_dylib.path
    return crate

def write_rust_analyzer_spec_file(ctx, attrs, owner, base_info):
    """Write a rust-analyzer spec info file.

    Args:
        ctx (ctx): The current rule's context object.
        attrs (dict): A mapping of attributes.
        owner (Label): The label of the owner of the spec info.
        base_info (RustAnalyzerInfo): The data the resulting RustAnalyzerInfo is based on.
            Its `target` may be unset, in which case it is taken from the
            `rust_toolchain` resolved for `ctx`.

    Returns:
        RustAnalyzerInfo: Info with the embedded spec file.
    """
    crate_spec = ctx.actions.declare_file("{}.rust_analyzer_crate_spec.json".format(owner.name))

    target = getattr(base_info, "target", None)
    if not target:
        toolchain = find_toolchain(ctx)
        if not toolchain:
            fail("{}: a rust-analyzer crate spec needs the target it is compiled for, but the `RustAnalyzerInfo` sets no `target` and no `rust_toolchain` is resolved".format(owner))
        target = crate_target(toolchain)

    # Recreate the provider with the spec file embedded in it.
    rust_analyzer_info = RustAnalyzerInfo(
        aliases = base_info.aliases,
        crate = base_info.crate,
        cfgs = base_info.cfgs,
        env = base_info.env,
        deps = base_info.deps,
        crate_specs = depset(direct = [crate_spec], transitive = [base_info.crate_specs]),
        proc_macro_dylibs = depset(transitive = [base_info.proc_macro_dylibs]),
        build_info_out_dirs = depset(transitive = [base_info.build_info_out_dirs]),
        proc_macro_dylib = base_info.proc_macro_dylib,
        build_info = base_info.build_info,
        target = target,
    )

    ctx.actions.write(
        output = crate_spec,
        content = json.encode_indent(
            _create_single_crate(
                ctx,
                attrs,
                rust_analyzer_info,
            ),
            indent = " " * 4,
        ),
    )

    return rust_analyzer_info
