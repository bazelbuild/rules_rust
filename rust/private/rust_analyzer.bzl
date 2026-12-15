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
    "//rust/private:sysroot.bzl",
    "companion_rust_toolchain",
    "companion_rust_toolchain_attrs",
    "derive_sysroot",
    "symlink_sysroot_bin",
)
load(
    "//rust/private:utils.bzl",
    "concat",
    "dedent",
    "deduplicate",
    "find_toolchain",
    "rlocationpath",
)

# Paths in the generated JSON file begin with one of these placeholders.
# The `rust-analyzer` driver will replace them with absolute paths.
_WORKSPACE_TEMPLATE = "__WORKSPACE__/"
_EXEC_ROOT_TEMPLATE = "__EXEC_ROOT__/"
_OUTPUT_BASE_TEMPLATE = "__OUTPUT_BASE__/"

def _crate_target(toolchain):
    """The target a `rust_toolchain` compiles for, as it appears in a crate id.

    Args:
        toolchain (ToolchainInfo): A `rust_toolchain`.

    Returns:
        str: The target triple, or the name of the target json file.
    """
    if toolchain.target_json:
        return toolchain.target_json.basename
    return toolchain.target_flag_value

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
        target = _crate_target(toolchain)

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

# The output groups of `rust_analyzer_aspect`.
_OUTPUT_GROUPS = [
    "rust_analyzer_crate_spec",
    "rust_analyzer_proc_macro_dylib",
    "rust_analyzer_src",
    "rust_generated_srcs",
]

def _forwarded(ctx, group):
    """The output group `group` of the targets this target's attributes name.

    The aspect collects them from every attribute, so a rule which builds a
    crate in another configuration only has to attach the aspect to the
    attribute naming the crate for the artifacts of that crate to be built
    through it. It forwards nothing itself.
    """
    groups = []
    for name in dir(ctx.rule.attr):
        value = getattr(ctx.rule.attr, name)
        for dep in value if type(value) == "list" else [value]:
            if type(dep) == "Target" and OutputGroupInfo in dep and hasattr(dep[OutputGroupInfo], group):
                groups.append(getattr(dep[OutputGroupInfo], group))
    return groups

def _new_output_groups(target, groups):
    """`groups` without the ones `target` provides itself.

    A rule can provide `rust_generated_srcs` for the sources it generates. Bazel 7
    fails with "Output group ... provided twice" when an aspect provides a group
    of its target, and what the target provides is what its dependents collect.
    """
    if OutputGroupInfo in target:
        groups = {
            name: files
            for name, files in groups.items()
            if not hasattr(target[OutputGroupInfo], name)
        }
    return OutputGroupInfo(**groups)

def _output_groups(target, ctx, infos):
    """The output groups of `target`, whose crates are `infos`."""

    # The crate spec can point rust-analyzer at the crate's own generated sources, or
    # at the bazel-out copies rules_rust makes of its other sources when it mixes the
    # two (see `transform_sources`), so build those too.
    own_generated_srcs = [src for info in infos for src in info.crate.srcs.to_list() if not src.is_source]
    return _new_output_groups(target, dict(
        rust_analyzer_crate_spec = depset(transitive = [info.crate_specs for info in infos]),
        rust_analyzer_proc_macro_dylib = depset(transitive = [info.proc_macro_dylibs for info in infos]),
        rust_analyzer_src = depset(transitive = [info.build_info_out_dirs for info in infos]),
        rust_generated_srcs = depset(own_generated_srcs, transitive = _forwarded(ctx, "rust_generated_srcs")),
    ))

