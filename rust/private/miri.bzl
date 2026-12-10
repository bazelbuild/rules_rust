# Copyright 2026 The Bazel Authors. All rights reserved.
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

"""Experimental direct-driver Miri support for existing Rust test targets."""

load("//rust/private:common.bzl", "rust_common")
load("//rust/private:miri_sysroot.bzl", "MiriSysrootInfo")

_TOOLCHAIN = Label("//rust:miri_toolchain_type")

_MiriInfo = provider(
    doc = "The Miri compilation of a crate, separate from its native artifacts.",
    fields = {
        "crate": "Original CrateInfo.",
        "direct": "List of (extern name, artifact) pairs, including native proc macros.",
        "env": "Expanded compilation environment.",
        "env_files": "Build-script and crate environment files.",
        "flag_files": "Build-script compiler flag files.",
        "inputs": "Transitive source, generated, and compiled inputs.",
        "libraries": "Map of Rust crate owner labels to Miri artifacts.",
        "native_libs": "Native proc-macro artifacts and their dependencies.",
        "out_dir": "The crate's build-script output directory, if any.",
        "output": "Miri library artifact, or None for the interpreted root.",
        "runfiles": "Runtime data inherited from the source crate graph.",
        "rustc_flags": "Crate flags, including inherited test features.",
    },
)

def _transition_impl(_settings, _attr):
    return {
        str(Label("//rust/toolchain/channel")): "nightly",
        str(Label("//rust/settings:collect_cfgs")): True,
    }

_transition = transition(
    implementation = _transition_impl,
    inputs = [],
    outputs = [str(Label("//rust/toolchain/channel")), str(Label("//rust/settings:collect_cfgs"))],
)

def _crate(target):
    if rust_common.crate_info in target:
        return target[rust_common.crate_info]
    if rust_common.test_crate_info in target:
        return target[rust_common.test_crate_info].crate
    return None

def _args(info, toolchain):
    crate = info.crate
    args = [
        crate.root.path + ("/" + crate.root_path if crate.root_path else ""),
        "--crate-name=" + crate.name,
        "--crate-type=" + ("bin" if crate.is_test else "rlib"),
        "--edition=" + crate.edition,
        "--target=" + toolchain.target_triple,
        "--sysroot=" + toolchain.sysroot,
        "--cfg=miri",
    ]
    args.extend(info.rustc_flags)
    if crate.is_test:
        args.append("--test")
    for name, output in info.direct:
        args.extend(["--extern", name + "=" + output.path])
    dirs = {output.dirname: True for output in info.libraries.values() + info.native_libs.to_list()}
    for directory in sorted(dirs):
        args.append("-Ldependency=" + directory)
    return args

def _wrapper_args(info, include_flags = True):
    args = []
    for env_file in info.env_files:
        args.extend(["--env-file", env_file.path])
    if include_flags:
        for flag_file in info.flag_files:
            args.extend(["--arg-file", flag_file.path])
    if info.out_dir:
        args.extend(["--out-dir", info.out_dir.path])
    return args

