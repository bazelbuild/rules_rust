"""`crates_repository` rule implementation"""

load(
    "//crate_universe/private:common_utils.bzl",
    "LOCKFILE_MODES",
    "LOCKFILE_MODE_DOC",
    "get_rust_tools",
    "is_within_workspace",
    "new_cargo_bazel_fn",
)
load(
    "//crate_universe/private:generate_utils.bzl",
    "CRATES_REPOSITORY_ENVIRON",
    "determine_repin",
    "execute_generator",
    "generate_config",
    "get_generator",
    "get_lockfiles",
)
load(
    "//crate_universe/private:splicing_utils.bzl",
    "create_splicing_manifest",
    "splice_workspace_manifest",
)
load("//crate_universe/private:urls.bzl", "CARGO_BAZEL_SHA256S", "CARGO_BAZEL_URLS")
load("//rust:rust_common.bzl", "rust_common")
load("//rust/platform:triple.bzl", "get_host_triple")

# A reduced subset of platform triples that cover a wide range of known users.
# The reduced set is intended to speed up the splciing step which has `O(N^2)`
# complexity for each platform triple added.
SUPPORTED_PLATFORM_TRIPLES = [
    "aarch64-apple-darwin",
    "aarch64-unknown-linux-gnu",
    "wasm32-unknown-unknown",
    "wasm32-wasip1",
    "x86_64-pc-windows-msvc",
    "x86_64-unknown-linux-gnu",
    "x86_64-unknown-nixos-gnu",
]

