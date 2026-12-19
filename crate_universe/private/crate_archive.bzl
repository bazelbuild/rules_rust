"""The `crate_archive` repository rule: the sources of a crate from a registry."""

load("@bazel_tools//tools/build_defs/repo:cache.bzl", "DEFAULT_CANONICAL_ID_ENV", "get_default_canonical_id")
load("@bazel_tools//tools/build_defs/repo:utils.bzl", "get_auth", "patch", "workspace_and_buildfile")
load("//crate_universe/private:generator.bzl", "host_cargo_bazel")

# The package holding what was read from the crate's manifest. A package of
# its own keeps the files out of every glob of the crate's sources.
MANIFEST_PACKAGE = "cargo_manifest"

_MANIFEST_BUILD_FILE = """\
# What `crate_archive` read from the manifest of this crate when the crate was
# fetched. `env` holds the `CARGO_PKG_*` variables Cargo derives from it, and
# `license.bzl` names the crate's license text.
filegroup(
    name = "env",
    srcs = ["package.env"],
    visibility = ["//visibility:public"],
)
"""

def _read_manifest(repository_ctx):
    """Writes what Bazel needs from the crate's manifest, so no lockfile has to record it."""
    repository_ctx.file("{}/BUILD.bazel".format(MANIFEST_PACKAGE), _MANIFEST_BUILD_FILE)

    # A binary named in the environment is downloaded for the occasion and
    # removed again: the repository holds a crate, not the tools that made it.
    scratch = repository_ctx.path(".cargo_bazel")
    generator = host_cargo_bazel(
        repository_ctx,
        output = scratch.get_child("cargo-bazel.exe" if "win" in repository_ctx.os.name else "cargo-bazel"),
    )
    result = repository_ctx.execute([
        generator,
        "crate-info",
        "--manifest-path",
        repository_ctx.path("Cargo.toml"),
        "--env-path",
        repository_ctx.path("{}/package.env".format(MANIFEST_PACKAGE)),
        "--license-path",
        repository_ctx.path("{}/license.bzl".format(MANIFEST_PACKAGE)),
    ])
    if scratch.exists:
        repository_ctx.delete(scratch)
    if result.return_code != 0:
        fail((
            "Failed to read the manifest of `{}` (exit code {}):\n{}\n" +
            "`generate_cargo_toml_env_vars = False` and `generate_rules_license_metadata = False` in " +
            "the root module's `crate.render_config` build without what it provides."
        ).format(repository_ctx.name, result.return_code, result.stderr.strip()))

def _crate_archive_impl(repository_ctx):
    urls = repository_ctx.attr.urls
    auth = get_auth(repository_ctx, urls)

    # Positional, as the name of the prefix parameter differs between Bazel 7
    # and 8: url, output, sha256, type, strip prefix.
    repository_ctx.download_and_extract(
        urls,
        "",
        repository_ctx.attr.sha256,
        repository_ctx.attr.type,
        repository_ctx.attr.strip_prefix,
        canonical_id = repository_ctx.attr.canonical_id or get_default_canonical_id(repository_ctx, urls),
        auth = auth,
        integrity = repository_ctx.attr.integrity,
    )
    workspace_and_buildfile(repository_ctx)
    patch(repository_ctx, auth = auth)

    # A crate's own lockfile is never read when resolving dependencies, and
    # left on disk it makes vulnerability scanners report the versions pinned
    # in it as if they were built. After the patches, so a patch may still
    # edit it, and any lockfile added by a patch is removed too.
    repository_ctx.delete("Cargo.lock")

    # After the patches, so the manifest read is the one the crate builds with.
    if repository_ctx.attr.read_manifest:
        _read_manifest(repository_ctx)

    if hasattr(repository_ctx, "repo_metadata") and (repository_ctx.attr.sha256 or repository_ctx.attr.integrity):
        return repository_ctx.repo_metadata(reproducible = True)
    return None