def _aspect_impl(target, ctx):
    crate = _crate(target)
    if not crate or crate.type == "proc-macro":
        return []
    if crate.type not in ("lib", "rlib", "bin"):
        fail("Miri supports Rust libraries and tests, got {} ({})".format(target.label, crate.type))
    toolchain = ctx.toolchains[_TOOLCHAIN]
    dep_info = target[rust_common.dep_info]
    if dep_info.transitive_noncrates.to_list():
        fail("Miri does not support native linker inputs: {}".format(target.label))

    libraries = {}
    native_libs = []
    transitive_inputs = [crate.srcs, crate.compile_data, crate.data, dep_info.transitive_proc_macro_data]
    candidates = list(getattr(ctx.rule.attr, "deps", []))
    wrapped = getattr(ctx.rule.attr, "crate", None)
    if wrapped:
        candidates.append(wrapped)
    inherited_flags = []
    data_runfiles = [data[DefaultInfo].default_runfiles for data in getattr(ctx.rule.attr, "data", [])]
    for dep in candidates:
        if _MiriInfo in dep:
            info = dep[_MiriInfo]
            libraries.update(info.libraries)
            native_libs.append(info.native_libs)
            transitive_inputs.append(info.inputs)
            data_runfiles.append(info.runfiles)
            if dep == wrapped:
                inherited_flags = info.rustc_flags

    direct = []
    direct_inputs = []
    for dep in dep_info.direct_crates.to_list():
        if dep.dep.type == "proc-macro":
            output = dep.dep.output
            direct_inputs.append(output)
            native_libs.append(depset([output]))

            # Proc macros and their dependencies execute natively. Their metadata
            # must be produced by the nightly compiler matching the Miri driver.
            for variant in crate.proc_macro_deps.to_list():
                if variant.dep_info:
                    transitive_inputs.append(variant.dep_info.transitive_crate_outputs)
                    native_libs.append(variant.dep_info.transitive_crate_outputs)
        else:
            output = libraries.get(dep.dep.owner)
            if not output:
                fail("No Miri dependency for {} in {}".format(dep.dep.owner, target.label))
        direct.append((dep.name, output))

    env_files = list(crate.rustc_env_files)
    flag_files = []
    out_dir = None
    for variant in crate.deps.to_list():
        build = variant.build_info
        if not build:
            continue
        if build.rustc_env:
            env_files.append(build.rustc_env)
        if build.flags:
            flag_files.append(build.flags)
        if build.out_dir:
            if out_dir and out_dir != build.out_dir:
                fail("Multiple build-script OUT_DIRs for {}".format(target.label))
            out_dir = build.out_dir
        if build.compile_data:
            transitive_inputs.append(build.compile_data)
    for build in dep_info.transitive_build_infos.to_list():
        direct_inputs.extend([file for file in [build.out_dir, build.rustc_env, build.flags] if file])
        if build.compile_data:
            transitive_inputs.append(build.compile_data)
    direct_inputs.extend(env_files + flag_files)
    if out_dir:
        direct_inputs.append(out_dir)
    flags = inherited_flags + list(getattr(ctx.rule.attr, "rustc_flags", []))
    cfgs = {cfg: True for cfg in crate.cfgs}
    if wrapped and _MiriInfo in wrapped:
        cfgs.update({cfg: True for cfg in wrapped[_MiriInfo].crate.cfgs})
    for cfg in cfgs:
        flags.extend(["--cfg", cfg])
    inputs = depset(direct_inputs, transitive = transitive_inputs)
    output = None
    if not crate.is_test:
        output = ctx.actions.declare_file("{}.miri/lib{}.rlib".format(ctx.label.name, crate.name))
        libraries[ctx.label] = output
    fields = dict(
        crate = crate,
        direct = direct,
        env = dict(crate.rustc_env),
        env_files = env_files,
        flag_files = flag_files,
        inputs = inputs,
        libraries = libraries,
        native_libs = depset(transitive = native_libs),
        output = output,
        out_dir = out_dir,
        runfiles = ctx.runfiles(transitive_files = crate.data).merge_all(data_runfiles),
        rustc_flags = flags,
    )
    info = _MiriInfo(**fields)
    if output:
        args = ctx.actions.args()
        args.add_all(_wrapper_args(info))
        args.add_all(["--subst", "pwd=${pwd}", "--", toolchain.miri.path])
        args.add_all(_args(info, toolchain))
        args.add_all(["-Cmetadata=" + str(ctx.label), "--emit=link=" + output.path])
        ctx.actions.run(
            executable = ctx.executable._process_wrapper,
            arguments = [args],
            inputs = depset(transitive = [inputs, toolchain.all_files]),
            outputs = [output],
            env = info.env | {"MIRI_BE_RUSTC": "target", "MIRI_SYSROOT": toolchain.sysroot},
            mnemonic = "MiriRustc",
            progress_message = "Compiling Miri dependency %{label}",
        )
        fields["inputs"] = depset([output], transitive = [inputs])
        info = _MiriInfo(**fields)
    return [info]

_miri_aspect = aspect(
    implementation = _aspect_impl,
    attr_aspects = ["deps", "crate"],
    attrs = {
        "_process_wrapper": attr.label(default = Label("//util/process_wrapper"), executable = True, cfg = "exec"),
    },
    toolchains = [_TOOLCHAIN],
)

def _runfile_key(file, workspace):
    path = file.short_path
    return path[3:] if path.startswith("../") else workspace + "/" + path