def _crates_repository_impl(repository_ctx):
    # Determine the current host's platform triple
    host_triple = get_host_triple(repository_ctx)

    # Locate the generator to use
    generator, generator_sha256 = get_generator(repository_ctx, host_triple.str)

    # Generate a config file for all settings
    config_path = generate_config(repository_ctx)

    # Locate the lockfiles
    lockfiles = get_lockfiles(repository_ctx)

    # Watch lockfiles and manifests for changes.
    repository_ctx.watch(lockfiles.cargo)
    if lockfiles.bazel:
        repository_ctx.watch(lockfiles.bazel)
    for m in repository_ctx.attr.manifests:
        repository_ctx.watch(repository_ctx.path(m))

    # The `rustc --print=cfg` values come from the tables of `rust_version`,
    # or from the rustc the template names, for every platform. A lockfile's
    # digest covers them, so checking one needs them too.
    rustc_path = None
    rustc_version = repository_ctx.attr.rust_version
    if repository_ctx.attr.rust_toolchain_rustc_template:
        tools = get_rust_tools(repository_ctx, host_triple)
        rustc_path = repository_ctx.path(tools.rustc)
        rustc_version = None
    cargo_bazel_fn = new_cargo_bazel_fn(
        repository_ctx = repository_ctx,
        cargo_bazel_path = generator,
        rustc_path = rustc_path,
        rustc_version = rustc_version,
        isolated = repository_ctx.attr.isolated,
        quiet = repository_ctx.attr.quiet,
    )

    # Create a manifest of all dependency inputs
    splicing_manifest = create_splicing_manifest(repository_ctx)

    nonhermetic_root_bazel_workspace_dir = repository_ctx.workspace_root

    # Files of other repositories are never modified. A `Cargo.lock` from one
    # is used as-is and the resolution must hold to it exactly; a lockfile
    # from one cannot be repinned, so an out of date one is an error.
    skip_cargo_lockfile_overwrite = repository_ctx.attr.skip_cargo_lockfile_overwrite
    if not is_within_workspace(lockfiles.cargo, nonhermetic_root_bazel_workspace_dir):
        skip_cargo_lockfile_overwrite = True
    lockfile_is_writable = lockfiles.bazel == None or is_within_workspace(lockfiles.bazel, nonhermetic_root_bazel_workspace_dir)

    # Determine whether or not to repin depednencies
    repin = determine_repin(
        repository_ctx = repository_ctx,
        repository_name = repository_ctx.name,
        cargo_bazel_fn = cargo_bazel_fn,
        lockfile_path = lockfiles.bazel,
        config = config_path,
        splicing_manifest = splicing_manifest,
        lockfile_mode = repository_ctx.attr.lockfile_mode,
        repin_instructions = repository_ctx.attr.repin_instructions,
        allow_repin = lockfile_is_writable,
    )

    # If re-pinning is enabled, gather additional inputs for the generator
    kwargs = dict()
    if repin:
        # Locate Cargo. Resolving is the only step that needs it, so the
        # repository is only fetched here.
        tools = get_rust_tools(repository_ctx, host_triple)
        resolving_cargo_bazel_fn = new_cargo_bazel_fn(
            repository_ctx = repository_ctx,
            cargo_bazel_path = generator,
            cargo_path = repository_ctx.path(tools.cargo),
            rustc_path = rustc_path,
            rustc_version = rustc_version,
            isolated = repository_ctx.attr.isolated,
            quiet = repository_ctx.attr.quiet,
        )

        repository_ctx.report_progress("Splicing Cargo workspace.")

        # Generate a top level Cargo workspace and manifest for use in generation
        splice_outputs = splice_workspace_manifest(
            repository_ctx = repository_ctx,
            cargo_bazel_fn = resolving_cargo_bazel_fn,
            cargo_lockfile = lockfiles.cargo,
            splicing_manifest = splicing_manifest,
            config_path = config_path,
            output_dir = repository_ctx.path("splicing-output"),
            skip_cargo_lockfile_overwrite = skip_cargo_lockfile_overwrite,
            nonhermetic_root_bazel_workspace_dir = nonhermetic_root_bazel_workspace_dir,
            repository_name = repository_ctx.name,
        )

        for path_to_track in splice_outputs.extra_paths_to_track:
            # We can only watch paths in our workspace.
            if path_to_track.startswith(str(nonhermetic_root_bazel_workspace_dir)):
                repository_ctx.watch(path_to_track)

        kwargs.update({
            "metadata": splice_outputs.metadata,
        })

    paths_to_track_file = repository_ctx.path("paths-to-track")
    warnings_output_file = repository_ctx.path("warnings-output-file")
    hub_packages_output_file = repository_ctx.path("hub-packages.json")

    # Run the generator
    repository_ctx.report_progress("Generating crate BUILD files.")
    execute_generator(
        cargo_bazel_fn = cargo_bazel_fn,
        generator_label = repository_ctx.attr.generator,
        config = config_path,
        splicing_manifest = splicing_manifest,
        lockfile_path = lockfiles.bazel,
        cargo_lockfile_path = lockfiles.cargo,
        repository_dir = repository_ctx.path("."),
        nonhermetic_root_bazel_workspace_dir = nonhermetic_root_bazel_workspace_dir,
        paths_to_track_file = paths_to_track_file,
        warnings_output_file = warnings_output_file,
        hub_packages_output_file = hub_packages_output_file,
        skip_cargo_lockfile_overwrite = skip_cargo_lockfile_overwrite,
        strip_internal_dependencies_from_cargo_lockfile = repository_ctx.attr.strip_internal_dependencies_from_cargo_lockfile,
        # sysroot = tools.sysroot,
        **kwargs
    )

    paths_to_track = json.decode(repository_ctx.read(paths_to_track_file))
    for path in paths_to_track:
        repository_ctx.watch(path)

    warnings_output_file = json.decode(repository_ctx.read(warnings_output_file))
    for warning in warnings_output_file:
        # buildifier: disable=print
        print("WARN: {}".format(warning))

    # Determine the set of reproducible values
    attrs = {attr: getattr(repository_ctx.attr, attr) for attr in dir(repository_ctx.attr)}
    exclude = ["to_json", "to_proto"]
    for attr in list(attrs.keys()):
        if attr in exclude or attr.startswith("_"):
            attrs.pop(attr, None)

    # Note that this is only scoped to the current host platform. Users should
    # ensure they provide all the values necessary for the host environments
    # they support
    if generator_sha256:
        attrs.update({"generator_sha256s": generator_sha256})

    # Inform users that the repository rule can be made deterministic if they
    # add a label to a lockfile path specifically for Bazel.
    if not lockfiles.bazel:
        attrs.update({"lockfile": repository_ctx.attr.cargo_lockfile.relative("cargo-bazel-lock.json")})

    return attrs

