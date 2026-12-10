# Copyright 2020 Google
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""
Rust Analyzer Bazel rules.

rust_analyzer will generate a rust-project.json file for the
given targets. This file can be consumed by rust-analyzer as an alternative
to Cargo.toml files.
"""

load("//rust/platform:triple_mappings.bzl", "system_to_dylib_ext")
load("//rust/private:common.bzl", "rust_common")
load("//rust/private:providers.bzl", "RustAnalyzerGroupInfo", "RustAnalyzerInfo")
load("//rust/private:rustc.bzl", "BuildInfo")
load(
    "//rust/private:utils.bzl",
    "concat",
    "dedent",
    "deduplicate",
    "find_toolchain",
)

def write_rust_analyzer_spec_file(ctx, attrs, owner, base_info):
    """Write a rust-analyzer spec info file.

    Args:
        ctx (ctx): The current rule's context object.
        attrs (dict): A mapping of attributes.
        owner (Label): The label of the owner of the spec info.
        base_info (RustAnalyzerInfo): The data the resulting RustAnalyzerInfo is based on.

    Returns:
        RustAnalyzerInfo: Info with the embedded spec file.
    """
    crate_spec = ctx.actions.declare_file("{}.rust_analyzer_crate_spec.json".format(owner.name))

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

def _accumulate_rust_analyzer_info(dep_infos_to_accumulate, label_index_to_accumulate, dep):
    if dep == None:
        return
    if RustAnalyzerInfo in dep:
        label_index_to_accumulate[dep.label] = dep[RustAnalyzerInfo]
        dep_infos_to_accumulate.append(dep[RustAnalyzerInfo])
    if RustAnalyzerGroupInfo in dep:
        for expanded_dep in dep[RustAnalyzerGroupInfo].deps:
            label_index_to_accumulate[expanded_dep.crate.owner] = expanded_dep
            dep_infos_to_accumulate.append(expanded_dep)

def _accumulate_rust_analyzer_infos(dep_infos_to_accumulate, label_index_to_accumulate, deps_attr):
    for dep in deps_attr:
        _accumulate_rust_analyzer_info(dep_infos_to_accumulate, label_index_to_accumulate, dep)

def _rust_analyzer_aspect_impl(target, ctx):
    if (rust_common.crate_info not in target and
        rust_common.test_crate_info not in target and
        rust_common.crate_group_info not in target):
        return []

    if RustAnalyzerInfo in target or RustAnalyzerGroupInfo in target:
        return []

    toolchain = find_toolchain(ctx)

    # Always add `test` & `debug_assertions`. See rust-analyzer source code:
    # https://github.com/rust-analyzer/rust-analyzer/blob/2021-11-15/crates/project_model/src/workspace.rs#L529-L531
    cfgs = ["test", "debug_assertions"]
    if hasattr(ctx.rule.attr, "crate_features"):
        cfgs += ['feature="{}"'.format(f) for f in ctx.rule.attr.crate_features]
    if hasattr(ctx.rule.attr, "rustc_flags"):
        cfgs += [f[6:] for f in ctx.rule.attr.rustc_flags if f.startswith("--cfg ") or f.startswith("--cfg=")]

    build_info = None
    dep_infos = []
    labels_to_rais = {}

    for dep in getattr(ctx.rule.attr, "deps", []):
        # Save BuildInfo if we find any (for build script output)
        if BuildInfo in dep:
            build_info = dep[BuildInfo]

    _accumulate_rust_analyzer_infos(dep_infos, labels_to_rais, getattr(ctx.rule.attr, "deps", []))
    _accumulate_rust_analyzer_infos(dep_infos, labels_to_rais, getattr(ctx.rule.attr, "proc_macro_deps", []))

    # For `rust_test(crate = X)` we add X to dep_infos. Since X has the same
    # crate_id as us (same root_module), the dep-list filter in
    # `_create_single_crate` later drops it as a self-reference, and
    # `consolidate_crate_specs` merges X's spec with ours. End result: one
    # rust-analyzer crate with the union of deps and the test target's
    # build label.
    _accumulate_rust_analyzer_info(dep_infos, labels_to_rais, getattr(ctx.rule.attr, "crate", None))
    _accumulate_rust_analyzer_info(dep_infos, labels_to_rais, getattr(ctx.rule.attr, "actual", None))

    if rust_common.crate_group_info in target:
        return [RustAnalyzerGroupInfo(deps = dep_infos)]
    elif rust_common.crate_info in target:
        crate_info = target[rust_common.crate_info]
    elif rust_common.test_crate_info in target:
        crate_info = target[rust_common.test_crate_info].crate
    else:
        fail("Unexpected target type: {}".format(target))

    aliases = {}
    for aliased_target, aliased_name in getattr(ctx.rule.attr, "aliases", {}).items():
        if aliased_target.label in labels_to_rais:
            aliases[labels_to_rais[aliased_target.label]] = aliased_name

    proc_macro_dylib = find_proc_macro_dylib(toolchain, target)
    proc_macro_dylibs = [proc_macro_dylib] if proc_macro_dylib else None
    build_info_out_dirs = [build_info.out_dir] if build_info != None and build_info.out_dir != None else None

    rust_generated_srcs = []
    for attr in ["srcs", "deps", "proc_macro_deps"]:
        for dep in getattr(ctx.rule.attr, attr, []):
            if OutputGroupInfo in dep and hasattr(dep[OutputGroupInfo], "rust_generated_srcs"):
                rust_generated_srcs.append(dep[OutputGroupInfo].rust_generated_srcs)

    # The crate spec can point rust-analyzer at the crate's own generated sources, or
    # at the bazel-out copies rules_rust makes of its other sources when it mixes the
    # two (see `transform_sources`), so build those too.
    rust_generated_srcs.append(depset([src for src in crate_info.srcs.to_list() if not src.is_source]))

    rust_analyzer_info = write_rust_analyzer_spec_file(ctx, ctx.rule.attr, ctx.label, RustAnalyzerInfo(
        aliases = aliases,
        crate = crate_info,
        cfgs = cfgs,
        env = crate_info.rustc_env,
        deps = dep_infos,
        crate_specs = depset(transitive = [dep.crate_specs for dep in dep_infos]),
        proc_macro_dylibs = depset(direct = proc_macro_dylibs, transitive = [dep.proc_macro_dylibs for dep in dep_infos]),
        build_info_out_dirs = depset(direct = build_info_out_dirs, transitive = [dep.build_info_out_dirs for dep in dep_infos]),
        proc_macro_dylib = proc_macro_dylib,
        build_info = build_info,
    ))

    return [
        rust_analyzer_info,
        OutputGroupInfo(
            rust_analyzer_crate_spec = rust_analyzer_info.crate_specs,
            rust_analyzer_proc_macro_dylib = rust_analyzer_info.proc_macro_dylibs,
            rust_analyzer_src = rust_analyzer_info.build_info_out_dirs,
            rust_generated_srcs = depset(transitive = rust_generated_srcs),
        ),
    ]

def find_proc_macro_dylib(toolchain, target):
    """Find the proc_macro_dylib of target. Returns None if target crate is not type proc-macro.

    Args:
        toolchain: The current rust toolchain.
        target: The current target.
    Returns:
        (File): The path to the proc macro dylib, or None if this crate is not a proc-macro.
    """
    if rust_common.crate_info in target:
        crate_info = target[rust_common.crate_info]
    elif rust_common.test_crate_info in target:
        crate_info = target[rust_common.test_crate_info].crate
    else:
        return None

    if crate_info.type != "proc-macro":
        return None

    # Use the exec ext: rust-analyzer (host) is what loads the dylib.
    dylib_ext = system_to_dylib_ext(toolchain.exec_triple.system)
    for action in target.actions:
        for output in action.outputs.to_list():
            if output.extension == dylib_ext[1:]:
                return output

    return None

rust_analyzer_aspect = aspect(
    attr_aspects = ["srcs", "deps", "proc_macro_deps", "crate", "actual", "proto"],
    implementation = _rust_analyzer_aspect_impl,
    toolchains = [str(Label("//rust:toolchain_type"))],
    doc = "Annotates rust rules with RustAnalyzerInfo later used to build a rust-project.json",
)

# Paths in the generated JSON file begin with one of these placeholders.
# The `rust-analyzer` driver will replace them with absolute paths.
_WORKSPACE_TEMPLATE = "__WORKSPACE__/"
_EXEC_ROOT_TEMPLATE = "__EXEC_ROOT__/"
_OUTPUT_BASE_TEMPLATE = "__OUTPUT_BASE__/"

def _crate_id(crate_info):
    """Returns a unique stable identifier for a crate.

    Keyed on the crate's root module path so that `rust_library(name = "lib")`
    and `rust_test(name = "lib_test", crate = ":lib")` — which share a root
    module — produce specs with the SAME crate_id. `consolidate_crate_specs`
    then merges them into one rust-analyzer crate with the union of deps and
    the test target's `build.label` (so TestOne runnables work). Without that
    merge, rust-analyzer ends up with two crates pointing at the same source
    file, which its IDE-side runnable detection doesn't handle well — test
    codelens silently vanishes.

    Returns:
        (string): This crate's unique stable id.
    """
    return "ID-" + crate_info.root.path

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
    crate_id = _crate_id(info.crate)
    crate["crate_id"] = crate_id
    crate["display_name"] = crate_name
    crate["edition"] = info.crate.edition
    crate["env"] = {}
    crate["crate_type"] = info.crate.type
    crate["is_test"] = info.crate.is_test

    # Switch on external/ to determine if crates are in the workspace or remote.
    # TODO: Some folks may want to override this for vendored dependencies.
    is_external = info.crate.root.path.startswith("external/")
    is_generated = not info.crate.root.is_source
    path_prefix = _EXEC_ROOT_TEMPLATE if is_external or is_generated else _WORKSPACE_TEMPLATE
    crate["is_workspace_member"] = not is_external
    crate["root_module"] = path_prefix + info.crate.root.path
    crate["source"] = {"exclude_dirs": [], "include_dirs": []}

    # We're only interested in the build info for local crates as these are the
    # only ones for which we want build file watching and code lens runnables support.
    if not is_external:
        crate["build"] = {
            "build_file": _WORKSPACE_TEMPLATE + ctx.build_file_path,
            # Emit canonical `//pkg:name` form. Bazel's BEP reports action
            # labels in this form, and the flycheck wrapper matches spec
            # labels against BEP labels to find each action's stderr for
            # diagnostics. Without the leading `//`, the match silently
            # fails and the wrapper emits no diagnostics for the crate.
            "label": "//" + ctx.label.package + ":" + ctx.label.name,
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
                crate["root_module"] = _WORKSPACE_TEMPLATE + src_map[info.crate.root.short_path].path
            crate["source"]["include_dirs"].extend([
                _WORKSPACE_TEMPLATE + src_map[info.crate.root.short_path].dirname,
                path_prefix + info.crate.root.dirname,
            ])

    if info.build_info != None and info.build_info.out_dir != None:
        out_dir_path = info.build_info.out_dir.path
        crate["env"].update({"OUT_DIR": _EXEC_ROOT_TEMPLATE + out_dir_path})

        # We have to tell rust-analyzer about our out_dir since it's not under the crate root.
        crate["source"]["include_dirs"].extend([
            path_prefix + info.crate.root.dirname,
            _EXEC_ROOT_TEMPLATE + out_dir_path,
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
    crate["deps"] = [_crate_id(dep.crate) for dep in info.deps if _crate_id(dep.crate) != crate_id]
    crate["aliases"] = {_crate_id(alias_target.crate): alias_name for alias_target, alias_name in info.aliases.items()}
    crate["cfg"] = info.cfgs
    toolchain = find_toolchain(ctx)
    crate["target"] = (_EXEC_ROOT_TEMPLATE + toolchain.target_json.path) if toolchain.target_json else toolchain.target_flag_value
    if info.proc_macro_dylib != None:
        crate["proc_macro_dylib_path"] = _EXEC_ROOT_TEMPLATE + info.proc_macro_dylib.path
    return crate

def _rlocationpath(file, workspace_name):
    if file.short_path.startswith("../"):
        return file.short_path[len("../"):]

    return "{}/{}".format(workspace_name, file.short_path)

def _rust_analyzer_toolchain_impl(ctx):
    make_vars = {
        "RUST_ANALYZER": ctx.file.rust_analyzer.path,
        "RUST_ANALYZER_RLOCATIONPATH": _rlocationpath(ctx.file.rust_analyzer, ctx.workspace_name),
    }
    if ctx.file.proc_macro_srv:
        make_vars["RUST_ANALYZER_PROC_MACRO_SRV"] = ctx.file.proc_macro_srv.path
        make_vars["RUST_ANALYZER_PROC_MACRO_SRV_RLOCATIONPATH"] = _rlocationpath(
            ctx.file.proc_macro_srv,
            ctx.workspace_name,
        )
    make_variable_info = platform_common.TemplateVariableInfo(make_vars)

    toolchain = platform_common.ToolchainInfo(
        proc_macro_srv = ctx.executable.proc_macro_srv,
        rust_analyzer = ctx.executable.rust_analyzer,
        rustc = ctx.executable.rustc,
        rustc_srcs = ctx.attr.rustc_srcs,
        rustc_srcs_path = ctx.attr.rustc_srcs_path,
        version = ctx.attr.version,
        make_variables = make_variable_info,
    )

    return [
        make_variable_info,
        toolchain,
    ]

rust_analyzer_toolchain = rule(
    implementation = _rust_analyzer_toolchain_impl,
    doc = "A toolchain for [rust-analyzer](https://rust-analyzer.github.io/).",
    attrs = {
        "proc_macro_srv": attr.label(
            doc = "The path to a `rust_analyzer_proc_macro_srv` binary.",
            cfg = "exec",
            executable = True,
            allow_single_file = True,
        ),
        "rust_analyzer": attr.label(
            doc = "The path to a `rust-analyzer` binary.",
            cfg = "exec",
            executable = True,
            allow_single_file = True,
        ),
        "rustc": attr.label(
            doc = "The path to a `rustc` binary.",
            cfg = "exec",
            executable = True,
            allow_single_file = True,
            mandatory = True,
        ),
        "rustc_srcs": attr.label(
            doc = "The source code of rustc.",
            mandatory = True,
        ),
        "rustc_srcs_path": attr.string(
            doc = "The direct path to rustc srcs relative to rustc_srcs package root.",
            default = "library",
        ),
        "version": attr.string(
            doc = (
                "The rust-analyzer version (e.g. `1.96.0`). Optional. " +
                "When set, consumers (e.g. the discover binary) can gate " +
                "newer rust-analyzer features that older versions reject. " +
                "Left empty for user-supplied toolchains where the version " +
                "isn't known statically; consumers should treat the empty " +
                "value as 'assume oldest supported'."
            ),
            default = "",
        ),
    },
)

def _rust_analyzer_toolchain_alias_impl(ctx):
    toolchain = ctx.toolchains[str(Label("@rules_rust//rust/rust_analyzer:toolchain_type"))]
    if not toolchain:
        if ctx.attr.mandatory:
            fail("{}: no `rust_analyzer_toolchain` is registered for the current platform".format(ctx.label))
        return []

    files = []
    if toolchain.rust_analyzer:
        files.append(toolchain.rust_analyzer)
    if toolchain.proc_macro_srv:
        files.append(toolchain.proc_macro_srv)
    if toolchain.rustc:
        files.append(toolchain.rustc)

    return [
        toolchain,
        toolchain.make_variables,
        DefaultInfo(
            files = depset(files),
        ),
    ]

rust_analyzer_toolchain_alias = rule(
    doc = """\