crate_archive = repository_rule(
    doc = """\
This is a private implementation detail of crate_universe, and should not be relied on in manually written code.

Downloads a crate from a registry as `http_archive` does, with the attributes of `http_archive` that
crate_universe uses, deletes the `Cargo.lock` at the root of the crate once it is patched, and then
reads the crate's manifest when `read_manifest` is `True` (the default), with the `cargo-bazel`
binary the `crate` extension already runs.

The `Cargo.lock` a crate is published with pins the dependencies of the crate built on its own. A
crate built as a dependency uses the versions its dependent resolved, so the file is never read
when resolving dependencies, and left in the repository it makes vulnerability scanners report the
versions it pins.

Two things come out of reading the manifest, into the `//cargo_manifest` package of the
repository, and neither has to be recorded in a lockfile:

* `//cargo_manifest:env`, the `CARGO_PKG_*` variables Cargo sets from the `[package]` table when it
  compiles a crate. They are the same in every configuration, so they are written once here rather
  than extracted by an action per configuration.
* `//cargo_manifest:license.bzl`, whose `LICENSE_FILE` is the crate's license text: the file the
  manifest names, else the first file of the crate under a name licenses are published with.

A manifest published to a registry defines every value itself, which one from git or a path need
not; those crates have what they need recorded in the lockfile instead.
""",
    implementation = _crate_archive_impl,
    environ = [DEFAULT_CANONICAL_ID_ENV],
    attrs = {
        "auth_patterns": attr.string_dict(
            doc = "See [http_archive.auth_patterns](https://bazel.build/rules/lib/repo/http#http_archive-auth_patterns).",
        ),
        "build_file": attr.label(
            doc = "See [http_archive.build_file](https://bazel.build/rules/lib/repo/http#http_archive-build_file).",
            allow_single_file = True,
        ),
        "build_file_content": attr.string(
            doc = "See [http_archive.build_file_content](https://bazel.build/rules/lib/repo/http#http_archive-build_file_content).",
        ),
        "canonical_id": attr.string(
            doc = "See [http_archive.canonical_id](https://bazel.build/rules/lib/repo/http#http_archive-canonical_id).",
        ),
        "integrity": attr.string(
            doc = "See [http_archive.integrity](https://bazel.build/rules/lib/repo/http#http_archive-integrity).",
        ),
        "netrc": attr.string(
            doc = "See [http_archive.netrc](https://bazel.build/rules/lib/repo/http#http_archive-netrc).",
        ),
        "patch_args": attr.string_list(
            doc = "See [http_archive.patch_args](https://bazel.build/rules/lib/repo/http#http_archive-patch_args).",
        ),
        "patch_cmds": attr.string_list(
            doc = "See [http_archive.patch_cmds](https://bazel.build/rules/lib/repo/http#http_archive-patch_cmds).",
        ),
        "patch_cmds_win": attr.string_list(
            doc = "See [http_archive.patch_cmds_win](https://bazel.build/rules/lib/repo/http#http_archive-patch_cmds_win).",
        ),
        "patch_strip": attr.int(
            doc = "See [http_archive.patch_strip](https://bazel.build/rules/lib/repo/http#http_archive-patch_strip).",
            default = 0,
        ),
        "patch_tool": attr.string(
            doc = "See [http_archive.patch_tool](https://bazel.build/rules/lib/repo/http#http_archive-patch_tool).",
        ),
        "patches": attr.label_list(
            doc = "See [http_archive.patches](https://bazel.build/rules/lib/repo/http#http_archive-patches).",
        ),
        "read_manifest": attr.bool(
            doc = "Whether to read the crate's manifest into `//cargo_manifest`.",
            default = True,
        ),
        "remote_patch_strip": attr.int(
            doc = "See [http_archive.remote_patch_strip](https://bazel.build/rules/lib/repo/http#http_archive-remote_patch_strip).",
            default = 0,
        ),
        "remote_patches": attr.string_dict(
            doc = "See [http_archive.remote_patches](https://bazel.build/rules/lib/repo/http#http_archive-remote_patches).",
        ),
        "sha256": attr.string(
            doc = "See [http_archive.sha256](https://bazel.build/rules/lib/repo/http#http_archive-sha256).",
        ),
        "strip_prefix": attr.string(
            doc = "See [http_archive.strip_prefix](https://bazel.build/rules/lib/repo/http#http_archive-strip_prefix).",
        ),
        "type": attr.string(
            doc = "See [http_archive.type](https://bazel.build/rules/lib/repo/http#http_archive-type).",
        ),
        "urls": attr.string_list(
            doc = "See [http_archive.urls](https://bazel.build/rules/lib/repo/http#http_archive-urls).",
            mandatory = True,
        ),
        "workspace_file": attr.label(
            doc = "See [http_archive.workspace_file](https://bazel.build/rules/lib/repo/http#http_archive-workspace_file).",
        ),
        "workspace_file_content": attr.string(
            doc = "See [http_archive.workspace_file_content](https://bazel.build/rules/lib/repo/http#http_archive-workspace_file_content).",
        ),
    },
)
