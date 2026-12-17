"""The `cargo-bazel` binaries of a release, as repositories.

A release publishes a binary per platform and records their URLs in
`urls.bzl`. Declaring each as a repository, rather than downloading the
host's during extension evaluation, lets `bazel fetch --all` and
`bazel vendor --all` collect every platform's binary with everything else
a module needs, so a repository cache or vendor directory filled on one
machine serves another of any platform without rules_rust-specific steps.
"""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_file")
load("@bazel_tools//tools/build_defs/repo:utils.bzl", "maybe", "read_netrc", "read_user_netrc", "use_netrc")
load(
    "//crate_universe/private:generate_utils.bzl",
    "CARGO_BAZEL_GENERATOR_SHA256",
    "CARGO_BAZEL_GENERATOR_URL",
    "GENERATOR_ENV_VARS",
)
load("//crate_universe/private:urls.bzl", "CARGO_BAZEL_SHA256S", "CARGO_BAZEL_URLS")
load("//rust/platform:triple.bzl", "get_host_triple")

# The platforms a release builds `cargo-bazel` for. `use_repo` in
# `MODULE.bazel` imports a repository per entry, so the list is fixed here
# rather than read from `urls.bzl`, which is empty until a release writes it.
# Keep in step with `TRIPLES` in `.github/workflows/release_prep.sh`.
CARGO_BAZEL_TRIPLES = [
    "aarch64-apple-darwin",
    "aarch64-pc-windows-msvc",
    "aarch64-unknown-linux-gnu",
    "aarch64-unknown-linux-musl",
    "s390x-unknown-linux-gnu",
    "x86_64-apple-darwin",
    "x86_64-pc-windows-gnu",
    "x86_64-pc-windows-msvc",
    "x86_64-unknown-linux-gnu",
    "x86_64-unknown-linux-musl",
]

def cargo_bazel_repository_name(triple):
    """The repository holding the `cargo-bazel` binary of a platform.

    Args:
        triple (str): The platform triple.

    Returns:
        str: The apparent repository name.
    """
    return "cargo_bazel_" + triple

def cargo_bazel_binary_name(triple):
    """The file name of the `cargo-bazel` binary of a platform.

    Args:
        triple (str): The platform triple.

    Returns:
        str: `cargo-bazel`, with `.exe` on Windows.
    """
    return "cargo-bazel.exe" if "windows" in triple else "cargo-bazel"

_BUILD_FILE = """\
exports_files(glob(["cargo-bazel*"]))

filegroup(
    name = "file",
    srcs = glob(["cargo-bazel*"]),
    visibility = ["//visibility:public"],
)
"""

def _cargo_bazel_from_bootstrap_impl(repository_ctx):
    # Resolving through the BUILD file keeps the binary itself out of what
    # Bazel watches; the bootstrap repository rebuilds it when its inputs change.
    bootstrap = repository_ctx.path(Label("@cargo_bazel_bootstrap//:BUILD.bazel")).dirname
    binary = repository_ctx.attr.binary
    repository_ctx.symlink(bootstrap.get_child(binary), "file/" + binary)
    repository_ctx.file("file/BUILD.bazel", _BUILD_FILE)
    repository_ctx.file("BUILD.bazel", "")

_cargo_bazel_from_bootstrap = repository_rule(
    doc = """\
The layout of a release's `cargo-bazel` repository, holding the binary a
source checkout bootstraps instead. A platform other than the host gets the
host's binary, which only matters to `bazel fetch --all` of a checkout.
""",
    implementation = _cargo_bazel_from_bootstrap_impl,
    attrs = {
        "binary": attr.string(
            doc = "The file name of the binary.",
            mandatory = True,
        ),
    },
)

def cargo_bazel_binaries():
    """Declares a repository per platform holding that platform's `cargo-bazel`.

    With a release's `urls.bzl` each is the published binary; without one,
    the bootstrapped binary stands in.

    Returns:
        list[struct(repo=str, is_dev_dep=bool)]: The repositories declared.
    """
    direct_deps = []
    for triple in CARGO_BAZEL_TRIPLES:
        repo = cargo_bazel_repository_name(triple)
        binary = cargo_bazel_binary_name(triple)
        url = CARGO_BAZEL_URLS.get(triple)
        if url:
            maybe(
                http_file,
                name = repo,
                urls = [url],
                sha256 = CARGO_BAZEL_SHA256S.get(triple),
                downloaded_file_path = binary,
                executable = True,
            )
        else:
            maybe(
                _cargo_bazel_from_bootstrap,
                name = repo,
                binary = binary,
            )
        direct_deps.append(struct(repo = repo, is_dev_dep = False))
    return direct_deps

