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

"""Pinned Miri tools and a generated Bazel graph for the Rust standard library."""

load("//rust/private:common.bzl", "DEFAULT_NIGHTLY_ISO_DATE")

_PINNED_SHA256 = {
    "cargo-nightly-x86_64-unknown-linux-gnu": "5665b7bd28d7ce0593db66c8aebc6f6d75a89e08c61f1afcc6d5f014b5c2b44c",
    "miri-nightly-x86_64-unknown-linux-gnu": "931a0fcf41ebcea325a7181c74b5433c28f199da1584db4c7d9930d25a4275b9",
    "rust-src-nightly": "d73a9c8439409e7c30f61ae37ad62083c2338d6f4862cf24379dda066893a231",
    "rustc-nightly-x86_64-unknown-linux-gnu": "da3f210ee0abb038bb0e6aa86fff703c437cd80d40746975156d204d942fbc3a",
}

def _host_triple(rctx):
    arch = {"aarch64": "aarch64", "amd64": "x86_64", "arm64": "aarch64", "x86_64": "x86_64"}.get(rctx.os.arch)
    system = {"linux": "unknown-linux-gnu", "mac os x": "apple-darwin"}.get(rctx.os.name)
    if not arch or not system:
        fail("Miri toolchain provisioning requires a supported Unix host, got {} {}".format(rctx.os.name, rctx.os.arch))
    return arch + "-" + system

def _component(rctx, component, triple, output, directory):
    name = component + "-nightly" + ("-" + triple if triple else "")
    url = "https://static.rust-lang.org/dist/{}/{}.tar.xz".format(rctx.attr.iso_date, name)
    checksum = rctx.attr.sha256s.get(name)
    if not checksum and rctx.attr.iso_date == "2026-11-26":
        checksum = _PINNED_SHA256.get(name)
    if not checksum:
        checksum_file = name + ".sha256"
        rctx.download(url + ".sha256", checksum_file)
        checksum = rctx.read(checksum_file).split()[0]
    rctx.download_and_extract(url, output = output, sha256 = checksum, stripPrefix = name + "/" + directory)

def _locked_packages(lock):
    packages = []
    for block in lock.split("[[package]]")[1:]:
        package = {}
        for line in block.splitlines():
            for key in ["name", "version", "source", "checksum"]:
                prefix = key + " = "
                if line.startswith(prefix):
                    package[key] = json.decode(line[len(prefix):])
        if package.get("source", "").startswith("registry+"):
            packages.append(package)
    return packages