def _miri_test_impl(ctx):
    target = ctx.attr.crate
    info = target[_MiriInfo]
    if not info.crate.is_test:
        fail("crate must be a rust_test target")
    if "MIRI_BE_RUSTC" in ctx.attr.env:
        fail("MIRI_BE_RUSTC would compile the test instead of interpreting it")
    toolchain = ctx.toolchains[_TOOLCHAIN]
    files = depset([ctx.executable._process_wrapper], transitive = [info.inputs, info.runfiles.files, toolchain.all_files])
    manifest = ctx.actions.declare_file(ctx.label.name + ".miri.json")
    ctx.actions.write(manifest, json.encode({
        "args": _wrapper_args(info, include_flags = False) + ["--subst", "pwd=${pwd}", "--", toolchain.miri.path] + _args(info, toolchain) + ctx.attr.miri_flags,
        "env": info.env | ctx.attr.env | {"MIRI_SYSROOT": toolchain.sysroot},
        "files": {file.path: _runfile_key(file, ctx.workspace_name) for file in files.to_list()},
        "flag_files": [file.path for file in info.flag_files],
        "process_wrapper": ctx.executable._process_wrapper.path,
        "test_args": ctx.attr.args,
    }))
    runner = ctx.actions.declare_file(ctx.label.name + (".exe" if ctx.executable._runner.extension == "exe" else ""))
    ctx.actions.symlink(output = runner, target_file = ctx.executable._runner, is_executable = True)
    runfiles = ctx.runfiles(files = [manifest], transitive_files = files)
    runfiles = runfiles.merge(ctx.attr._runner[DefaultInfo].default_runfiles)
    return [
        DefaultInfo(executable = runner, runfiles = runfiles),
        OutputGroupInfo(miri_manifest = depset([manifest])),
        RunEnvironmentInfo(environment = {"RULES_RUST_MIRI_MANIFEST": _runfile_key(manifest, ctx.workspace_name)}),
    ]

miri_test = rule(
    implementation = _miri_test_impl,
    cfg = _transition,
    attrs = {
        "crate": attr.label(
            doc = "An existing rust_test. Its Rust graph is reanalyzed with the nightly toolchain.",
            mandatory = True,
            aspects = [_miri_aspect],
        ),
        "env": attr.string_dict(doc = "Extra compilation and interpretation environment variables."),
        "miri_flags": attr.string_list(doc = "Flags for the Miri driver. Libtest arguments use args or --test_arg."),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
        "_process_wrapper": attr.label(default = Label("//util/process_wrapper"), executable = True, cfg = "exec"),
        "_runner": attr.label(default = Label("//tools/miri:runner"), executable = True, cfg = "exec"),
    },
    test = True,
    toolchains = [_TOOLCHAIN],
    doc = "Run an existing rust_test under Miri with a native launcher and a separately compiled dependency graph.",
)

def _toolchain_impl(ctx):
    if ctx.attr.sysroot:
        root = ctx.attr.sysroot[MiriSysrootInfo].root
        sysroot = root.path
        sysroot_files = [root]
    elif ctx.file.sysroot_anchor:
        sysroot = ctx.file.sysroot_anchor.dirname
        sysroot_files = [ctx.file.sysroot_anchor] + ctx.files.sysroot_files
    else:
        fail("A generated sysroot or a sysroot_anchor must be provided")
    return [platform_common.ToolchainInfo(
        miri = ctx.file.miri,
        sysroot = sysroot,
        target_triple = ctx.attr.target_triple,
        all_files = depset([ctx.file.miri] + sysroot_files + ctx.files.runtime_files),
    )]

rust_miri_toolchain = rule(
    implementation = _toolchain_impl,
    attrs = {
        "miri": attr.label(doc = "The direct Miri driver, from the same nightly as the Rust toolchain.", mandatory = True, allow_single_file = True, cfg = "exec"),
        "runtime_files": attr.label_list(doc = "Driver runtime libraries, including librustc_driver and LLVM where needed.", allow_files = True, cfg = "exec"),
        "sysroot": attr.label(doc = "A Bazel-built Miri standard library.", providers = [MiriSysrootInfo]),
        "sysroot_anchor": attr.label(doc = "An anchor file for a custom prebuilt Miri standard library.", allow_single_file = True),
        "sysroot_files": attr.label_list(doc = "The complete MIR-enabled sysroot, including libtest.", allow_files = True),
        "target_triple": attr.string(doc = "The target triple interpreted by Miri.", mandatory = True),
    },
    doc = "Declare a Miri driver and matching MIR-enabled standard library as Bazel inputs.",
)