def _netrc_auth(ctx, urls):
    """The `auth` dict for a download from the user's netrc.

    `get_auth` from `bazel_tools` reads `ctx.attr`, which a `module_ctx` does
    not have, so the netrc lookup is repeated here without the attribute
    overrides.

    Args:
        ctx (object): The `module_ctx` or `repository_ctx` of the extension or rule.
        urls (list[str]): The URLs about to be downloaded.

    Returns:
        dict: The `auth` argument of a download.
    """
    if "NETRC" in ctx.os.environ:
        netrc = read_netrc(ctx, ctx.os.environ["NETRC"])
    else:
        netrc = read_user_netrc(ctx)
    return use_netrc(netrc, urls, {})

def cargo_bazel_host_triple(ctx):
    """The triple of the `cargo-bazel` binary which runs on the host.

    Linux hosts run the `musl` binary, which is static and so runs whatever
    libc the host has.

    Args:
        ctx (object): The `module_ctx` or `repository_ctx` of the extension or rule.

    Returns:
        struct: A `@rules_rust//rust/platform:triple.bzl%triple`.
    """
    return get_host_triple(ctx, abi = {
        "aarch64-unknown-linux": "musl",
        "x86_64-unknown-linux": "musl",
    })

def host_cargo_bazel(ctx, host_triple = None, output = None):
    """Locates the `cargo-bazel` binary which runs on the host.

    A release's binary is the `cargo_bazel_<triple>` repository of the host,
    fetched when first asked for. A checkout of `rules_rust` builds one from
    source, `@cargo_bazel_bootstrap`. The `CARGO_BAZEL_GENERATOR_URL`
    environment variable names another, which is downloaded to `output`.

    Args:
        ctx (object): The `module_ctx` or `repository_ctx` of the extension or rule.
        host_triple (struct, optional): The triple of the binary, see
            `cargo_bazel_host_triple`.
        output (path, optional): Where a binary named in the environment is
            downloaded to; by default the working directory.

    Returns:
        path: The binary.
    """
    if host_triple == None:
        host_triple = cargo_bazel_host_triple(ctx)

    use_environ = False
    for var in GENERATOR_ENV_VARS:
        if var in ctx.os.environ:
            use_environ = True

    binary = "cargo-bazel.exe" if "win" in ctx.os.name else "cargo-bazel"
    if not use_environ:
        if len(CARGO_BAZEL_URLS) == 0:
            # For Bazel 7 and below, `path` also watches files, so to avoid
            # volatility in lock files caused by referencing host specific
            # files, direct references are avoided.
            return ctx.path(Label("@cargo_bazel_bootstrap//:BUILD.bazel")).dirname.get_child(binary)
        if host_triple.str in CARGO_BAZEL_URLS:
            # A release's binary is a repository, so `bazel fetch --all`
            # collects every platform's and an offline machine finds its own.
            # Resolving through the BUILD file keeps the binary out of what is
            # watched, as above: the file is the same on every host, the
            # binary is not.
            repository = cargo_bazel_repository_name(host_triple.str)
            build_file = ctx.path(Label("@{}//file:BUILD.bazel".format(repository)))
            return build_file.dirname.get_child(cargo_bazel_binary_name(host_triple.str))
        fail((
            "This release of rules_rust publishes no `cargo-bazel` for `{}`. Build one and " +
            "name it in the `CARGO_BAZEL_GENERATOR_URL` environment variable, with its " +
            "sha256 in `CARGO_BAZEL_GENERATOR_SHA256`."
        ).format(host_triple.str))

    generator_sha256 = ctx.os.environ.get(CARGO_BAZEL_GENERATOR_SHA256)
    generator_url = ctx.os.environ.get(CARGO_BAZEL_GENERATOR_URL)
    if output == None:
        output = ctx.path(binary)

    # Download the file into place
    download_kwargs = {
        "auth": _netrc_auth(ctx, [generator_url]),
        "executable": True,
        "output": output,
        "url": generator_url,
    }
    if generator_sha256:
        download_kwargs.update({"sha256": generator_sha256})
    ctx.download(**download_kwargs)
    return output