def _repository_impl(rctx):
    triple = _host_triple(rctx)
    _component(rctx, "rustc", triple, "compiler", "rustc")
    _component(rctx, "miri", triple, "compiler", "miri-preview")
    _component(rctx, "cargo", triple, "compiler", "cargo")
    _component(rctx, "rust-src", "", "library", "rust-src/lib/rustlib/src/rust/library")

    # Cargo is used only to resolve the locked source graph during repository
    # setup. Every standard-library crate is subsequently compiled by a Bazel
    # action; no Cargo build or network access occurs in those actions.
    for package in _locked_packages(rctx.read("library/Cargo.lock")):
        name = package["name"] + "-" + package["version"]
        output = "vendor/" + name
        rctx.download_and_extract(
            "https://static.crates.io/crates/{}/{}.crate".format(package["name"], name),
            output = output,
            sha256 = package["checksum"],
            stripPrefix = name,
            type = "tar.gz",
        )
        rctx.file(output + "/.cargo-checksum.json", json.encode({"files": {}, "package": package["checksum"]}))
    rctx.file(".cargo/config.toml", "\n".join([
        "[source.crates-io]",
        'replace-with = "vendored-sources"',
        "[source.vendored-sources]",
        "directory = {}".format(json.encode(str(rctx.path("vendor")))),
        "",
    ]))
    result = rctx.execute([
        str(rctx.path("compiler/bin/cargo")),
        "metadata",
        "--manifest-path",
        str(rctx.path("library/sysroot/Cargo.toml")),
        "--format-version=1",
        "--filter-platform=" + triple,
        "--offline",
        "--locked",
    ], environment = {
        "CARGO_HOME": str(rctx.path(".cargo-home")),
        "RUSTC": str(rctx.path("compiler/bin/rustc")),
    })
    if result.return_code:
        fail("Resolving the pinned Miri sysroot failed:\n" + result.stderr)
    metadata = json.decode(result.stdout)
    packages = {package["id"]: package for package in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    roots = [package["id"] for package in metadata["packages"] if package["name"] == "sysroot"]
    needed = {key: True for key in roots}

    # The source graph is acyclic, but Starlark has no unbounded while loop.
    for _ in nodes:
        before = len(needed)
        for key in list(needed):
            for dep in nodes[key]["deps"]:
                if any([kind["kind"] != "dev" for kind in dep["dep_kinds"]]):
                    needed[dep["pkg"]] = True
        if len(needed) == before:
            break
    names = {key: "stdlib_" + packages[key]["name"].replace("-", "_") + "_" + packages[key]["version"].replace(".", "_") for key in needed}
    core_key = [key for key in needed if packages[key]["name"] == "core"][0]
    builtins_key = [key for key in needed if packages[key]["name"] == "compiler_builtins"][0]
    root = str(rctx.path("")) + "/"
    build = [
        'load("@rules_rust//cargo:defs.bzl", "cargo_build_script")',
        'load("@rules_rust//rust:miri.bzl", "rust_miri_toolchain")',
        'load("@rules_rust//rust/private:miri_sysroot.bzl", "miri_stdlib", "miri_sysroot")',
        'package(default_visibility = ["//visibility:public"])',
        'filegroup(name = "sources", srcs = glob(["library/**", "vendor/**"]))',
        'filegroup(name = "runtime", srcs = glob(["compiler/lib/*"], allow_empty = True))',
        "_ROOT = " + repr("external/" + rctx.name),
    ]
    for key in sorted(needed):
        package = packages[key]
        node = nodes[key]
        library = [target for target in package["targets"] if "lib" in target["kind"] or "rlib" in target["kind"]][0]
        source = library["src_path"].removeprefix(root)
        manifest_dir = package["manifest_path"].removeprefix(root).removesuffix("/Cargo.toml")
        script = [target for target in package["targets"] if "custom-build" in target["kind"]]
        if script:
            script_source = script[0]["src_path"].removeprefix(root)
            build.append('''cargo_build_script(
    name = {name},
    srcs = [{source}],
    crate_root = {source},
    compile_data = [":sources"],
    data = [":sources"],
    crate_features = {features},
    edition = {edition},
    pkg_name = {pkg_name},
    version = {version},
    build_script_env = {{"CARGO_CFG_MIRI": "", "CARGO_MANIFEST_DIR": _ROOT + "/" + {manifest_dir}}},
)'''.format(
                name = repr(names[key] + "_build"),
                source = repr(script_source),
                features = repr(node["features"]),
                edition = repr(script[0]["edition"]),
                pkg_name = repr(package["name"]),
                version = repr(package["version"]),
                manifest_dir = repr(manifest_dir),
            ))
        deps = [dep for dep in node["deps"] if dep["pkg"] in needed and any([kind["kind"] == None for kind in dep["dep_kinds"]])]

        # Like Cargo's build-std mode, provide the implicit core dependency even
        # for crates whose manifests do not explicitly name it.
        implicit = [core_key] if key != core_key and not any([dep["name"] == "core" for dep in deps]) else []
        if key not in [core_key, builtins_key] and not any([dep["name"] == "compiler_builtins" for dep in deps]):
            implicit.append(builtins_key)
        build.append('''miri_stdlib(
    name = {name},
    crate_name = {crate_name},
    crate_root = {source},
    srcs = [":sources"],
    crate_features = {features},
    edition = {edition},
    rustc_env = {rustc_env},
    package_manifest = {package_manifest},
    deps = {deps},
    implicit_deps = {implicit},
    aliases = {aliases},
    build_script = {script},
    miri = "compiler/bin/miri",
    runtime_files = [":runtime"],
    library_manifest = "library/Cargo.toml",
    target_triple = {triple},
)'''.format(
            name = repr(names[key]),
            crate_name = repr(library["name"]),
            source = repr(source),
            features = repr(node["features"]),
            edition = repr(library["edition"]),
            rustc_env = repr({
                "CARGO_PKG_NAME": package["name"],
                "CARGO_PKG_VERSION": package["version"],
                "CARGO_PKG_VERSION_MAJOR": package["version"].split(".")[0],
                "CARGO_PKG_VERSION_MINOR": package["version"].split(".")[1],
                "CARGO_PKG_VERSION_PATCH": package["version"].split(".")[2].split("-")[0],
            }),
            package_manifest = repr(package["manifest_path"].removeprefix(root)),
            deps = repr([":" + names[dep["pkg"]] for dep in deps]),
            implicit = repr([":" + names[dep] for dep in implicit]),
            aliases = repr({names[dep["pkg"]]: dep["name"] for dep in deps}),
            script = repr(":" + names[key] + "_build") if script else "None",
            triple = repr(triple),
        ))
    cpu = "aarch64" if triple.startswith("aarch64") else "x86_64"
    os = "macos" if "darwin" in triple else "linux"
    build.append('''miri_sysroot(name = "sysroot", crates = {roots}, target_triple = {triple})
rust_miri_toolchain(name = "implementation", miri = "compiler/bin/miri", sysroot = ":sysroot", runtime_files = [":runtime"], target_triple = {triple})
toolchain(name = "toolchain", toolchain = ":implementation", toolchain_type = "@rules_rust//rust:miri_toolchain_type", exec_compatible_with = {constraints}, target_compatible_with = {constraints})
'''.format(roots = repr([":" + names[key] for key in roots]), triple = repr(triple), constraints = repr(["@platforms//cpu:" + cpu, "@platforms//os:" + os])))
    rctx.file("BUILD.bazel", "\n".join(build))

_repository = repository_rule(
    implementation = _repository_impl,
    attrs = {"iso_date": attr.string(mandatory = True), "sha256s": attr.string_dict()},
)

def _extension_impl(mctx):
    for module in mctx.modules:
        for toolchain in module.tags.toolchain:
            _repository(name = toolchain.name, iso_date = toolchain.iso_date, sha256s = toolchain.sha256s)

miri = module_extension(
    implementation = _extension_impl,
    tag_classes = {"toolchain": tag_class(attrs = {
        "iso_date": attr.string(default = DEFAULT_NIGHTLY_ISO_DATE),
        "name": attr.string(default = "rust_miri"),
        "sha256s": attr.string_dict(),
    })},
)
