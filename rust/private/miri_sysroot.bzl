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

"""Build the Miri standard library from its pinned source crate graph."""

load("//rust/private:providers.bzl", "BuildInfo")

MiriSysrootInfo = provider(doc = "A standard library built for interpretation by Miri.", fields = {"root": "The generated MIR-enabled sysroot directory."})
_StdCrateInfo = provider(doc = "A MIR-enabled standard-library crate and its dependencies.", fields = {"files": "Transitive MIR libraries.", "name": "Rust crate name.", "output": "The crate's MIR library."})

def _stdlib_impl(ctx):
    output = ctx.actions.declare_file("{}.miri/lib{}.rlib".format(ctx.label.name, ctx.attr.crate_name))
    args = ctx.actions.args()
    env = {
        "CARGO_MANIFEST_DIR": "${pwd}/" + ctx.file.package_manifest.dirname,
        "MIRI_BE_RUSTC": "target",
        "MIRI_CALLED_FROM_SETUP": "1",
        "MIRI_LIB_SRC": ctx.file.library_manifest.dirname,
        "MIRI_SYSROOT": output.dirname,
    }
    env.update(ctx.attr.rustc_env)
    build_files = []
    if ctx.attr.build_script:
        build = ctx.attr.build_script[BuildInfo]
        if build.rustc_env:
            args.add_all(["--env-file", build.rustc_env])
            build_files.append(build.rustc_env)
        if build.flags:
            args.add_all(["--arg-file", build.flags])
            build_files.append(build.flags)
        if build.out_dir:
            args.add_all(["--out-dir", build.out_dir])
            build_files.append(build.out_dir)
    args.add_all(["--subst", "pwd=${pwd}", "--", ctx.file.miri])
    args.add(ctx.file.crate_root)
    args.add_all([
        "--crate-name=" + ctx.attr.crate_name,
        "--crate-type=rlib",
        "--edition=" + ctx.attr.edition,
        "--target=" + ctx.attr.target_triple,
        "--cfg=miri",
        "-Zforce-unstable-if-unmarked",
        "-Zunstable-options",
        "-Aunexpected_cfgs",
        "--cap-lints=allow",
        "-Cdebug-assertions=off",
        "-Coverflow-checks=on",
        "-Cpanic=" + ("abort" if ctx.attr.crate_name == "panic_abort" else "unwind"),
        "-Cmetadata=" + str(ctx.label),
    ])
    for feature in ctx.attr.crate_features:
        args.add_all(["--cfg", 'feature="{}"'.format(feature)])
    libraries = depset(transitive = [dep[_StdCrateInfo].files for dep in ctx.attr.deps + ctx.attr.implicit_deps])
    for dep in ctx.attr.deps:
        args.add_all(["--extern", ctx.attr.aliases.get(dep.label.name, dep.label.name) + "=" + dep[_StdCrateInfo].output.path])
    for dep in ctx.attr.implicit_deps:
        crate = dep[_StdCrateInfo]
        args.add_all(["--extern", "noprelude:" + crate.name + "=" + crate.output.path])
    for directory in sorted({file.dirname: True for file in libraries.to_list()}):
        args.add("-Ldependency=" + directory)
    args.add(output, format = "--emit=link=%s")
    ctx.actions.run(
        executable = ctx.executable._process_wrapper,
        arguments = [args],
        inputs = depset(ctx.files.srcs + ctx.files.runtime_files + [ctx.file.miri, ctx.file.crate_root, ctx.file.library_manifest, ctx.file.package_manifest] + build_files, transitive = [libraries]),
        outputs = [output],
        env = env,
        mnemonic = "MiriStdlib",
        progress_message = "Compiling Miri standard library %{label}",
    )
    return [DefaultInfo(files = depset([output])), _StdCrateInfo(name = ctx.attr.crate_name, output = output, files = depset([output], transitive = [libraries]))]

miri_stdlib = rule(
    implementation = _stdlib_impl,
    attrs = {
        "aliases": attr.string_dict(),
        "build_script": attr.label(providers = [BuildInfo]),
        "crate_features": attr.string_list(),
        "crate_name": attr.string(mandatory = True),
        "crate_root": attr.label(mandatory = True, allow_single_file = True),
        "deps": attr.label_list(providers = [_StdCrateInfo]),
        "edition": attr.string(mandatory = True),
        "implicit_deps": attr.label_list(providers = [_StdCrateInfo]),
        "library_manifest": attr.label(mandatory = True, allow_single_file = True),
        "miri": attr.label(mandatory = True, allow_single_file = True, cfg = "exec"),
        "package_manifest": attr.label(mandatory = True, allow_single_file = True),
        "runtime_files": attr.label_list(allow_files = True, cfg = "exec"),
        "rustc_env": attr.string_dict(),
        "srcs": attr.label_list(allow_files = True),
        "target_triple": attr.string(mandatory = True),
        "_process_wrapper": attr.label(default = Label("//util/process_wrapper"), executable = True, cfg = "exec"),
    },
)

def _nightly_impl(_settings, _attr):
    return {str(Label("//rust/toolchain/channel")): "nightly"}

_nightly = transition(implementation = _nightly_impl, inputs = [], outputs = [str(Label("//rust/toolchain/channel"))])

def _sysroot_impl(ctx):
    root = ctx.actions.declare_directory(ctx.label.name)
    libraries = depset(transitive = [crate[_StdCrateInfo].files for crate in ctx.attr.crates])
    args = ctx.actions.args()
    args.add("--assemble-sysroot")
    args.add_all([root], expand_directories = False)
    args.add(ctx.attr.target_triple)
    args.add_all(libraries)
    ctx.actions.run(
        executable = ctx.executable._runner,
        arguments = [args],
        inputs = libraries,
        outputs = [root],
        mnemonic = "MiriSysroot",
    )
    return [DefaultInfo(files = depset([root])), MiriSysrootInfo(root = root)]

miri_sysroot = rule(
    implementation = _sysroot_impl,
    cfg = _nightly,
    attrs = {
        "crates": attr.label_list(providers = [_StdCrateInfo]),
        "target_triple": attr.string(mandatory = True),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
        "_runner": attr.label(default = Label("//tools/miri:runner"), executable = True, cfg = "exec"),
    },
)