def _rust_analyzer_aspect_impl(target, ctx):
    # A target which describes its crates itself, as the prost aspect's do.
    if RustAnalyzerInfo in target:
        return [_output_groups(target, ctx, [target[RustAnalyzerInfo]])]
    if RustAnalyzerGroupInfo in target:
        return [_output_groups(target, ctx, target[RustAnalyzerGroupInfo].deps)]

    # Not a crate: what the aspect produced below this target is built through it.
    if (rust_common.crate_info not in target and
        rust_common.test_crate_info not in target and
        rust_common.crate_group_info not in target):
        return [_new_output_groups(target, {
            group: depset(transitive = _forwarded(ctx, group))
            for group in _OUTPUT_GROUPS
        })]

    # The aspect is applied to every target a `//...` discovery build reaches,
    # including targets of platforms with no Rust toolchain. Those are not
    # Rust crates and are skipped above, but a crate reached in a
    # configuration without a toolchain cannot be described either.
    toolchain = ctx.toolchains[rust_common.toolchain_type]
    if not toolchain:
        return []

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
    # crate_id as us (same root_module and target), the dep-list filter in
    # `_create_single_crate` later drops it as a self-reference, and
    # `consolidate_crate_specs` merges X's spec with ours. End result: one
    # rust-analyzer crate with the union of deps and the test target's
    # build label.
    _accumulate_rust_analyzer_info(dep_infos, labels_to_rais, getattr(ctx.rule.attr, "crate", None))
    actual = getattr(ctx.rule.attr, "actual", None)
    if type(actual) == "list":
        _accumulate_rust_analyzer_infos(dep_infos, labels_to_rais, actual)
    else:
        _accumulate_rust_analyzer_info(dep_infos, labels_to_rais, actual)

    if rust_common.crate_group_info in target:
        return [RustAnalyzerGroupInfo(deps = dep_infos)]
    elif rust_common.crate_info in target:
        crate_info = target[rust_common.crate_info]
    elif rust_common.test_crate_info in target:
        crate_info = target[rust_common.test_crate_info].crate
    else:
        fail("Unexpected target type: {}".format(target))

    # Keyed by crate ID, not by RustAnalyzerInfo: hashing a provider hashes its
    # fields, including `deps` and every provider below it, with no memoization,
    # so the cost grows with the number of paths through the dependency graph.
    aliases = {}
    for aliased_target, aliased_name in getattr(ctx.rule.attr, "aliases", {}).items():
        if aliased_target.label in labels_to_rais:
            aliased = labels_to_rais[aliased_target.label]
            aliases[_crate_id(aliased.crate, aliased.target or _crate_target(toolchain))] = aliased_name

    proc_macro_dylib = find_proc_macro_dylib(toolchain, target)
    proc_macro_dylibs = [proc_macro_dylib] if proc_macro_dylib else None
    build_info_out_dirs = [build_info.out_dir] if build_info != None and build_info.out_dir != None else None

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
        target = _crate_target(toolchain),
    ))

    return [rust_analyzer_info, _output_groups(target, ctx, [rust_analyzer_info])]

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
    # Optional so that the aspect propagates through, and is skipped on, the
    # targets of a platform without a Rust toolchain rather than failing
    # their analysis. `required_providers` would stop it at wrapper rules
    # which forward `CrateInfo` without advertising it.
    toolchains = [
        config_common.toolchain_type(rust_common.toolchain_type, mandatory = False),
    ],
    doc = "Annotates rust rules with RustAnalyzerInfo later used to build a rust-project.json",
)

def _crate_id(crate_info, target):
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
        target (str): The target the crate is compiled for, see `_crate_target`.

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
    crate_id = _crate_id(info.crate, info.target)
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
            "package_dir": _WORKSPACE_TEMPLATE + ctx.label.package,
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
    #
    # A dependency is compiled for the target of this crate, except for the
    # proc-macro dependencies, which are compiled in the exec configuration
    # and carry that target in their info.
    dep_ids = [_crate_id(dep.crate, dep.target or info.target) for dep in info.deps]
    crate["deps"] = [dep_id for dep_id in dep_ids if dep_id != crate_id]
    crate["aliases"] = info.aliases
    crate["cfg"] = info.cfgs
    toolchain = find_toolchain(ctx)
    crate["target"] = (_EXEC_ROOT_TEMPLATE + toolchain.target_json.path) if toolchain.target_json else toolchain.target_flag_value
    if info.proc_macro_dylib != None:
        crate["proc_macro_dylib_path"] = _EXEC_ROOT_TEMPLATE + info.proc_macro_dylib.path
    return crate

