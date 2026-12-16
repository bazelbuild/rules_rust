"""A repository telling other extensions which Rust version the registered toolchains use."""

load("//rust/private:repositories.bzl", "RUST_VERSIONS_REPOSITORY_NAME")

def _rust_versions_repository_impl(repository_ctx):
    repository_ctx.file("WORKSPACE.bazel", """workspace(name = "{}")""".format(repository_ctx.name))
    repository_ctx.file("BUILD.bazel", """exports_files(["versions.json"])\n""")
    repository_ctx.file("versions.json", json.encode_indent({"rust": repository_ctx.attr.rust}, indent = "  ") + "\n")
    if hasattr(repository_ctx, "repo_metadata"):
        return repository_ctx.repo_metadata(reproducible = True)
    return None

rust_versions_repository = repository_rule(
    doc = """\
Declares `@{}`, whose `versions.json` names the stable Rust version the registered toolchains use.

The `rust` extension declares it once per evaluation, under this one name on every host. The
`crate` extension reads it to pick the `rustc --print=cfg` tables `cfg(...)` dependencies are
evaluated against, so no rustc is fetched to resolve or to check a lockfile. The repository holds
one small file and no downloads, so reading it costs one Skyframe dependency and nothing else.
""".format(RUST_VERSIONS_REPOSITORY_NAME),
    implementation = _rust_versions_repository_impl,
    attrs = {
        "rust": attr.string(
            doc = "The stable Rust version, `1.100.1` for example.",
            mandatory = True,
        ),
    },
)