crates_repository = repository_rule(
    doc = """\
A rule for defining and downloading Rust dependencies (crates). This rule
handles all the same [workflows](#workflows) `crate_universe` rules do.

Environment Variables:

| variable | usage |
| --- | --- |
| `CARGO_BAZEL_GENERATOR_SHA256` | The sha256 checksum of the file located at `CARGO_BAZEL_GENERATOR_URL` |
| `CARGO_BAZEL_GENERATOR_URL` | The URL of a cargo-bazel binary. This variable takes precedence over attributes and can use `file://` for local paths |
| `CARGO_BAZEL_ISOLATED` | An authoritative flag as to whether or not the `CARGO_HOME` environment variable should be isolated from the host configuration |
| `CARGO_BAZEL_REPIN` | An indicator that the dependencies represented by the rule should be regenerated. `REPIN` may also be used. See [Repinning / Updating Dependencies](#repinning--updating-dependencies) for more details. |
| `CARGO_BAZEL_REPIN_ONLY` | A comma-delimited allowlist for rules to execute repinning. Can be useful if multiple instances of the repository rule are used in a Bazel workspace, but repinning should be limited to one of them. |
| `CARGO_BAZEL_LOCKFILE_MODE` | Overrides `lockfile_mode` for every repository: `error` or `update`. Only read once a `lockfile` is found out of date. See [Lockfile modes](crate_universe_bzlmod.html#lockfile-modes). |
| `CARGO_BAZEL_TIMEOUT` | An integer value to override the default timeout setting when running the cargo-bazel binary. This value must be in seconds. |

Example:

Given the following workspace structure:

```text
[workspace]/
    WORKSPACE.bazel
    BUILD.bazel
    Cargo.toml
    Cargo.Bazel.lock
    src/
        main.rs
```

The following is something that'd be found in the `WORKSPACE` file:

```python
load("@rules_rust//crate_universe:defs.bzl", "crates_repository", "crate")

crates_repository(
    name = "crate_index",
    annotations = {
        "rand": [crate.annotation(
            default_features = False,
            features = ["small_rng"],
        )],
    },
    cargo_lockfile = "//:Cargo.Bazel.lock",
    lockfile = "//:cargo-bazel-lock.json",
    manifests = ["//:Cargo.toml"],
    # Should match the version represented by the currently registered `rust_toolchain`.
    rust_version = "1.60.0",
)
```

The above will create an external repository which contains aliases and macros for accessing
Rust targets found in the dependency graph defined by the given manifests.

**NOTE**: The `cargo_lockfile` and `lockfile` must be manually created. The rule unfortunately does not yet create
it on its own. When initially setting up this rule, an empty file should be created and then
populated by repinning dependencies.

### Repinning / Updating Dependencies

Dependency syncing and updating is done in the repository rule which means it's done during the
analysis phase of builds. As mentioned in the environments variable table above, the `CARGO_BAZEL_REPIN`
(or `REPIN`) environment variables can be used to force the rule to update dependencies and potentially
render a new lockfile. Given an instance of this repository rule named `crate_index`, the easiest way to
repin dependencies is to run:

```shell
CARGO_BAZEL_REPIN=1 bazel sync --only=crate_index
```

This will result in all dependencies being updated for a project. The `CARGO_BAZEL_REPIN` environment variable
can also be used to customize how dependencies are updated. The following table shows translations from environment
variable values to the equivalent [cargo update](https://doc.rust-lang.org/cargo/commands/cargo-update.html) command
that is called behind the scenes to update dependencies.

| Value | Cargo command |
| --- | --- |
| Any of [`true`, `1`, `yes`, `on`, `workspace`] | `cargo update --workspace` |
| Any of [`full`, `eager`, `all`] | `cargo update` |
| `package_name` | `cargo upgrade --package package_name` |
| `package_name@1.2.3` | `cargo upgrade --package package_name@1.2.3` |
| `package_name@1.2.3=4.5.6` | `cargo upgrade --package package_name@1.2.3 --precise=4.5.6` |

If the `crates_repository` is used multiple times in the same Bazel workspace (e.g. for multiple independent
Rust workspaces), it may additionally be useful to use the `CARGO_BAZEL_REPIN_ONLY` environment variable, which
limits execution of the repinning to one or multiple instances of the `crates_repository` rule via a comma-delimited
allowlist:

```shell
CARGO_BAZEL_REPIN=1 CARGO_BAZEL_REPIN_ONLY=crate_index bazel sync --only=crate_index
```

### Lockfile modes

`lockfile_mode` says what happens when the `lockfile` no longer matches its inputs. For this
rule the default, `auto`, is `error`: the build fails with instructions to repin, as it always
has. `lockfile_mode = "update"` or `CARGO_BAZEL_LOCKFILE_MODE=update` regenerates the lockfile
in place instead, but only when its recorded `inputs` say what changed. Nothing detects a
regenerated lockfile which was not committed here, so leave both unset on CI. The module
extension can do more, see [Lockfile modes](crate_universe_bzlmod.html#lockfile-modes).

What `Cargo.lock`, `cargo-bazel-lock.json` and `MODULE.bazel.lock` are each for is described in
[Lockfiles](crate_universe_bzlmod.html#lockfiles).

""",
    implementation = _crates_repository_impl,
    attrs = {
        "annotations": attr.string_list_dict(
            doc = "Extra settings to apply to crates. See [crate.annotation](#crateannotation).",
        ),
        "cargo_config": attr.label(
            doc = "A [Cargo configuration](https://doc.rust-lang.org/cargo/reference/config.html) file",
        ),
        "cargo_lockfile": attr.label(
            doc = (
                "The path used to store the `crates_repository` specific " +
                "[Cargo.lock](https://doc.rust-lang.org/cargo/guide/cargo-toml-vs-cargo-lock.html) file. " +
                "In the case that your `crates_repository` corresponds directly with an existing " +
                "`Cargo.toml` file which has a paired `Cargo.lock` file, that `Cargo.lock` file " +
                "should be used here, which will keep the versions used by cargo and bazel in sync."
            ),
            mandatory = True,
        ),
        "compressed_windows_toolchain_names": attr.bool(
            doc = "Whether or not the toolchain names of windows toolchains are expected to be in a `compressed` format.",
            default = True,
        ),
        "generate_binaries": attr.bool(
            doc = (
                "Whether to generate `rust_binary` targets for all the binary crates in every package. " +
                "By default only the `rust_library` targets are generated."
            ),
            default = False,
        ),
        "generate_build_scripts": attr.bool(
            doc = (
                "Whether or not to generate " +
                "[cargo build scripts](https://doc.rust-lang.org/cargo/reference/build-scripts.html) by default."
            ),
            default = True,
        ),
        "generate_target_compatible_with": attr.bool(
            doc = "DEPRECATED: Moved to `render_config`.",
            default = True,
        ),
        "generator": attr.string(
            doc = (
                "The absolute label of a generator. Eg. `@cargo_bazel_bootstrap//:cargo-bazel`. " +
                "This is typically used when bootstrapping"
            ),
        ),
        "generator_sha256s": attr.string_dict(
            doc = "Dictionary of `host_triple` -> `sha256` for a `cargo-bazel` binary.",
            default = CARGO_BAZEL_SHA256S,
        ),
        "generator_urls": attr.string_dict(
            doc = (
                "URL template from which to download the `cargo-bazel` binary. `{host_triple}` and will be " +
                "filled in according to the host platform."
            ),
            default = CARGO_BAZEL_URLS,
        ),
        "isolated": attr.bool(
            doc = (
                "If true, `CARGO_HOME` will be overwritten to a directory within the generated repository in " +
                "order to prevent other uses of Cargo from impacting having any effect on the generated targets " +
                "produced by this rule. For users who either have multiple `crate_repository` definitions in a " +
                "WORKSPACE or rapidly re-pin dependencies, setting this to false may improve build times. This " +
                "variable is also controlled by `CARGO_BAZEL_ISOLATED` environment variable."
            ),
            default = True,
        ),
        "lockfile": attr.label(
            doc = (
                "The path to a file to use for reproducible renderings. " +
                "If set, this file must exist within the workspace (but can be empty) before this rule will work. " +
                "Without one, dependencies are resolved every time the repository is fetched. " +
                "Files of other repositories are never modified, so a lockfile from one cannot be repinned."
            ),
        ),
        "lockfile_mode": attr.string(
            doc = LOCKFILE_MODE_DOC,
            values = LOCKFILE_MODES,
            default = "auto",
        ),
        "manifests": attr.label_list(
            doc = "A list of Cargo manifests (`Cargo.toml` files).",
        ),
        "packages": attr.string_dict(
            doc = "A set of crates (packages) specifications to depend on. See [crate.spec](#crate.spec).",
        ),
        "quiet": attr.bool(
            doc = "If stdout and stderr should not be printed to the terminal.",
            default = True,
        ),
        "render_config": attr.string(
            doc = (
                "The configuration flags to use for rendering. Use `//crate_universe:defs.bzl\\%render_config` to " +
                "generate the value for this field. If unset, the defaults defined there will be used."
            ),
        ),
        "repin_instructions": attr.string(
            doc = "Instructions to re-pin the repository if required. Many people have wrapper scripts for keeping dependencies up to date, and would like to point users to that instead of the default.",
        ),
        "resolver": attr.string(
            doc = (
                "The resolver computing each crate's features and dependencies per platform. " +
                "`cargo` runs Cargo's own feature resolver in-process. `cargo_tree` parses `cargo tree` " +
                "output through a rustc wrapper, as releases before the in-process resolver did; it is " +
                "an opt-out kept for one release in case the new resolver has a defect, and changing it repins."
            ),
            default = "cargo",
            values = ["cargo", "cargo_tree"],
        ),
        "rust_toolchain_cargo_template": attr.string(
            doc = (
                "The template to use for finding the host `cargo` binary. `{version}` (eg. '1.53.0'), " +
                "`{triple}` (eg. 'x86_64-unknown-linux-gnu'), `{arch}` (eg. 'aarch64'), `{vendor}` (eg. 'unknown'), " +
                "`{system}` (eg. 'darwin'), `{cfg}` (eg. 'exec'), `{channel}` (eg. 'stable'), and `{tool}` (eg. " +
                "'cargo.exe') will be replaced in the string if present. The default is the repository holding " +
                "the Cargo of the host's toolchain for `{channel}`, and nothing else of it."
            ),
            default = "@rust_{system}_{arch}__{channel}__cargo//:bin/{tool}",
        ),
        "rust_toolchain_rustc_template": attr.string(
            doc = (
                "The template to use for finding a host `rustc` binary to pair with Cargo; the placeholders " +
                "of `rust_toolchain_cargo_template` apply. Resolving needs none: `cargo-bazel` stands in for " +
                "rustc and evaluates `cfg(...)` dependencies against the `rustc-cfgs` tables of `rust_version`. " +
                "A rustc named here is asked instead, for every platform."
            ),
        ),
        "rust_version": attr.string(
            doc = "The version of Rust the currently registered toolchain is using. Eg. `1.56.0`, or `nightly/2021-09-08`",
            default = rust_common.default_version,
        ),
        "skip_cargo_lockfile_overwrite": attr.bool(
            doc = (
                "Whether to skip writing the cargo lockfile back after resolving. " +
                "You may want to set this if your dependency versions are maintained externally through a non-trivial set-up. " +
                "But you probably don't want to set this."
            ),
            default = False,
        ),
        "splicing_config": attr.string(
            doc = (
                "The configuration flags to use for splicing Cargo manifests. Use `//crate_universe:defs.bzl\\%splicing_config` to " +
                "generate the value for this field. If unset, the defaults defined there will be used."
            ),
        ),
        "strip_internal_dependencies_from_cargo_lockfile": attr.bool(
            doc = (
                "Whether to strip internal dependencies from the cargo lockfile. " +
                "You may want to use this if you want to maintain a cargo lockfile for bazel only. " +
                "Bazel only requires external dependencies to be present in the lockfile. " +
                "By removing internal dependencies, the lockfile changes less frequently which reduces merge conflicts " +
                "in other lockfiles where the cargo lockfile's sha is stored."
            ),
            default = False,
        ),
        "supported_platform_triples": attr.string_list(
            doc = "A set of all platform triples to consider when generating dependencies.",
            default = SUPPORTED_PLATFORM_TRIPLES,
        ),
    },
    environ = CRATES_REPOSITORY_ENVIRON,
)