def _rust_src_library(files):
    """The `library` directory of the `rust-src` component.

    `rust-src` installs the sources of the standard library at
    `lib/rustlib/src/rust/library` in a sysroot, and rust-analyzer reads
    them from `sysroot_src`. The directory is found through `core`'s crate
    root, so the files may come from any layout: a repository the `rust`
    module extension generated, a sysroot checked into the workspace, or a
    generated one.

    Args:
        files (list[File]): The files of the `rust-src` component.

    Returns:
        struct: `path`, the directory's path in the execution root, and
            `template`, the same directory for `rust-project.json`,
            starting with the placeholder of the root it is under. `None`
            when `core` is not among `files`.
    """
    marker = "library/core/src/lib.rs"
    for file in files:
        if file.short_path != marker and not file.short_path.endswith("/" + marker):
            continue
        library = file.path[:-len("/core/src/lib.rs")]
        if library.startswith("external/"):
            # Sources of an external repository, at their place under the
            # output base rather than through the execution root's
            # ephemeral `external/` symlinks.
            template = _OUTPUT_BASE_TEMPLATE + library
        elif file.is_source:
            template = _WORKSPACE_TEMPLATE + library
        else:
            template = _EXEC_ROOT_TEMPLATE + library
        return struct(path = library, template = template)
    return None

def _rust_analyzer_toolchain_impl(ctx):
    # rust-analyzer runs `bin/rustc` of its sysroot for the cfgs of each
    # target and looks for the proc-macro server in `libexec/`, and the
    # server loads the libraries of the `rustc` which built the proc-macro
    # crates. The toolchain therefore derives a sysroot of its own from the
    # one of its `rust_toolchain`, mirroring it and adding `bin/rust-analyzer`
    # and `libexec/rust-analyzer-proc-macro-srv`. See `//rust/private:sysroot.bzl`.
    rust_toolchain = companion_rust_toolchain(ctx, "rust-analyzer")
    sysroot = derive_sysroot(
        ctx = ctx,
        name = ctx.label.name,
        base_path = rust_toolchain.sysroot,
        base_files = rust_toolchain.sysroot_files,
        bins = [ctx.file.rust_analyzer],
    )
    files = [sysroot.files]
    rust_analyzer = sysroot.bins[ctx.file.rust_analyzer.basename]
    rustc = sysroot.mirrored["bin/" + rust_toolchain.rustc.basename]

    proc_macro_srv = None
    if ctx.file.proc_macro_srv:
        proc_macro_srv = symlink_sysroot_bin(
            ctx = ctx,
            name = ctx.label.name,
            directory = "libexec",
            target = ctx.file.proc_macro_srv,
        )
        files.append(depset([proc_macro_srv]))

    rust_src = _rust_src_library(ctx.files.rust_src)
    if ctx.attr.rust_src and not rust_src:
        fail("{}: `rust_src` ({}) holds no `library/core/src/lib.rs`. It should list the files of the `rust-src` component.".format(
            ctx.label,
            ctx.attr.rust_src.label,
        ))

    make_variables = {
        "RUST_ANALYZER": rust_analyzer.path,
        "RUST_ANALYZER_RLOCATIONPATH": rlocationpath(rust_analyzer, ctx.workspace_name),
        "RUST_ANALYZER_SYSROOT": sysroot.path,
    }
    if proc_macro_srv:
        make_variables.update({
            "RUST_ANALYZER_PROC_MACRO_SRV": proc_macro_srv.path,
            "RUST_ANALYZER_PROC_MACRO_SRV_RLOCATIONPATH": rlocationpath(proc_macro_srv, ctx.workspace_name),
        })
    if rust_src:
        make_variables.update({
            "RUST_ANALYZER_SYSROOT_SRC": rust_src.path,
        })
    make_variable_info = platform_common.TemplateVariableInfo(make_variables)

    toolchain = platform_common.ToolchainInfo(
        rust_analyzer = rust_analyzer,
        proc_macro_srv = proc_macro_srv,
        # The `rustc` of this sysroot, which rust-analyzer runs from it.
        rustc = rustc,
        sysroot = sysroot.path,
        sysroot_anchor = sysroot.anchor,
        sysroot_short_path = sysroot.short_path,
        # The sysroot this one was derived from, so consumers can check that
        # the `rust_toolchain` they resolved is the same one.
        rust_sysroot_anchor = rust_toolchain.sysroot_anchor,
        # The `library` directory of the standard library sources, as
        # rust-analyzer reads it from `sysroot_src` in `rust-project.json`
        # and as a path in the execution root, or `None` without `rust_src`.
        sysroot_src = rust_src.template if rust_src else None,
        sysroot_src_path = rust_src.path if rust_src else None,
        rust_src = depset(ctx.files.rust_src),
        all_files = depset(transitive = files),
        make_variables = make_variable_info,
        version = rust_toolchain.version,
        iso_date = rust_toolchain.iso_date,
        channel = rust_toolchain.channel,
    )

    return [
        toolchain,
        make_variable_info,
    ]