A target standing in for the `rust_analyzer_toolchain` resolved for the current platform.

The alias forwards the toolchain's providers, its Make variables and the
`rust-analyzer`, proc-macro server and `rustc` binaries it carries.
`@rules_rust//rust/toolchain:current_rust_analyzer_toolchain` is the alias
`rules_rust` declares.
""",
    implementation = _rust_analyzer_toolchain_alias_impl,
    attrs = {
        "mandatory": attr.bool(
            doc = "Whether to fail when no toolchain is registered. When `False`, the target provides nothing instead.",
            default = True,
        ),
    },
    toolchains = [
        config_common.toolchain_type(str(Label("@rules_rust//rust/rust_analyzer:toolchain_type")), mandatory = False),
    ],
)

def _rust_analyzer_detect_sysroot_impl(ctx):
    rust_analyzer_toolchain = ctx.toolchains[Label("@rules_rust//rust/rust_analyzer:toolchain_type")]

    if not rust_analyzer_toolchain.rustc_srcs:
        fail(
            "Current Rust-Analyzer toolchain doesn't contain rustc sources in `rustc_srcs` attribute.",
            "These are needed by rust-analyzer.",
        )

    rustc_srcs = rust_analyzer_toolchain.rustc_srcs
    sysroot_src = rustc_srcs.label.package + "/" + rust_analyzer_toolchain.rustc_srcs_path

    if rustc_srcs.label.workspace_root:
        sysroot_src = _OUTPUT_BASE_TEMPLATE + rustc_srcs.label.workspace_root + "/" + sysroot_src
    else:
        sysroot_src = _WORKSPACE_TEMPLATE + sysroot_src

    rustc = rust_analyzer_toolchain.rustc
    sysroot_dir, _, bin_dir = rustc.dirname.rpartition("/")
    if bin_dir != "bin":
        fail("The rustc path is expected to be relative to the sysroot as `bin/rustc`. Instead got: {}".format(
            rustc.path,
        ))

    sysroot = _OUTPUT_BASE_TEMPLATE + sysroot_dir

    toolchain_info = {
        "sysroot": sysroot,
        "sysroot_src": sysroot_src,
        # Empty string when the toolchain doesn't declare a version
        # (user-supplied rust_analyzer_toolchain that omits the attr).
        # The Rust-side consumer treats empty as "assume oldest" so
        # forward-compatible features stay off in that case.
        "version": rust_analyzer_toolchain.version,
    }

    output = ctx.actions.declare_file(ctx.label.name + ".rust_analyzer_toolchain.json")
    ctx.actions.write(
        output = output,
        content = json.encode_indent(toolchain_info, indent = " " * 4),
    )

    return [DefaultInfo(files = depset([output]))]

rust_analyzer_detect_sysroot = rule(
    implementation = _rust_analyzer_detect_sysroot_impl,
    toolchains = [
        "@rules_rust//rust:toolchain_type",
        "@rules_rust//rust/rust_analyzer:toolchain_type",
    ],
    doc = dedent("""\
        Detect the sysroot and store in a file for use by the gen_rust_project tool.
    """),
)