rust_analyzer_toolchain = rule(
    implementation = _rust_analyzer_toolchain_impl,
    doc = """\
A toolchain providing [rust-analyzer](https://rust-analyzer.github.io/).

`@rules_rust//tools/rust_analyzer` resolves
`@rules_rust//rust/rust_analyzer:toolchain_type` for the `rust-analyzer`
binary, its proc-macro server and the sysroot it describes to rust-analyzer
in `rust-project.json`. When the `rust` module extension registers your
toolchains there is nothing to declare: it declares one
`rust_analyzer_toolchain` beside every `rust_toolchain` and registers the two
together.

Declare one yourself beside a hand-written `rust_toolchain`, and register
both:

```starlark
rust_analyzer_toolchain(
    name = "rust_analyzer_toolchain_impl",
    rust_analyzer = "@rust_dist//:rust-analyzer",
    proc_macro_srv = "@rust_dist//:rust-analyzer-proc-macro-srv",
    rust_src = "@rust_dist//:rust-src",
    rust_toolchain = ":rust_toolchain_impl",
)
```

The three come from the Rust release of the `rust_toolchain`: `rust_analyzer`
is the binary of its `rust-analyzer-preview` component, `proc_macro_srv` the
`libexec/rust-analyzer-proc-macro-srv` of its `rustc` component and
`rust_src` the files of its `rust-src` component. The toolchain derives the
sysroot rust-analyzer works from out of the `rust_toolchain`'s, the same
`rustc`, libraries and standard library plus `bin/rust-analyzer` and
`libexec/rust-analyzer-proc-macro-srv`. rust-analyzer asks that `rustc` for
the cfgs of each target, finds the proc-macro server beside it, and the
server loads the libraries of the `rustc` which compiled the proc-macro
crates, which is why the release has to be one.

A `rust_analyzer_toolchain` which leaves `rust_toolchain` unset derives from
the `rust_toolchain` resolved for `@rules_rust//rust:toolchain_type` instead
and states its release through `version`, `iso_date` and `channel`, which the
resolved toolchain must agree with; the two ways exclude each other. Either
way the toolchain advertises the `version`, `iso_date` and `channel` of the
`rust_toolchain` it derives from.

Targets which list `@rules_rust//rust/toolchain:current_rust_analyzer_toolchain`,
a `rust_analyzer_toolchain_alias`, in `toolchains` can expand
`$(RUST_ANALYZER)`, `$(RUST_ANALYZER_RLOCATIONPATH)` and
`$(RUST_ANALYZER_SYSROOT)`, and `$(RUST_ANALYZER_PROC_MACRO_SRV)`,
`$(RUST_ANALYZER_PROC_MACRO_SRV_RLOCATIONPATH)` and
`$(RUST_ANALYZER_SYSROOT_SRC)` when `proc_macro_srv` and `rust_src` are set.
""",
    attrs = dict({
        "proc_macro_srv": attr.label(
            doc = (
                "The `rust-analyzer-proc-macro-srv` binary of the `rust_toolchain`'s release, found in the " +
                "`libexec/` directory of its `rustc` component. Can be a direct source or a filegroup " +
                "containing one item."
            ),
            allow_single_file = True,
            cfg = "exec",
        ),
        "rust_analyzer": attr.label(
            doc = "The `rust-analyzer` binary. Can be a direct source or a filegroup containing one item.",
            allow_single_file = True,
            cfg = "exec",
            mandatory = True,
        ),
        "rust_src": attr.label(
            doc = (
                "The files of the `rust-src` component of the `rust_toolchain`'s release: the sources of the " +
                "standard library, with `library/core/src/lib.rs` among them. Without them rust-analyzer " +
                "cannot resolve anything from `std`, so `@rules_rust//tools/rust_analyzer` requires them."
            ),
            allow_files = True,
        ),
    }, **companion_rust_toolchain_attrs("rust-analyzer")),
    toolchains = [
        config_common.toolchain_type(rust_common.toolchain_type, mandatory = False),
    ],
)

def _rust_analyzer_toolchain_alias_impl(ctx):
    toolchain = ctx.toolchains[rust_common.rust_analyzer_toolchain_type]
    if not toolchain:
        if ctx.attr.mandatory:
            fail("{}: no `rust_analyzer_toolchain` is registered for the current platform".format(ctx.label))
        return []

    return [
        toolchain,
        toolchain.make_variables,
        # A `genrule` sees only the `files` of its `tools`, and this rule is
        # not executable so its runfiles are never used. The whole sysroot has
        # to be in `files`.
        DefaultInfo(
            files = toolchain.all_files,
            runfiles = ctx.runfiles(transitive_files = toolchain.all_files),
        ),
    ]

rust_analyzer_toolchain_alias = rule(
    doc = """\
A target standing in for the `rust_analyzer_toolchain` resolved for the current platform.

The alias forwards the toolchain's providers, its Make variables
(`$(RUST_ANALYZER)`, `$(RUST_ANALYZER_PROC_MACRO_SRV)`, ...) and its files:
the sysroot `rust-analyzer` and the proc-macro server run from, so that they
run from a `genrule`'s `tools` on any executor.
`@rules_rust//rust/toolchain:current_rust_analyzer_toolchain` is the alias
`rules_rust` declares.

This follows `cc_toolchain_alias` from `rules_cc`.
""",
    implementation = _rust_analyzer_toolchain_alias_impl,
    attrs = {
        "mandatory": attr.bool(
            doc = "Whether to fail when no toolchain is registered. When `False`, the target provides nothing instead.",
            default = True,
        ),
    },
    toolchains = [
        config_common.toolchain_type(rust_common.rust_analyzer_toolchain_type, mandatory = False),
    ],
)

def _rust_analyzer_detect_sysroot_impl(ctx):
    toolchain = ctx.toolchains[rust_common.rust_analyzer_toolchain_type]
    rust_toolchain = ctx.toolchains[rust_common.toolchain_type]

    if not toolchain.sysroot_src:
        fail((
            "{}: the `rust_analyzer_toolchain` resolved for this platform sets no `rust_src`. " +
            "rust-analyzer needs the sources of the standard library, the `rust-src` component of the release."
        ).format(ctx.label))

    toolchain_info = {
        # The derived sysroot is an output tree: rust-analyzer runs its
        # `bin/rustc` and finds `libexec/rust-analyzer-proc-macro-srv` there.
        "sysroot": _EXEC_ROOT_TEMPLATE + toolchain.sysroot,
        "sysroot_src": toolchain.sysroot_src,
        # The target of this, the host, configuration: the generator
        # lists its crates ahead of those of other targets.
        "target": _crate_target(rust_toolchain) if rust_toolchain else "",
        # The release of the `rust_toolchain`, for the generator to gate
        # the `rust-project.json` features rust-analyzer learned over time.
        # Empty when the toolchain does not state it; the generator then
        # assumes the oldest supported rust-analyzer.
        "version": toolchain.version,
    }

    output = ctx.actions.declare_file(ctx.label.name + ".rust_analyzer_toolchain.json")
    ctx.actions.write(
        output = output,
        content = json.encode_indent(toolchain_info, indent = " " * 4),
    )

    return [
        DefaultInfo(files = depset([output])),
        # The generator builds this group alongside the crate specs, so that
        # the sysroot the file describes exists in the output base the
        # discovery build runs in, however many builds and `bazel clean`s
        # ago rust-analyzer was set up.
        OutputGroupInfo(
            rust_analyzer_toolchain = depset([output], transitive = [toolchain.all_files]),
        ),
    ]

rust_analyzer_detect_sysroot = rule(
    implementation = _rust_analyzer_detect_sysroot_impl,
    toolchains = [
        rust_common.rust_analyzer_toolchain_type,
        config_common.toolchain_type(rust_common.toolchain_type, mandatory = False),
    ],
    doc = dedent("""\
        Describe the sysroot of the resolved `rust_analyzer_toolchain` in a
        file for `@rules_rust//tools/rust_analyzer`, and lay the sysroot out
        in the `rust_analyzer_toolchain` output group.
    """),
)
