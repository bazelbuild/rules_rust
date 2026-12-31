"""# Crate Universe

Crate Universe is a set of Bazel rule for generating Rust targets using Cargo.

This doc describes using crate_universe with bzlmod.

If you're using a WORKSPACE file, please see [the WORKSPACE equivalent of this doc](crate_universe_workspace.html).

There are some examples of using crate_universe with bzlmod in the [example folder](https://github.com/bazelbuild/rules_rust/tree/main/examples).

# Table of Contents

1. [Setup](#Setup)
2. [Dependencies](#dependencies)
    * [Cargo Workspace](#cargo-workspaces)
    * [Direct Packages](#direct-dependencies)
    * [Binary Dependencies](#binary-dependencies)
    * [Vendored Dependencies](#vendored-dependencies)
3. [Crate reference](#crate)
   * [from_cargo](#from_cargo)
   * [from_specs](#from_specs)
4. [Lockfiles](#lockfiles)
    * [Repinning](#repinning)
    * [Lockfile modes](#lockfile-modes)
5. [Architecture](#architecture)


## Setup

To use rules_rust in a project using bzlmod, add the following to your MODULE.bazel file:

```python
bazel_dep(name = "rules_rust", version = "0.76.2")
```

You find the latest version on the [release page](https://github.com/bazelbuild/rules_rust/releases).


After adding `rules_rust` in your `MODULE.bazel`, set the following to begin using `crate_universe`:

```python
crate = use_extension("@rules_rust//crate_universe:extensions.bzl", "crate")
//  # ... Dependencies
use_repo(crate, "crates")
```

## Dependencies

There are three different ways to declare dependencies in your MODULE.

1) Cargo workspace
2) Direct Dependencies
3) Binary Dependencies
4) Vendored Dependencies

### Cargo Workspaces

One of the simpler ways to wire up dependencies would be to first structure your project into a Cargo workspace.
The crates_repository rule can ingest a root Cargo.toml file and generate Bazel dependencies from there.
You find a complete example in the in the [example folder](https://github.com/bazelbuild/rules_rust/tree/main/examples/all_crate_deps).

```python
crate = use_extension("@rules_rust//crate_universe:extensions.bzl", "crate")

crate.from_cargo(
    name = "crates",
    cargo_lockfile = "//:Cargo.lock",
    manifests = ["//:Cargo.toml"],
)
use_repo(crate, "crates")
```

#### Note if using Private Crate Registries

If you are using from_cargo and are pulling dependencies from a private crate registry such as Artifactory,
make sure you set the `CARGO_BAZEL_ISOLATED=false bazel build //...` environmental.  If not `crates_universe`
will not be able to pull from your private registry.

The generated crates_repository contains helper macros which make collecting dependencies for Bazel targets simpler.
Notably, the all_crate_deps, aliases, and crate_edition macros (
see [Dependencies API](https://bazelbuild.github.io/rules_rust/crate_universe_workspace.html#dependencies-api)) commonly allow the
Cargo.toml files to be the single source of truth for dependencies.
Since these macros come from the generated repository, the dependency labels,
alias definitions, and editions they return will automatically update BUILD targets. In your BUILD files,
you use these macros for a Rust library as shown below:

```python
load("@crates//:defs.bzl", "aliases", "all_crate_deps", "crate_edition")
load("@rules_rust//rust:defs.bzl", "rust_library", "rust_test")

rust_library(
    name = "lib",
    aliases = aliases(),
    edition = crate_edition(),
    deps = all_crate_deps(
        normal = True,
    ),
    proc_macro_deps = all_crate_deps(
        proc_macro = True,
    ),
)

rust_test(
    name = "unit_test",
    crate = ":lib",
    aliases = aliases(
        normal_dev = True,
        proc_macro_dev = True,
    ),
    edition = crate_edition(),
    deps = all_crate_deps(
        normal_dev = True,
    ),
    proc_macro_deps = all_crate_deps(
        proc_macro_dev = True,
    ),
)
```

For a Rust binary that does not depend on any macro, use the following configuration
in your build file:

```python
rust_binary(
    name = "bin",
    srcs = ["src/main.rs"],
    edition = crate_edition(),
    deps = all_crate_deps(normal = True),
)
```

The first build resolves the workspace and writes the lockfiles. See [Lockfiles](#lockfiles)
for what each file holds and how dependencies are repinned.

### Dependency modules

A module consumed as a dependency declares its repositories the same way. With `from_cargo`
the module ships its `Cargo.lock`. The consumer uses the module's `cargo-bazel-lock.json` as
it is when one is shipped and readable, and otherwise resolves the repository itself as Cargo
would from the `Cargo.lock`. Either way the consumer reads files of the module, so its archive
is fetched once per module version, as building any of its targets would.

A `from_specs` repository with neither `lockfile` nor `cargo_lockfile` has every input in
`MODULE.bazel`, which Bazel reads from the registry, so a consumer resolves it without
fetching the module's archive. This suits modules which exist to provide crates. Pin exact
versions in such specs, as the consumer resolves the rest.

What decides the versions of a dependency module's repository, first match wins:

| The module ships | Source of truth |
| --- | --- |
| A `lockfile` this version of rules_rust can read | The `lockfile`, as shipped. It is not compared with the module's manifests, specs or `Cargo.lock`, so one which is out of date with them is still what gets built. Updating it is up to the module. |
| A `cargo_lockfile`, and no `lockfile` or one which cannot be read | The `Cargo.lock`. The consumer resolves from it and keeps the result in its own facts. |
| Neither | The newest versions satisfying the module's requirements when the consumer resolves, kept in the consumer's facts. A warning says so, as two consumers may resolve different versions. |

The root module's annotations still apply to a repository whichever row it falls in, as
annotations are not part of a lockfile.

Crates are shared between repositories after each one is resolved, see
[Architecture](#architecture), and sharing never changes a version. Where a dependency
module's source of truth pins a different version of a crate than another module resolved,
or the same version with different features, both are built.

### Direct Dependencies

In cases where Rust targets have heavy interactions with other Bazel targets ([Cc](https://docs.bazel.build/versions/main/be/c-cpp.html), [Proto](https://rules-proto-grpc.com/en/4.5.0/lang/rust.html),
etc.), maintaining Cargo.toml files may have diminishing returns as things like rust-analyzer
begin to be confused about missing targets or environment variables defined only in Bazel.
In situations like this, it may be desirable to have a "Cargo free" setup. You find an example in the in the [example folder](https://github.com/bazelbuild/rules_rust/tree/main/examples/hello_world_no_cargo).

crates_repository supports this through the packages attribute,
as shown below.

```python
crate = use_extension("@rules_rust//crate_universe:extensions.bzl", "crate")

crate.spec(package = "serde", features = ["derive"], version = "1.0")
crate.spec(package = "serde_json", version = "1.0")
crate.spec(package = "tokio", default_features = False, features = ["macros", "net", "rt-multi-thread"], version = "1.38")

crate.from_specs()
use_repo(crate, "crates")
```

Consuming dependencies may be more ergonomic in this case through the aliases defined in the new repository.
In your BUILD files, you use direct dependencies as shown below:

```python
rust_binary(
    name = "bin",
    crate_root = "src/main.rs",
    srcs = glob([
        "src/*.rs",
    ]),
    deps = [
        # External crates
        "@crates//serde",
        "@crates//serde_json",
        "@crates//tokio",
    ],
    visibility = ["//visibility:public"],
)
```

Notice, direct dependencies do not need repining.
Only a cargo workspace needs updating whenever the underlying Cargo.toml file changed.

### Annotations

An annotation changes how a crate is built, not what resolves. It applies to
every crate whose name is its `crate` and whose version is its `version`
exactly or satisfies it as a semver requirement; `version` defaults to `*`,
every version including prereleases, and `crate = "*"` names every crate.

Its `repositories` are its scope. Without any, it applies to every repository
of the module declaring it, and the root module's to every repository of
every module, so the root decides how a crate is built wherever a dependency
resolved it. Naming repositories narrows it to those, which must be the
declaring module's.

When several match one crate they merge. Lists and globs union, maps such as
`rustc_env` union by key, `additive_build_file_content` concatenates, and
`disable_pipelining` holds if any sets it. A key set twice, or any other
field, goes to the first annotation to set it in this order.

In a repository of a dependency module:

1. the root module's annotation without `repositories`
2. the dependency's annotation naming the repository
3. the dependency's annotation without `repositories`

In a repository of the root module:

1. the annotation naming the repository
2. the annotation without `repositories`

`crates_repository` and `crates_vendor` have one scope, their own
`annotations`.

An annotation applies to its scope without knowing what each repository
resolves, so matching no crate of one repository among several is fine;
matching none of any repository it applies to is dead and fails the build.

An annotation applies when a repository is rendered, not when it is pinned:
changing one never repins, a lockfile holds none, and a dependency module's
lockfile serves under any root. The labels an annotation names, in `patches`,
`deps`, `build_script_data` and the like, resolve in the module declaring it.
A target which only exists inside the crate's repository, such as one an
`additive_build_file` declares, goes in the `_str` form of the attribute,
`deps_str = [":foo"]`. A string references a label by a name given in
`labels`: with `labels = {"@openssl//:install": "openssl"}`,
`build_script_env = {"OPENSSL_DIR": "$(execpath @{openssl})"}`.

### License metadata

Every generated crate declares its identity and license through the
[`package_metadata`](https://github.com/bazel-contrib/supply-chain) module: a `package_metadata`
with the crate's `purl`, `pkg:cargo/<name>@<version>`, which every target of the crate carries as
its package's default, and a `license` attribute with the SPDX kind of its license and its
license text when it ships one. Tools which gather metadata over a dependency graph, such as
SBOM generators, see them without configuration. Each hub subpackage aliases both next to the
crate, so `@crates//serde:license` and `@crates//serde:package_metadata` name serde's. The
module records one license per package, so a crate offered under a choice of licenses is
recorded under the first of them `package_metadata` has a kind for.
The rules load and the license kinds resolve through `@rules_rust`, so a module holding
generated BUILD files, a path crate's or a vendored tree's, needs no dependency of its own.
`render_config(generate_rules_license_metadata = False)` turns this off; `crates_vendor` keeps
opting in.

### Binary Dependencies

A crate which ships only binaries, `bindgen-cli` or `cargo-machete` for example, is declared
like any other dependency, in `Cargo.toml` or as a `crate.spec`, and `gen_binaries` or
`gen_all_binaries` on its annotation renders its binaries. `cargo metadata` drops such a crate
for having no library target, so crate_universe reads it back from the source Cargo already
downloaded. No nightly toolchain is needed. The crate must come from a registry; git and path
sources are not supported.

```python
bindeps = use_extension("@rules_rust//crate_universe:extensions.bzl", "crate")

bindeps.spec(package = "cargo-machete", version = "0.7.0")
bindeps.annotation(crate = "cargo-machete", gen_all_binaries = True)

bindeps.from_specs(
  name = "bindeps",
)

use_repo(bindeps, "bindeps")
```

Each binary is a target of the hub, to run or to depend on from a rule:

```bash
bazel run @bindeps//cargo-machete__cargo-machete
```

Cargo's unstable [artifact dependencies](https://doc.rust-lang.org/nightly/cargo/reference/unstable.html#artifact-dependencies),
`artifact = "bin"` on a spec or in `Cargo.toml`, are supported as well, for a build script or a
library which needs the binary of another package. `-Zbindeps` needs a nightly Cargo, see
Nightly Cargo below.

Notice, direct dependencies do not need repining.
Only a cargo workspace needs updating whenever the underlying Cargo.toml file changed.

### Nightly Cargo

Resolving runs the Cargo of the host's stable toolchain, whichever toolchains are registered,
and evaluates `cfg(...)` dependencies against what that Rust release's `rustc --print=cfg` prints,
read from the tables of the [`rustc-cfgs`](https://crates.io/crates/rustc-cfgs) crate rather than
from a compiler, so no rustc is fetched to resolve or to check a lockfile. Each lockfile records
the release and the digest of the values, so a toolchain update repins only when the values its
rustc prints changed. A workspace which uses unstable Cargo features, `cargo-features = [...]` in a manifest, an
`[unstable]` table in its Cargo config or `artifact` dependencies, needs a nightly Cargo. The
root module registers a nightly toolchain and names its Cargo with `crate.host_tools`. The
repository is named after the host platform and the channel,
`rust_<os>_<arch>__<channel>__cargo`, and `use_repo` makes it visible:

```python
rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(
    edition = "2021",
    versions = ["1.99.1", "nightly/2026-11-01"],
)
use_repo(rust, "rust_linux_x86_64__nightly__cargo", "rust_toolchains")

crate = use_extension("@rules_rust//crate_universe:extensions.bzl", "crate")
crate.host_tools(cargo = "@rust_linux_x86_64__nightly__cargo//:bin/cargo")
```

`cargo-bazel` passes `-Zbindeps` to a nightly Cargo; other `-Z` flags go in the `[unstable]`
table of a hub's `cargo_config`. Builds keep using the stable toolchain unless
`--@rules_rust//rust/toolchain/channel=nightly` selects the nightly one.

Only the root module may name the Cargo, and it resolves every hub, since resolving runs on the
root's machine. A dependency module's `host_tools` is ignored and a hub without a lockfile is
resolved by the root module's Cargo, so a module needing a nightly Cargo must ship a lockfile.
The repository is per host platform and only fetched when a hub is repinned, so with a lockfile
every other host stays off the nightly Cargo; repinning from another platform means naming that
platform's repository.

### Offline builds

A release publishes a `cargo-bazel` binary per platform, and the `crate`
extension runs the host's when it evaluates. Each is a repository, so
`bazel fetch --all` collects every platform's binary along with the crate
sources and toolchains a module needs. A repository cache or vendor
directory filled that way serves a machine of any supported platform
without network access, and without anything specific to rules_rust.

### Vendored Dependencies

In some cases, it is require that all external dependencies are vendored, meaning downloaded
and stored in the workspace. This helps, for example, to conduct licence scans, apply custom patches,
or to ensure full build reproducibility since no download error could possibly occur.
You find a complete example in the in the [example folder](https://github.com/bazelbuild/rules_rust/tree/main/examples/all_deps_vendor).

For the setup, you need to add the skylib in addition to the rust rules to your `MODULE.bazel`.

```python
module(
    name = "deps_vendored",
    version = "0.0.0"
)
###############################################################################
# B A Z E L  C E N T R A L  R E G I S T R Y # https://registry.bazel.build/
###############################################################################
# https://github.com/bazelbuild/bazel-skylib/releases/
bazel_dep(name = "bazel_skylib", version = "1.8.2")

# https://github.com/bazelbuild/rules_rust/releases
bazel_dep(name = "rules_rust", version = "0.76.2")

###############################################################################
# T O O L C H A I N S
###############################################################################

# Rust toolchain
RUST_EDITION = "2021"
RUST_VERSION = "1.80.1"

rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(
    edition = RUST_EDITION,
    versions = [RUST_VERSION],
)
use_repo(rust, "rust_toolchains")
register_toolchains("@rust_toolchains//:all")

###############################################################################
# R U S T  C R A T E S
###############################################################################
crate = use_extension("@rules_rust//crate_universe:extensions.bzl", "crate")
```

Note, it is important to load the crate_universe rules otherwise you will get an error
as the rule set is needed in the vendored target.

Assuming you have a package called `basic` in which you want to vendor dependencies,
then you create a folder `basic/3rdparty`. The folder name can be arbitrary,
but by convention, its either thirdparty or 3rdparty to indicate vendored dependencies.
In the 3rdparty folder, you add a target crates_vendor to declare your dependencies to vendor.
In the example, we vendor a specific version of bzip2.

```python
load("@rules_rust//crate_universe:defs.bzl", "crate", "crates_vendor")

crates_vendor(
    name = "crates_vendor",
    annotations = {
        "bzip2-sys": [crate.annotation(
            gen_build_script = True,
        )],
    },
    cargo_lockfile = "Cargo.Bazel.lock",
    generate_build_scripts = False,
    mode = "remote",
    packages = {
        "bzip2": crate.spec(
            version = "=0.3.3",
        ),
    },
    repository_name = "basic",
    tags = ["manual"],
)
```

Next, you have to run `Cargo build` to generate a Cargo.lock file with all resolved dependencies.
Then, you rename Cargo.lock to Cargo.Bazel.lock and place it inside the `basic/3rdparty` folder.

At this point, you have the following folder and files:

```
basic
    |-- 3rdparty
    |   |-- BUILD.bazel
    |   |-- Cargo.Bazel.lock
```

Now you can run the `crates_vendor` target:

`bazel run //basic/3rdparty:crates_vendor`

This generates a crate folders with all configurations for the vendored dependencies.

```
basic
    |-- 3rdparty
    |   |-- cratea
    |   |-- BUILD.bazel
    |   |-- Cargo.Bazel.lock
```

Suppose you have an application in `basic/src` that is defined in `basic/BUILD.bazel` and
that depends on a vendored dependency. You find a list of all available vendored dependencies
in the BUILD file of the generated folder: `basic/3rdparty/crates/BUILD.bazel`
You declare a vendored dependency in you target as following:

```python
load("@rules_rust//rust:defs.bzl", "rust_binary")

rust_binary(
    name = "hello_sys",
    srcs = ["src/main.rs"],
    deps = ["//basic/3rdparty/crates:bzip2"],
    visibility = ["//visibility:public"],
)
```
Note, the vendored dependency is not yet accessible because you have to define first
how to load the vendored dependencies. For that, you first create a file `sys_deps.bzl`
and add the following content:

```python
# rename the default name "crate_repositories" in case you import multiple vendored folders.
load("//basic/3rdparty/crates:defs.bzl", basic_crate_repositories = "crate_repositories")

def sys_deps():
    # Load the vendored dependencies
    basic_crate_repositories()
```

This is straightforward, you import the generated crate_repositories from the crates folder,
rename it to avoid name clashes in case you import from multiple vendored folders, and then
just load the vendored dependencies.

In a WORKSPACE configuration, you would just load and call sys_deps(), but in a MODULE configuration, you cannot do that.
Instead, you create a new file `WORKSPACE.bzlmod` and add the following content.

```python
load("//:sys_deps.bzl", "sys_deps")
sys_deps()
```

Now, you can build the project as usual.

There are some more examples of using crate_universe with bzlmod in the [example folder](https://github.com/bazelbuild/rules_rust/blob/main/examples/).


## Lockfiles

Three files can pin a `crate_universe` repository. Each has one job.

| File | Attribute | Owner | What it holds |
| --- | --- | --- | --- |
| `Cargo.lock` | `cargo_lockfile` | Cargo | The exact version and checksum of every crate. This is the only file which decides which crates are used. |
| `cargo-bazel-lock.json` | `lockfile` | `crate_universe` | What Cargo resolved from the manifests and the `Cargo.lock`: every crate's targets, features and dependencies per platform, and a checksum of the inputs it was made from. It decides nothing, it saves running Cargo again. |
| `MODULE.bazel.lock` | none | Bazel | Bazel's own lockfile. `crate_universe` stores facts in it, where Bazel has them (Bazel 9): the resolution of a repository without a `lockfile`, or the checksum of the `lockfile` of one which has it. |

### `Cargo.lock`

Set `cargo_lockfile` on every repository. It can be the `Cargo.lock` Cargo itself uses for
the workspace, so that `cargo` and Bazel build the same versions. It is read whenever
dependencies are resolved and written back when resolving changed it, unless
`skip_cargo_lockfile_overwrite` is set. Without one nothing holds versions from one
resolution to the next, and each takes the newest versions the manifests allow.

### `cargo-bazel-lock.json`

A build whose `lockfile` matches its inputs renders the repository from it and never runs
Cargo. On a hub of 186 crates the check takes about 20 ms where resolving takes about 3 s.
Whether to have one depends on where the module is used:

| Situation | `lockfile` |
| --- | --- |
| A module other modules depend on | Required. Consumers use it as it is and cannot regenerate it. |
| Bazel without facts (Bazel 7), also when testing against several Bazel versions | Set it. Without one dependencies are resolved on every evaluation of the extension. |
| `crates_repository` under `WORKSPACE` | Set it, for the same reason. |
| A root module only built with a Bazel which has facts | Leave it out. The same content is kept in `MODULE.bazel.lock`, a line per crate, and there is one file fewer to commit. |

The file is generated. Never edit it by hand, a lockfile whose content does not match its
checksum is an error.

### `MODULE.bazel.lock`

Nothing is configured for this file, it is used when Bazel maintains it. Commit it together
with the other two: it is what lets `--lockfile_mode=error` notice that a lockfile was not
regenerated, see [Lockfile modes](#lockfile-modes). A repository without a `lockfile` keeps
its whole resolution here, and with `--lockfile_mode=error` Bazel fails the build when that
resolution would change. Bazel 7 records nothing here for `crate_universe`.

### Repinning

Repinning is resolving dependencies again and writing the lockfiles. There are three
occasions for it.

A manifest, an annotation or another input of the resolution changed. Only changes which
affect resolution count: editing a description, a `[[bin]]`, lints or profiles needs
nothing. Versions already in the `Cargo.lock` are kept.

- With `lockfile_mode = "auto"` in a Bazel which has facts, and for repositories without a
  `lockfile`, there is nothing to run. The next `bazel build`, `bazel mod deps` or
  `bazel mod tidy` regenerates the lockfiles and says so. Commit the files which changed.
- Elsewhere the build fails saying the lockfile is out of date. Run the command below and
  commit the files which changed.

```shell
CARGO_BAZEL_REPIN=true bazel mod deps
```

Newer versions of crates are wanted and no manifest changed. Either run `cargo update`
against the same `Cargo.lock`, which the next build treats like a changed manifest, or
choose what to update with the value of `CARGO_BAZEL_REPIN`:

| Value | Cargo command |
| --- | --- |
| Any of [`true`, `1`, `yes`, `on`, `workspace`] | `cargo update --workspace` |
| Any of [`full`, `eager`, `all`] | `cargo update` |
| `package_name` | `cargo update --package package_name` |
| `package_name@1.2.3` | `cargo update --package package_name@1.2.3` |
| `package_name@1.2.3=4.5.6` | `cargo update --package package_name@1.2.3 --precise=4.5.6` |

The lockfiles do not exist yet. Create the `Cargo.lock` and, if one is used, the `lockfile`
as empty files, since both attributes are labels of files which must exist. Then build
where lockfiles are regenerated automatically, or run the command above elsewhere.

Three things to know about `CARGO_BAZEL_REPIN`:

- Bazel evaluates the extension again when the variable's value differs from the last
  evaluation. The same command run twice in a row repins once.
- It repins every repository of the root module. `CARGO_BAZEL_REPIN_ONLY` takes a
  comma-delimited list of repository names to limit it.
- It never touches the lockfiles of other modules. Those are updated in the module which
  owns them.

Do not set `CARGO_BAZEL_REPIN` on CI. CI checks that what was committed is current, with
`--lockfile_mode=error` or `CARGO_BAZEL_LOCKFILE_MODE=error` as described next.

### Lockfile modes

`lockfile_mode` on `from_cargo` and `from_specs` says what happens when a `lockfile` no
longer matches its inputs. A change is only noticed when it affects resolution: a
dependency, a feature, a patch, an annotation or the `Cargo.lock`. Editing a description,
a `[[bin]]`, lints or profiles needs no repin.

| Mode | Behavior |
| --- | --- |
| `error` | The build fails with instructions to repin. |
| `update` | The lockfile is regenerated in place with a notice, but only when its recorded `inputs` say what changed. One which is out of date for no recorded reason, or was edited by hand, is an error. |
| `auto` (default) | `update` where module extensions have facts, as in Bazel 9. `error` elsewhere, as in Bazel 7 and for `crates_repository`. |

Where module extensions have facts, the checksum of a root module's `lockfile` is recorded
in `MODULE.bazel.lock`. Changing a manifest and building updates both files, as do
`bazel mod deps` and `bazel mod tidy`, and they are committed together. CI needs nothing
more than Bazel's own flag to catch a manifest which changed without them:

```text
common:ci --lockfile_mode=error
```

That build fails with `the extension ... has changed its facts` when the lockfile had to
be regenerated, or when the new lockfile was committed without the new `MODULE.bazel.lock`.

`CARGO_BAZEL_LOCKFILE_MODE` overrides the mode for every repository. It is needed in
these cases:

- `CARGO_BAZEL_LOCKFILE_MODE=error` on a CI which keeps no `MODULE.bazel.lock` or does not
  run with `--lockfile_mode=error`, where nothing else would fail a regenerated lockfile.
- `CARGO_BAZEL_LOCKFILE_MODE=error` to catch a new `MODULE.bazel.lock` committed with an old
  `lockfile`. Bazel sees the facts it expects there, so the build passes and repins every time.
- `CARGO_BAZEL_LOCKFILE_MODE=update` to regenerate automatically where `auto` is `error`.
  Nothing detects an uncommitted update there, so leave it unset on CI.

Lockfiles of other modules are never regenerated in any mode.

## Architecture

What the `crate` extension declares, and how the repositories refer to each
other. When the renderer or the extension changes what is declared, this
section changes with it.

Every `crate.from_cargo` or `crate.from_specs` tag declares one hub, a
repository whose files only point at crates. The crates themselves live in
repositories pooled across every hub of the build. A crate's repository is
named after the crate and a hash of its closure, everything which shapes its
BUILD file, so two hubs which resolved the same `serde` with the same features
and dependencies share one repository and compile it once.

```text
consumer BUILD file         hub, one per tag            pooled, shared by every hub

deps = ["@crates//serde"] -> @crates//serde (alias) ----> @serde-1.0.229-f362ca40f0//:serde
                                                            deps -> @serde_derive-1.0.229-<closure>
"@crates//clap__clap" -----> @crates//clap__clap (alias) -> @clap-4.5.37-<closure>//:clap__bin
```

### The hub

| File | Contents |
| --- | --- |
| `BUILD.bazel` | `exports_files` for the module files, a `:srcs` filegroup and, unless `incompatible_no_root_alias_targets` is set, an `alias` per crate, so `@hub//:name` works alongside `@hub//name`. |
| `crates.bzl` | The dependency macros, `aliases()`, `all_crate_deps()`, `crate_deps()` and `crate_edition()`, keyed by the workspace member calling them. |
| `defs.bzl` | Deprecated. Re-exports the macros of `crates.bzl`. |
| `<crate>/BUILD.bazel` | One subpackage per crate a workspace member depends on, holding an `alias` to the crate's library target in its pooled repository, plus aliases to its `package_metadata` and `license` targets. `aliases()` renames resolve through these. |
| `<crate>__<bin>/BUILD.bazel` | One subpackage per binary of a crate with `gen_binaries`, aliasing the `rust_binary`. |

### A pooled crate repository

Named `<name>-<version>-<closure>`. Its `BUILD.bazel` is rendered from the
crate's resolved context, with the annotations which apply to it, under a
configuration which names no hub, so equal closures render identically
whichever hub produced them. The closure covers that context, the closures of
the crate's dependencies and the render settings which reach a crate's BUILD
file. Those settings, `platforms_template` and `generate_cargo_toml_env_vars`,
describe the whole build, so the root module sets them once with
`render_config(repositories = ["*"])`.

The repository rule follows the crate's source:

| Source | Repository rule |
| --- | --- |
| A registry | `crate_archive`, which downloads like `http_archive` and reads the crate's manifest once, when the crate is fetched. |
| Git | `git_repository` |
| A path | `local_crate_mirror`, which copies the workspace directory and adds the rendered BUILD file. |

`crates_repository` and `crates_vendor` render the same hub files but their own
crate repositories, named `<hub>__<name>-<version>`, since there is no module
extension to pool across. Local vendoring, `crates_vendor(mode = "local")`,
writes the crates' sources and BUILD files into the workspace in place of
repositories.
"""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:structs.bzl", "structs")
load("@bazel_tools//tools/build_defs/repo:git.bzl", "git_repository")
load(
    "//crate_universe/private:common_utils.bzl",
    "LOCKFILE_MODES",
    "LOCKFILE_MODE_DOC",
    "is_within_workspace",
    "new_cargo_bazel_fn",
    "sanitize_label_injections",
)
load("//crate_universe/private:crate.bzl", _crate_universe_crate = "crate")
load("//crate_universe/private:crate_archive.bzl", "crate_archive")
load(
    "//crate_universe/private:crates_vendor.bzl",
    "CRATES_VENDOR_ATTRS",
    "crates_vendor_remote_repository",
    "generate_config_file",
    "generate_splicing_manifest",
)
load(
    "//crate_universe/private:generate_utils.bzl",
    "CRATES_REPOSITORY_ENVIRON",
    "determine_repin",
    "execute_generator",
    "lockfile_is_readable",
    generate_render_config = "render_config",
)
load("//crate_universe/private:generator.bzl", "host_cargo_bazel")
load("//crate_universe/private:local_crate_mirror.bzl", "local_crate_mirror")
load(
    "//crate_universe/private:splicing_utils.bzl",
    "splice_workspace_manifest",
    generate_splicing_config = "splicing_config",
)
load("//crate_universe/private:urls.bzl", "CARGO_BAZEL_URLS")
load("//rust/platform:triple.bzl", "get_host_triple")
load("//rust/platform:triple_mappings.bzl", "SUPPORTED_PLATFORM_TRIPLES", "system_to_binary_ext")

# buildifier: disable=bzl-visibility
load("//rust/private:repositories.bzl", "DEFAULT_TOOLCHAIN_TRIPLES", "RUST_VERSIONS_REPOSITORY_NAME", "host_cargo_repository_name")

# The key, among the extension's facts, of the checksum of a hub's `lockfile`.
_LOCKFILE_CHECKSUM_FACT = "{} lockfile checksum"

_OPT_BOOL_VALUES = {
    "auto": None,
    "off": False,
    "on": True,
}

def _annotations_for_repo(global_annotations, module_annotations, repo_specific_annotations, is_root):
    """The annotations which apply to a repository, each with the scope it was declared in.

    The generator merges them by scope: lists union, and for a field set in
    several the root module's annotation wins in another module's repository,
    then the one naming the repository, then the module's own without
    `repositories`.

    Args:
        global_annotations (dict): The root module's annotations without `repositories`, keyed by crate.
        module_annotations (dict): The annotations of the repository's own module, keyed by crate.
        repo_specific_annotations (dict): The annotations naming this repository, keyed by crate.
        is_root (bool): Whether the root module declares the repository, in which case
            `global_annotations` are its own.

    Returns:
        list: `struct(crate, scope, annotation)` entries, see `compile_config`.
    """
    scoped = [
        ("repository", repo_specific_annotations),
        ("root" if is_root else "override", global_annotations),
    ]
    if not is_root:
        scoped.append(("module", module_annotations))
    entries = []
    for scope, annotations in scoped:
        for crate, values in (annotations or {}).items():
            for annotation in values:
                entries.append(struct(crate = crate, scope = scope, annotation = annotation))
    return entries

# Defaults the extension sets differently from `render_config()`. Generated BUILD
# files reach the `package_metadata` rules and kinds through rules_rust's own
# dependency, so license metadata costs the module nothing. `crates_vendor`
# keeps opting in, as vendored trees are regenerated by hand.
_EXTENSION_RENDER_DEFAULTS = {
    "generate_rules_license_metadata": True,
}

def _render_defaults():
    """The render settings of an extension hub before any `render_config` tag.

    Returns:
        dict: `render_config()`'s values with `_EXTENSION_RENDER_DEFAULTS` applied.
    """
    return json.decode(generate_render_config()) | _EXTENSION_RENDER_DEFAULTS

# Render settings which describe the whole build. They reach every crate's BUILD
# file, so they must agree across hubs for crates to be shared and must match the
# platforms the build registers. The root module sets them with
# `render_config(repositories = ["*"])`.
_BUILD_WIDE_RENDER_SETTINGS = [
    "generate_cargo_toml_env_vars",
    "generate_rules_license_metadata",
    "platforms_template",
]

def _is_global(tag):
    return list(tag.repositories) == ["*"]

def _canonical_platforms_template(template):
    """Rewrites `platforms_template` so it resolves the same way from every generated repository.

    The template is written verbatim into the BUILD files of hubs and pooled crates, whose
    repository mapping is rules_rust's, not the root module's. A label of the main repository
    (`//platforms:{triple}`) therefore has to be spelled with its canonical, empty repository name,
    and `@rules_rust//...` is resolved through rules_rust's own mapping.

    Args:
        template (str): The template as the root module wrote it.

    Returns:
        str: The template with a canonical repository.
    """

    # buildifier: disable=canonical-repository
    if template.startswith("@@"):
        return template
    if template.startswith("//"):
        # buildifier: disable=canonical-repository
        return "@@" + template
    if template.startswith("@rules_rust//"):
        placeholder = "__triple__"
        return str(Label(template.replace("{triple}", placeholder))).replace(placeholder, "{triple}")
    fail(("`platforms_template` `{}` cannot be resolved from the repositories crate_universe generates. " +
          "Point it at a package of the main repository (`//platforms:{{triple}}`) or use a canonical " +
          # buildifier: disable=canonical-repository
          "label (`@@...`).").format(template))

def _collect_build_wide_render_config(module_ctx):
    """The build-wide render settings, from the root module's global `render_config`.

    Args:
        module_ctx (module_ctx): The module extension's context.

    Returns:
        dict: The values of `_BUILD_WIDE_RENDER_SETTINGS`, defaults when the root sets none.
    """
    defaults = _render_defaults()
    settings = {name: defaults[name] for name in _BUILD_WIDE_RENDER_SETTINGS}

    global_tags = []
    for mod in module_ctx.modules:
        for tag in mod.tags.render_config:
            if not _is_global(tag):
                continue
            if not mod.is_root:
                fail("`render_config(repositories = [\"*\"])` may only be used by the root module, not by `{}`.".format(mod.name))
            global_tags.append(tag)
    if len(global_tags) > 1:
        fail("Only one `render_config(repositories = [\"*\"])` is allowed.")
    for tag in global_tags:
        settings.update({name: getattr(tag, name) for name in _BUILD_WIDE_RENDER_SETTINGS})
    settings["platforms_template"] = _canonical_platforms_template(settings["platforms_template"])
    return settings

def _collect_render_config(module, repository, build_wide):
    """Collect the render_config for the given crate_universe module.

    Args:
        module (StarlarkBazelModule): The current `crate` module.
        repository (str): The name of the repository to collect the config for.
        build_wide (dict): The build-wide settings, see `_collect_build_wide_render_config`.

    Returns:
        dict: The rendering config to use.
    """

    defaults = _render_defaults()
    config = None
    for raw_config in module.tags.render_config:
        # Global configs carry the build-wide settings and nothing else.
        if _is_global(raw_config):
            continue

        # if the repositories is empty we apply the config to all repositories
        # otherwise we filter for the requested repositories
        if raw_config.repositories and repository not in raw_config.repositories:
            continue

        # The build-wide settings are the root's to make, for every hub at once.
        for name in _BUILD_WIDE_RENDER_SETTINGS:
            if getattr(raw_config, name) != defaults[name]:
                if module.is_root:
                    fail(("`render_config.{}` applies to the whole build. Set it on a " +
                          "`render_config(repositories = [\"*\"])` in `{}`.").format(name, module.name))

                # buildifier: disable=print
                print(("WARN: `render_config.{}` set by module `{}` is ignored; the root module " +
                       "decides it for the whole build.").format(name, module.name))

        if config:
            fail("Multiple render configs provided for module `{}`. Only 1 is allowed.".format(
                module.name,
            ))

        config_kwargs = {attr: getattr(raw_config, attr) for attr in dir(raw_config)}

        if "repositories" in config_kwargs:
            config_kwargs.pop("repositories")

        if "default_alias_rule_bzl" in config_kwargs:
            default_alias_rule_bzl = config_kwargs.pop("default_alias_rule_bzl")
            if default_alias_rule_bzl:
                config_kwargs["default_alias_rule"] = str(default_alias_rule_bzl)

        if "default_alias_rule_name" in config_kwargs:
            config_kwargs["default_alias_rule"] = "{}:{}".format(
                config_kwargs.get("default_alias_rule", ""),
                config_kwargs.pop("default_alias_rule_name"),
            ).lstrip(":")

        # bzlmod doesn't allow passing `None` as a default parameter to indicate a value was
        # not provided. So for backward compatibility, certain empty values are assumed to be
        # not provided and thus are converted explicitly to `None`.
        for null_defaults in ["vendor_mode", "regen_command", "default_package_name"]:
            if config_kwargs[null_defaults] == "":
                config_kwargs[null_defaults] = None

        config = json.decode(generate_render_config(**config_kwargs))

    if not config:
        config = defaults

    if not config["regen_command"]:
        config["regen_command"] = "bazel mod show_repo '{}'".format(module.name)

    config.update(build_wide)

    # The repositories declared here read a crate's manifest when the crate is
    # fetched, see `crate_archive` (with `read_manifest = True` when
    # `generate_cargo_toml_env_vars` or `generate_rules_license_metadata` is
    # enabled): no action extracts Cargo's package variables and the lockfile
    # records neither them nor the license file.
    config["package_env"] = "repository"

    return config

def _collect_splicing_config(module, repository):
    """Collect the splicing_config for the given crate_universe module.

    Args:
        module (StarlarkBazelModule): The current `crate` module.
        repository (str): The name of the repository to collect the config for.

    Returns:
        dict: The splicing config to use.
    """
    config = None
    for raw_config in module.tags.splicing_config:
        # if the repositories is empty we apply the config to all repositories
        # otherwise we filter for the requested repositories
        if raw_config.repositories and repository not in raw_config.repositories:
            continue

        if config:
            fail("Multiple render configs provided for module `{}`. Only 1 is allowed.".format(
                module.name,
            ))

        config_kwargs = {attr: getattr(raw_config, attr) for attr in dir(raw_config)}

        if "repositories" in config_kwargs:
            config_kwargs.pop("repositories")

        config = json.decode(generate_splicing_config(**config_kwargs))

    if not config:
        config = json.decode(generate_splicing_config())

    return config

def _resolve_hub(
        *,
        module_ctx,
        cargo_bazel_fn,
        new_resolving_cargo_bazel_fn,
        cfg,
        annotations,
        render_config,
        splicing_config,
        lockfile,
        lockfile_mode,
        skip_cargo_lockfile_overwrite,
        strip_internal_dependencies_from_cargo_lockfile,
        is_root,
        cargo_lockfile = None,
        manifests = {},
        packages = {}):
    """Resolves one hub: splices, repins or reuses its lockfile, and returns where to find it.

    Rendering happens afterwards for every hub at once, see `_generate_pool`.

    Args:
        module_ctx (module_ctx): The module context object.
        cargo_bazel_fn (callable): A callback for invoking the `cargo-bazel` binary.
        new_resolving_cargo_bazel_fn (callable): A callback producing a `cargo_bazel_fn` which also
            has the host Rust toolchain. Only called when a resolution is needed.
        cfg (object): The module tag from `from_cargo` or `from_specs`
        annotations (dict): The set of annotation tag classes that apply to this closure, keyed by crate name.
        render_config (dict): The render config to use.
        splicing_config (dict): The splicing config to use.
        lockfile (path): The path to the crate_universe lock file, if one was provided.
        lockfile_mode (str): What to do when the lockfile is out of date, one of `LOCKFILE_MODES`.
        skip_cargo_lockfile_overwrite (bool): Whether to skip writing the cargo lockfile back after resolving.
            You may want to set this if your dependency versions are maintained externally through a non-trivial set-up.
            But you probably don't want to set this.
        strip_internal_dependencies_from_cargo_lockfile (bool): Whether to strip internal dependencies from the cargo lockfile.
            You may want to use this if you want to maintain a cargo lockfile for bazel only.
            Bazel only requires external dependencies to be present in the lockfile.
            By removing internal dependencies, the lockfile changes less frequently which reduces merge conflicts
            in other lockfiles where the cargo lockfile's sha is stored.
        is_root (bool): Whether the module owning this extension call is the workspace's root module.
            A dependency module's lockfile is used as shipped: the digest check is skipped and it is
            never repinned. A dependency module without one is resolved here and the resolution kept
            in the extension's facts.
        cargo_lockfile (path): Path to Cargo.lock, if we have one.
        manifests (dict): The set of Cargo.toml manifests that apply to this closure, if any, keyed by path.
        packages (dict): The set of extra cargo crate tags that apply to this closure, if any, keyed by package name.
    """

    tag_path = module_ctx.path(cfg.name)

    config_file = tag_path.get_child("config.json")
    module_ctx.file(
        config_file,
        executable = False,
        content = generate_config_file(
            module_ctx,
            mode = "remote",
            annotations = annotations,
            generate_build_scripts = cfg.generate_build_scripts,
            supported_platform_triples = cfg.supported_platform_triples,
            repository_name = cfg.name,
            output_pkg = cfg.name,
            workspace_name = cfg.name,
            generate_binaries = cfg.generate_binaries,
            resolver = cfg.resolver,
            render_config = render_config,
            repository_ctx = module_ctx,
        ),
    )

    splicing_manifest = tag_path.get_child("splicing_manifest.json")
    module_ctx.file(
        splicing_manifest,
        executable = False,
        content = generate_splicing_manifest(
            packages = packages,
            splicing_config = splicing_config,
            cargo_config = cfg.cargo_config,
            manifests = manifests,
            manifest_to_path = module_ctx.path,
            cargo_lockfile = cargo_lockfile,
        ),
    )

    # The workspace root when one is explicitly provided.
    if is_root:
        # buildifier: disable=canonical-repository
        nonhermetic_root_bazel_workspace_dir = module_ctx.path(Label("@@//:MODULE.bazel")).dirname
    else:
        # The lookup above needs root to be a package (e.g. a `BUILD.bazel` file in the root). External
        # repos are never treated as part of the workspace (never writing lockfiles or
        # watching paths).
        nonhermetic_root_bazel_workspace_dir = tag_path

    # Files of other repositories are never modified. A `Cargo.lock` from one
    # is used as-is and the resolution must hold to it exactly; a lockfile
    # from one cannot be repinned, so an out of date one is an error.
    # https://github.com/bazelbuild/rules_rust/issues/1738
    if cargo_lockfile and not is_within_workspace(cargo_lockfile, nonhermetic_root_bazel_workspace_dir):
        skip_cargo_lockfile_overwrite = True
    lockfile_is_writable = lockfile == None or is_within_workspace(lockfile, nonhermetic_root_bazel_workspace_dir)

    # Whether the resolution should be recorded in the extension's facts.
    record_fact = False

    # A lockfile shipped by a dependency module is used as it is. Its digest may
    # legitimately differ between rules_rust versions and the file lives in the
    # read-only bzlmod cache, so it is neither checked nor repinned. A dependency
    # module without one is resolved here from its manifests and `Cargo.lock`,
    # and the result is kept in the facts like a root repository without a
    # lockfile.
    if not is_root and lockfile:
        # The lockfile may come from an older or newer rules_rust. One this
        # version cannot read is skipped and the repository is resolved as if
        # the module had shipped none.
        shipped = lockfile_is_readable(
            cargo_bazel_fn = cargo_bazel_fn,
            lockfile_path = lockfile,
            config = config_file,
            splicing_manifest = splicing_manifest,
        )
        if not shipped.readable:
            # buildifier: disable=print
            print(("The lockfile shipped by a dependency module for the crate_universe repository " +
                   "`{}` could not be understood by this version of rules_rust, so the repository's " +
                   "crates were resolved from the module's manifests instead:\n{}").format(cfg.name, shipped.error))
            lockfile = None
    if not is_root and lockfile:
        repin = False
    elif not lockfile and hasattr(module_ctx, "facts"):
        # Without a `lockfile`, the last resolution is kept in the extension's
        # facts, which Bazel persists in `MODULE.bazel.lock`, so it is only
        # redone when its inputs change.
        lockfile = tag_path.get_child("cargo-bazel-lock.json")
        cached = _lockfile_of_fact(module_ctx.facts.get(cfg.name))
        module_ctx.file(lockfile, cached or "")
        record_fact = True
        repin = not cached or determine_repin(
            repository_ctx = module_ctx,
            repository_name = cfg.name,
            cargo_bazel_fn = cargo_bazel_fn,
            lockfile_path = lockfile,
            config = config_file,
            splicing_manifest = splicing_manifest,
            lockfile_mode = "update",
        )
    else:
        repin = not lockfile or determine_repin(
            repository_ctx = module_ctx,
            repository_name = cfg.name,
            cargo_bazel_fn = cargo_bazel_fn,
            lockfile_path = lockfile,
            config = config_file,
            splicing_manifest = splicing_manifest,
            lockfile_mode = lockfile_mode,
            allow_repin = lockfile_is_writable,
        )

    # If re-pinning is enabled, gather additional inputs for the generator
    kwargs = dict()
    if repin:
        if not is_root and cargo_lockfile == None:
            # buildifier: disable=print
            print(("The crate_universe repository `{}` is declared by a dependency module with " +
                   "neither a `lockfile` nor a `cargo_lockfile`, so its crates resolve to the newest " +
                   "versions satisfying its requirements; other consumers of the module may resolve " +
                   "different versions. The module should ship a `Cargo.lock`.").format(cfg.name))
        module_ctx.report_progress("Splicing Cargo workspace for `{}`".format(cfg.name))

        # Generate a top level Cargo workspace and manifest for use in generation
        splice_outputs = splice_workspace_manifest(
            repository_ctx = module_ctx,
            cargo_bazel_fn = new_resolving_cargo_bazel_fn(),
            cargo_lockfile = cargo_lockfile,
            splicing_manifest = splicing_manifest,
            config_path = config_file,
            output_dir = tag_path.get_child("splicing-output"),
            debug_workspace_dir = tag_path.get_child("splicing-workspace"),
            skip_cargo_lockfile_overwrite = skip_cargo_lockfile_overwrite,
            nonhermetic_root_bazel_workspace_dir = nonhermetic_root_bazel_workspace_dir,
            repository_name = cfg.name,
        )

        # If a cargo lockfile was not provided, use the splicing lockfile.
        if cargo_lockfile == None:
            cargo_lockfile = splice_outputs.cargo_lock

        # Create a fallback lockfile to be parsed downstream.
        if lockfile == None:
            lockfile = tag_path.get_child("cargo-bazel-lock.json")
            module_ctx.file(lockfile, "")

        kwargs.update({
            "metadata": splice_outputs.metadata,
        })

        for path_to_track in splice_outputs.extra_paths_to_track:
            # We can only watch paths in our workspace.
            if path_to_track.startswith(str(nonhermetic_root_bazel_workspace_dir)):
                module_ctx.watch(path_to_track)

    paths_to_track_file = tag_path.get_child("paths_to_track.json")
    warnings_output_file = tag_path.get_child("warnings_output.json")
    hub_packages_output_file = tag_path.get_child("hub_packages.json")

    unused_annotations_output_file = tag_path.get_child("unused_annotations.json")

    # Run the generator
    module_ctx.report_progress("Generating crate BUILD files for `{}`".format(cfg.name))
    execute_generator(
        cargo_bazel_fn = cargo_bazel_fn,
        config = config_file,
        splicing_manifest = splicing_manifest,
        lockfile_path = lockfile,
        cargo_lockfile_path = cargo_lockfile,
        repository_dir = tag_path,
        nonhermetic_root_bazel_workspace_dir = nonhermetic_root_bazel_workspace_dir,
        paths_to_track_file = paths_to_track_file,
        warnings_output_file = warnings_output_file,
        hub_packages_output_file = hub_packages_output_file,
        unused_annotations_output_file = unused_annotations_output_file,
        skip_cargo_lockfile_overwrite = skip_cargo_lockfile_overwrite,
        strip_internal_dependencies_from_cargo_lockfile = strip_internal_dependencies_from_cargo_lockfile,
        skip_render = True,
        **kwargs
    )

    paths_to_track = json.decode(module_ctx.read(paths_to_track_file))
    for path in paths_to_track:
        module_ctx.watch(path)

    warnings_output_file = json.decode(module_ctx.read(warnings_output_file))
    for warning in warnings_output_file:
        # buildifier: disable=print
        print("WARN: {}".format(warning))

    # The checksum of a root module's `lockfile` is a fact as well. Bazel fails
    # a `--lockfile_mode=error` build whose facts are not the ones in
    # `MODULE.bazel.lock`, which is how a lockfile regenerated above, because
    # what it was committed with had changed, is caught without more than
    # that flag.
    checksum = None
    if is_root and lockfile and not record_fact and hasattr(module_ctx, "facts"):
        checksum = json.decode(module_ctx.read(lockfile, watch = "no")).get("checksum")

    return struct(
        fact = _fact_of_lockfile(module_ctx.read(lockfile)) if record_fact else None,
        checksum = checksum,
        lockfile = lockfile,
        config = config_file,
        unused_annotations = json.decode(module_ctx.read(unused_annotations_output_file)),
    )

def _generate_pool(module_ctx, cargo_bazel_fn, hubs, read_manifest):
    """Renders the shared crate repositories and every hub's alias layer.

    Crates with equal closures - the same resolved context, dependencies and
    render settings - share one repository whichever hubs they came from, see
    `cargo-bazel pool`. Hubs hold only aliases into those repositories.

    Args:
        module_ctx (module_ctx): The module context object.
        cargo_bazel_fn (callable): A callback for invoking the `cargo-bazel` binary.
        hubs (list): `struct(name, lockfile, config)` for every resolved hub.
        read_manifest (bool): Whether the repositories of registry crates read
            the crate's manifest when fetched: some hub's BUILD files use what
            that provides.
    """
    pool_dir = module_ctx.path("pool")
    hubs_file = pool_dir.get_child("hubs.json")
    module_ctx.file(hubs_file, json.encode([
        {"config": str(hub.config), "lockfile": str(hub.lockfile), "name": hub.name}
        for hub in hubs
    ]))

    module_ctx.report_progress("Pooling crates across {} repositories".format(len(hubs)))
    cargo_bazel_fn(args = ["pool", "--hubs", hubs_file, "--output-dir", pool_dir])

    manifest = json.decode(module_ctx.read(pool_dir.get_child("pool.json")))

    for repo_name, repo in manifest["repositories"].items():
        build_file_content = module_ctx.read(pool_dir.get_child(repo["build_file"]))
        source = repo["repository"]
        if "Http" in source:
            # Replicates functionality in repo_http.j2, with a repository
            # which also reads the crate's manifest.
            source = source["Http"]
            crate_archive(
                name = repo_name,
                read_manifest = read_manifest,
                patch_args = source.get("patch_args", None),
                patch_tool = source.get("patch_tool", None),
                patches = source.get("patches", None),
                remote_patch_strip = 1,
                sha256 = source.get("sha256", None),
                type = "tar.gz",
                urls = [source["url"]],
                strip_prefix = "%s-%s" % (repo["name"], repo["version"]),
                build_file_content = build_file_content,
            )
        elif "Git" in source:
            # Replicates functionality in repo_git.j2
            source = source["Git"]
            kwargs = {}
            for k, v in source["commitish"].items():
                if k == "Rev":
                    kwargs["commit"] = v
                else:
                    kwargs[k.lower()] = v
            git_repository(
                name = repo_name,
                init_submodules = True,
                patch_args = source.get("patch_args", None),
                patch_tool = source.get("patch_tool", None),
                patches = source.get("patches", None),
                shallow_since = source.get("shallow_since", None),
                remote = source["remote"],
                build_file_content = build_file_content,
                strip_prefix = source.get("strip_prefix", None),
                **kwargs
            )
        elif "Path" in source:
            kwargs = {}
            if len(CARGO_BAZEL_URLS) == 0:
                kwargs["generator"] = "@cargo_bazel_bootstrap//:" + _bootstrap_binary(module_ctx)
            local_crate_mirror(
                name = repo_name,
                build_file_content = build_file_content,
                path = source["Path"]["path"],
                **kwargs
            )
        else:
            fail("Invalid repo: expected Http, Git or Path to exist for crate %s-%s, got %s" % (repo["name"], repo["version"], source))

    for hub_name, hub in manifest["hubs"].items():
        hub_dir = pool_dir.get_child("hubs").get_child(hub_name)
        crates_vendor_remote_repository(
            name = hub_name,
            contents = {
                path: module_ctx.read(hub_dir.get_child(path))
                for path in hub["files"]
            },
        )

def _package_to_json(p):
    # Avoid adding unspecified properties.
    # If we add them as empty strings, cargo-bazel will be unhappy.
    return json.encode({
        k: v
        for k, v in structs.to_dict(p).items()
        if v or k == "default_features"
    })

def _bootstrap_binary(module_ctx):
    """The file name of the generator `@cargo_bazel_bootstrap` builds, `cargo-bazel.exe` on Windows.

    Args:
        module_ctx (module_ctx): The module extension's context.

    Returns:
        str: The file name.
    """
    return "cargo-bazel.exe" if "win" in module_ctx.os.name else "cargo-bazel"

def _get_generator(module_ctx, host_triple):
    """Locates the `cargo-bazel` binary which runs on the host.

    Args:
        module_ctx (module_ctx): The rules context object
        host_triple (struct): A triple struct that represents the host.

    Returns:
        path: The path to a `cargo-bazel` binary.
    """
    return host_cargo_bazel(module_ctx, host_triple)

def _collect_host_tools(module_ctx):
    """The Cargo the root module resolves every hub with, if it named one.

    Args:
        module_ctx (module_ctx): The module extension's context.

    Returns:
        struct: `cargo` and `rustc` labels (`rustc` may be `None`), or `None` when
            the downloaded Cargo is to be used.
    """
    tags = []
    for mod in module_ctx.modules:
        for tag in mod.tags.host_tools:
            if not mod.is_root:
                fail(("`crate.host_tools` may only be used by the root module, not by `{}`: resolving " +
                      "runs on the machine running Bazel, whose Cargo is the root module's to choose.").format(mod.name))
            tags.append(tag)
    if len(tags) > 1:
        fail("Only one `crate.host_tools` is allowed.")
    for tag in tags:
        return struct(cargo = tag.cargo, rustc = tag.rustc)
    return None

def _check_cargo_runs(module_ctx, cargo_path):
    """Fails with an explanation when `cargo_path` cannot be executed on this host.

    A Cargo downloaded from the Rust distribution needs the host's dynamic
    loader at its conventional path, which a NixOS host lacks unless `nix-ld`
    provides it. Without this check that surfaces as a loader error from deep
    inside `cargo metadata`.

    Args:
        module_ctx (module_ctx): The module extension's context.
        cargo_path (path): The Cargo about to resolve crates.
    """
    result = module_ctx.execute([cargo_path, "-vV"], timeout = 120)
    if result.return_code != 0:
        fail(("The Cargo at `{}` does not run on this host (exit code {}):\n{}\n" +
              "Resolving crates runs Cargo on the machine running Bazel. A Cargo from the Rust " +
              "distribution needs the host's dynamic loader, which NixOS has only with nix-ld. Give the " +
              "`crate` extension a Cargo built for this host instead, in the root module: " +
              "`crate.host_tools(cargo = \"@<repository>//:bin/cargo\")`, for example a repository " +
              "created by rules_nixpkgs.").format(cargo_path, result.return_code, result.stderr.strip()))

def _host_tools_of(cfg, is_root, host_tools):
    """Which Cargo, and rustc, resolve `cfg`: the root module's choice, as it is the root's machine.

    Args:
        cfg (object): The module tag from `from_cargo` or `from_specs`.
        is_root (bool): Whether the root module declared `cfg`.
        host_tools (struct): The root module's `crate.host_tools`, or `None`.
    Returns:
        struct: `repo`, a hub's `host_tools` repository or `None`, and `tools`, the root's
            `crate.host_tools` or `None`.
    """
    host_tools_repo = cfg.host_tools
    if host_tools_repo and not is_root:
        # buildifier: disable=print
        print(("WARN: `host_tools` of hub `{}` is ignored; the root module decides the Cargo " +
               "that resolves, with `crate.host_tools`.").format(cfg.name))
        host_tools_repo = None
    return struct(repo = host_tools_repo, tools = host_tools)

def _get_rustc(module_ctx, host_triple, host_tools):
    """Where the `rustc --print=cfg` values a hub resolves against, and checks its lockfile with, come from.

    By default the `rustc-cfgs` tables of the stable Rust version the `rust`
    extension registered, which it names in the `rules_rust_versions`
    repository: one small local file under one label on every host, so no
    rustc is fetched. The root module can name a rustc instead, with
    `crate.host_tools` or a hub's `host_tools`, which is then asked for every
    platform.

    Args:
        module_ctx (module_ctx): The module extension's context.
        host_triple (triple): The platform triple for the machine executing this extension.
        host_tools (struct): The hub's tools, see `_host_tools_of`.
    Returns:
        struct: `rustc`, the path of a rustc or `None`, and `version`, the Rust version whose
            tables to read or `None`.
    """
    binary_ext = system_to_binary_ext(host_triple.system)
    if host_tools.repo:
        return struct(rustc = module_ctx.path(host_tools.repo).dirname.get_child("bin/rustc{}".format(binary_ext)), version = None)
    if host_tools.tools and host_tools.tools.rustc:
        return struct(rustc = module_ctx.path(host_tools.tools.rustc), version = None)
    versions = json.decode(module_ctx.read(Label("@{}//:versions.json".format(RUST_VERSIONS_REPOSITORY_NAME))))
    return struct(rustc = None, version = versions["rust"])

def _get_host_cargo(module_ctx, host_triple, host_tools):
    """A helper function to get the path to the host cargo.

    Fetches the repository the Cargo comes from, so only call this when a
    resolution is needed, and checks that the Cargo runs.

    Args:
        module_ctx (module_ctx): The module extension's context.
        host_triple (triple): The platform triple for the machine executing this extension.
        host_tools (struct): The hub's tools, see `_host_tools_of`.
    Returns:
        Path: The path to cargo.
    """
    binary_ext = system_to_binary_ext(host_triple.system)

    if host_tools.repo:
        cargo_path = module_ctx.path(host_tools.repo).dirname.get_child("bin/cargo{}".format(binary_ext))
    elif host_tools.tools:
        cargo_path = module_ctx.path(host_tools.tools.cargo)
    else:
        # Resolving needs only Cargo, as cargo-bazel stands in for rustc. The
        # host's stable Cargo has a repository of its own, which the `rust`
        # extension declares even when no toolchain is registered. `host_triple`
        # is the musl generator triple on Linux, so Cargo is looked up by the
        # platform's own triple.
        cargo_triple = get_host_triple(module_ctx).str
        if cargo_triple not in DEFAULT_TOOLCHAIN_TRIPLES:
            fail(
                ("rules_rust registers no Cargo for the host platform `{}`. Name one with " +
                 "`crate.host_tools(cargo = ...)` in the root module.").format(cargo_triple),
            )
        repo = host_cargo_repository_name(cargo_triple)
        cargo_path = module_ctx.path(Label("@{}//:BUILD.bazel".format(repo))).dirname.get_child("bin/cargo{}".format(binary_ext))

    _check_cargo_runs(module_ctx, cargo_path)
    return cargo_path

def _new_resolving_cargo_bazel_fn(module_ctx, generator, host_triple, cfg, host_tools, rustc):
    """A callback producing a `cargo_bazel_fn` with the host `cargo` for `cfg`.

    The Cargo repository is fetched when the callback runs, so hubs whose
    lockfile is up to date never fetch it.

    Args:
        module_ctx (module_ctx): The module extension's context.
        generator (path): The path to the `cargo-bazel` binary.
        host_triple (triple): The platform triple for the machine executing this extension.
        cfg (object): The module tag from `from_cargo` or `from_specs`.
        host_tools (struct): The hub's tools, see `_host_tools_of`.
        rustc (struct): Where the hub's cfg values come from, see `_get_rustc`.
    Returns:
        callable: A zero-argument function returning a `cargo_bazel_fn`.
    """

    def _new():
        return new_cargo_bazel_fn(
            repository_ctx = module_ctx,
            cargo_bazel_path = generator,
            cargo_path = _get_host_cargo(module_ctx, host_triple, host_tools),
            rustc_path = rustc.rustc,
            rustc_version = rustc.version,
            isolated = cfg.isolated,
        )

    return _new

def _fact_of_lockfile(content):
    """The fact a lockfile is kept as in `MODULE.bazel.lock`.

    Bazel limits a fact's nesting to seven levels and drops its nulls, so the
    lockfile cannot be kept as it is, and as one string it would be a single
    line of the whole resolution, which no diff shows and any two changes to
    the dependencies conflict on. Each entry of a top-level map or list, a
    crate above all, is a string of its own instead, compacted, which Bazel
    writes on a line of its own.

    Args:
        content (str): The content of a `cargo-bazel-lock.json`.

    Returns:
        dict: The fact.
    """
    fact = {}
    for key, value in json.decode(content).items():
        if type(value) == "dict":
            fact[key] = {name: json.encode(entry) for name, entry in value.items()}
        elif type(value) == "list":
            fact[key] = [json.encode(entry) for entry in value]
        elif value != None:
            fact[key] = value
    return fact

def _lockfile_of_fact(fact):
    """The content of the lockfile a fact was made from, see `_fact_of_lockfile`.

    Args:
        fact (dict): A fact of this extension, or None.

    Returns:
        str: The content of a `cargo-bazel-lock.json`, or None for a fact
            another version of the rules wrote in another shape, or none. The
            repository is then resolved again and the fact replaced.
    """
    if type(fact) == "string":
        # The whole lockfile as one string, as rules_rust 0.76.0 wrote it.
        return fact
    if type(fact) != "dict":
        return None
    lockfile = {}
    for key, value in fact.items():
        if type(value) == "dict":
            lockfile[key] = {name: json.decode(entry) for name, entry in value.items()}
        elif type(value) == "list":
            lockfile[key] = [json.decode(entry) for entry in value]
        else:
            lockfile[key] = value
    return json.encode(lockfile)

def _update_annotations(store, crate, version, triples, annotation_select_dict):
    """Insert build-script data/env for each target triple if keys exist."""
    crate_info = store.get(crate)
    if crate_info == None:
        _insert_annotation(store, crate, version, {})
        crate_info = store.get(crate)

    version_info = crate_info.get(version)
    if version_info == None:
        _insert_annotation(store, crate, version, {})
        version_info = crate_info.get(version)

    filtered_annotation_select_dict = _filter_dict(annotation_select_dict)

    # `labels` names targets for the strings of every triple and is never
    # selected on, so it merges into the annotation as a whole.
    version_info.setdefault("labels", {}).update(
        filtered_annotation_select_dict.pop("labels", {}),
    )

    for triple in triples:
        for field, value in filtered_annotation_select_dict.items():
            _insert_select(
                crate,
                version,
                triple,
                version_info,
                field,
                value,
            )

def _annotation_tag_to_dict(annotation_tag):
    """Converts an `annotation` tag into the keyword arguments of `crate.annotation`.

    Args:
        annotation_tag (struct): The tag.

    Returns:
        tuple: The crate name, version, `repositories` and the annotation dict.
    """
    annotation_dict = _resolve_label_attrs(structs.to_dict(annotation_tag))

    repositories = annotation_dict.pop("repositories")
    crate = annotation_dict.pop("crate")
    version = annotation_dict.pop("version")

    # `label_injections` is left on `annotation_dict` so it flows through
    # to the cargo-bazel config JSON. The Rust side reads it during
    # config load and substitutes apparent labels for their canonical
    # form across every string in this annotation, then strips the
    # field. See `crate_universe/src/config/label_injection.rs`.
    annotation_dict["label_injections"] = sanitize_label_injections(
        annotation_dict.pop("label_injections", {}),
    )

    # The crate.annotation function can take in either a list or a bool.
    # For the tag-based method, because it has type safety, we have to
    # split it into two parameters.
    if annotation_dict.pop("gen_all_binaries"):
        annotation_dict["gen_binaries"] = True
    annotation_dict["gen_build_script"] = _OPT_BOOL_VALUES[annotation_dict["gen_build_script"]]

    # Convert the tri-state string values ("auto"/"on"/"off") into the
    # `int` representation understood by `crate.annotation` (`None`, `1`,
    # or `0` respectively).
    for opt_bool_key in (
        "build_script_use_cc_toolchain",
        "build_script_use_default_shell_env",
    ):
        bool_value = _OPT_BOOL_VALUES[annotation_dict[opt_bool_key]]
        if bool_value == None:
            annotation_dict.pop(opt_bool_key)
        else:
            annotation_dict[opt_bool_key] = int(bool_value)

    # Process the override targets for the annotation.
    # In the non-bzlmod approach, this is given as a dict
    # with the possible keys "`proc-macro`, `custom-build`, `lib`, `bin`".
    # With the tag-based approach used in Bzlmod, we run into an issue
    # where there is no dict type that takes a string as a key and a Label as the value.
    # To work around this, we split the override option into four, and reconstruct the
    # dictionary here during processing
    annotation_dict["override_targets"] = dict()
    replacement = annotation_dict.pop("override_target_lib")
    if replacement:
        annotation_dict["override_targets"]["lib"] = str(replacement)

    replacement = annotation_dict.pop("override_target_proc_macro")
    if replacement:
        annotation_dict["override_targets"]["proc-macro"] = str(replacement)

    replacement = annotation_dict.pop("override_target_build_script")
    if replacement:
        annotation_dict["override_targets"]["custom-build"] = str(replacement)

    replacement = annotation_dict.pop("override_target_bin")
    if replacement:
        annotation_dict["override_targets"]["bin"] = str(replacement)

    return crate, version, repositories, annotation_dict

def _scope_of(mod, repositories):
    """Classifies the `repositories` of an annotation tag.

    Args:
        mod (bazel_module): The module which declared the tag.
        repositories (list): The tag's `repositories` attribute.

    Returns:
        str: `"global"` when empty in the root module, `"module"` when empty in another
            module and `"repositories"` otherwise.
    """
    if not repositories:
        return "global" if mod.is_root else "module"
    return "repositories"

def _resolve_label_attrs(annotation_dict):
    """Stringify the label typed attributes of an annotation tag.

    Labels become their canonical form, which is valid from any repository, and
    each `<name>_str` list is folded into `<name>`.

    Args:
        annotation_dict (dict): The attributes of an `annotation` or `annotation_select` tag.

    Returns:
        dict: The same dict with only string valued label attributes.
    """
    for name in _LABEL_LIST_ATTRS:
        annotation_dict[name] = [str(label) for label in annotation_dict[name]] + annotation_dict.pop(name + "_str")
    annotation_dict["labels"] = {str(label): name for label, name in annotation_dict["labels"].items()}
    return annotation_dict

def _insert_annotation(store, crate, version, annotation):
    """Insert `annotation` (dict) into `store[crate][version]`.

    Raises `fail()` if that (crate, version) pair already exists.
    """
    crate_map = store.setdefault(crate, {})  # create nested map if needed

    if version in crate_map:
        fail("Duplicate annotation for crate {} version {}".format(crate, version))

    crate_map[version] = annotation

def _insert_select(crate, version, triple, annotation, field, value):
    """
    Add a per-triple override to annotation[field].

    If annotation[field] is in a list or dict, we wrap that into the common field. Then

    On later calls we just update the existing selects.
    """
    current = annotation.get(field)

    if type(current) == "struct":
        if triple in current.selects:
            fail("Duplicate annotation for crate {} version {} triple {}".format(crate, version, triple))

        current.selects.update({triple: value})
        return

    # `common` cannot be None
    if current == None:
        if type(value) == type(""):
            current = ""
        elif type(value) == type([]):
            current = []
        elif type(value) == type({}):
            current = {}

    annotation[field] = struct(
        common = current,
        selects = {triple: value},
    )

def _create_annotation(version, annotation_dict):
    return _crate_universe_crate.annotation(
        version = version,
        **_filter_dict(annotation_dict)
    )

def _collapse_crate_versions(crates, create = _create_annotation):
    """{crate: {version: annotation}} -> {crate: [annotation,…]}"""
    return {
        crate: [create(version, annotation) for version, annotation in versions.items()]
        for crate, versions in crates.items()
    }

def _collapse_versions(repo_specific, module, create = _create_annotation):
    """
    Return new (repo_specific, module) dicts with versions collapsed.

    repo_specific: {repo: {crate: {version: annotation}}}
    module       : {crate: {version: annotation}}
    """
    new_repo_specific = {
        repo: _collapse_crate_versions(crates, create)
        for repo, crates in repo_specific.items()
    }
    new_module = _collapse_crate_versions(module, create)
    return new_repo_specific, new_module

def _filter_dict(dict):
    return {
        k: v
        for k, v in dict.items()
        # Tag classes can't take in None, but the function requires None
        # instead of the empty values in many cases.
        # https://github.com/bazelbuild/bazel/issues/20744
        if v != "" and v != [] and v != {}
    }

def _crate_impl(module_ctx):
    reproducible = True
    host_triple = get_host_triple(module_ctx, abi = {
        "aarch64-unknown-linux": "musl",
        "x86_64-unknown-linux": "musl",
    })
    generator = _get_generator(module_ctx, host_triple)

    all_repos = []

    # Annotations the root module declares without `repositories`, which apply
    # to every crate repository of every module. The root module is always
    # first in `module_ctx.modules`, so these are complete before any other
    # module's repositories are generated.
    global_annotations = {}

    # The resolutions of root repositories without a `lockfile`, keyed by name,
    # and the checksums of the lockfiles of those with one. Returned as facts so
    # Bazel persists them in `MODULE.bazel.lock`.
    facts = {}

    # Render settings the root module makes for every hub.
    build_wide_render_config = _collect_build_wide_render_config(module_ctx)

    # The Cargo the root module resolves with, if not the downloaded one.
    host_tools = _collect_host_tools(module_ctx)

    # How many repositories each annotation applies to and how many of them it
    # matched no crate of, keyed by declaring module and `{name} {version}`. An
    # annotation is dead only when it matched nothing anywhere it applies.
    applied_annotations = {}
    unused_annotations = {}
    root_name = None

    # Every resolved hub, rendered together once all are known.
    hubs = []

    for mod in module_ctx.modules:
        if mod.is_root:
            root_name = mod.name
        if not mod.tags.from_cargo and not mod.tags.from_specs:
            fail("`.from_cargo` or `.from_specs` are required. Please update {}".format(mod.name))

        local_repos = []
        module_annotations = {}
        repo_specific_annotations = {}
        for annotation_tag in mod.tags.annotation:
            crate, version, repositories, annotation_dict = _annotation_tag_to_dict(annotation_tag)
            scope = _scope_of(mod, repositories)
            if scope == "global":
                _insert_annotation(global_annotations, crate, version, annotation_dict)
            elif scope == "module":
                _insert_annotation(module_annotations, crate, version, annotation_dict)
            else:
                for repo in repositories:
                    # each repo gets its own top-level dict:
                    repo_map = repo_specific_annotations.setdefault(repo, {})
                    _insert_annotation(repo_map, crate, version, annotation_dict)

        for annotation_select_tag in mod.tags.annotation_select:
            annotation_select_dict = _resolve_label_attrs(structs.to_dict(annotation_select_tag))
            repositories = annotation_select_dict.pop("repositories")
            crate = annotation_select_dict.pop("crate")
            triples = annotation_select_dict.pop("triples")
            version = annotation_select_dict.pop("version")

            scope = _scope_of(mod, repositories)
            if scope == "global":
                _update_annotations(global_annotations, crate, version, triples, annotation_select_dict)
            elif scope == "module":
                _update_annotations(module_annotations, crate, version, triples, annotation_select_dict)
            else:
                for repo in repositories:
                    _update_annotations(
                        repo_specific_annotations.setdefault(repo, {}),
                        crate,
                        version,
                        triples,
                        annotation_select_dict,
                    )

        # Now transform the annotations into a format that the `_generate_hub_and_spokes` function expects.
        repo_specific_annotations, module_annotations = _collapse_versions(repo_specific_annotations, module_annotations)
        collapsed_global_annotations = _collapse_crate_versions(global_annotations)
        common_specs = []
        repo_specific_specs = {}
        for spec in mod.tags.spec:
            if not spec.repositories:
                common_specs.append(spec)
            else:
                for name in spec.repositories:
                    if name not in repo_specific_specs:
                        repo_specific_specs[name] = []
                    repo_specific_specs[name].append(spec)

        # Do a quick sanity check to ensure no annotations or specs are referring to
        # non-existent modules.
        for cfg in mod.tags.from_cargo + mod.tags.from_specs:
            if cfg.name in local_repos:
                fail("Defined two crate universes with the same name in the same MODULE.bazel file (`{}`). Use the `name` tag to give them different names.".format(
                    cfg.name,
                ))
            if cfg.name in all_repos:
                fail("Defined two crate universes with the same name in different MODULE.bazel files (`{}`). Either give one a different name, or use `use_extension(isolate=True)`".format(
                    cfg.name,
                ))
            all_repos.append(cfg.name)
            local_repos.append(cfg.name)

        for repo in repo_specific_annotations:
            if repo not in local_repos:
                fail("Annotation specified for repo {}, but the module defined repositories {}".format(repo, local_repos))

        for repo in repo_specific_specs:
            if repo not in local_repos:
                fail("Spec specified for repo {}, but the module defined repositories {}".format(repo, local_repos))

        for cfg in mod.tags.from_cargo + mod.tags.from_specs:
            # Watch inputs not modified by the generator. Calling `module_ctx.watch` will cause restarts of
            # the implementation function of the module extension when the file has changed.
            if cfg.cargo_lockfile:
                module_ctx.watch(cfg.cargo_lockfile)
            if cfg.cargo_config:
                module_ctx.watch(cfg.cargo_config)
            if hasattr(cfg, "manifests"):
                for m in cfg.manifests:
                    module_ctx.watch(m)

            # Checking a lockfile and repinning read the cfg values; rendering
            # from a lockfile does not, but shares the callback.
            hub_host_tools = _host_tools_of(cfg, mod.is_root, host_tools)
            rustc = _get_rustc(module_ctx, host_triple, hub_host_tools)
            cargo_bazel_fn = new_cargo_bazel_fn(
                repository_ctx = module_ctx,
                cargo_bazel_path = generator,
                rustc_path = rustc.rustc,
                rustc_version = rustc.version,
                isolated = cfg.isolated,
            )

            rendering_config = _collect_render_config(mod, cfg.name, build_wide_render_config)
            splicing_config = _collect_splicing_config(mod, cfg.name)

            annotations = _annotations_for_repo(
                collapsed_global_annotations,
                module_annotations,
                repo_specific_annotations.get(cfg.name),
                mod.is_root,
            )

            lockfile_path = None
            if cfg.lockfile:
                lockfile_path = module_ctx.path(cfg.lockfile)
            elif not hasattr(module_ctx, "facts"):
                reproducible = False

            cargo_lockfile = None
            if cfg.cargo_lockfile:
                cargo_lockfile = module_ctx.path(cfg.cargo_lockfile)
            else:
                reproducible = False

            manifests = {}
            packages = {}

            # Only `from_cargo` instances will have `manifests`.
            if hasattr(cfg, "manifests"):
                manifests = {str(module_ctx.path(m)): str(m) for m in cfg.manifests}

            packages = {
                p.package_alias or p.package: _package_to_json(p)
                for p in common_specs + repo_specific_specs.get(cfg.name, [])
            }

            generated = _resolve_hub(
                module_ctx = module_ctx,
                cargo_bazel_fn = cargo_bazel_fn,
                new_resolving_cargo_bazel_fn = _new_resolving_cargo_bazel_fn(module_ctx, generator, host_triple, cfg, hub_host_tools, rustc),
                cfg = cfg,
                annotations = annotations,
                lockfile = lockfile_path,
                lockfile_mode = cfg.lockfile_mode,
                cargo_lockfile = cargo_lockfile,
                render_config = rendering_config,
                splicing_config = splicing_config,
                manifests = manifests,
                packages = packages,
                skip_cargo_lockfile_overwrite = cfg.skip_cargo_lockfile_overwrite,
                strip_internal_dependencies_from_cargo_lockfile = cfg.strip_internal_dependencies_from_cargo_lockfile,
                is_root = mod.is_root,
            )
            if generated.fact != None:
                facts[cfg.name] = generated.fact
            if generated.checksum != None:
                facts[_LOCKFILE_CHECKSUM_FACT.format(cfg.name)] = generated.checksum
            for entry in annotations:
                origin = root_name if entry.scope == "override" else mod.name
                key = (origin, "{} {}".format(entry.crate, json.decode(entry.annotation)[0]))
                applied_annotations[key] = applied_annotations.get(key, 0) + 1
                if key[1] in generated.unused_annotations:
                    unused_annotations[key] = unused_annotations.get(key, 0) + 1

            hubs.append(struct(name = cfg.name, lockfile = generated.lockfile, config = generated.config))

            # Watch cfg.lockfile AFTER generation. The generator may modify it during
            # repin, and in Bazel 9 module_ctx.read verifies digests for files already
            # read, which would crash if the lockfile changed between watch and read.
            if cfg.lockfile:
                module_ctx.watch(cfg.lockfile)

    dead_annotations = [
        "`{}` of `{}`".format(id, origin)
        for (origin, id), count in applied_annotations.items()
        if unused_annotations.get((origin, id)) == count
    ]
    if dead_annotations:
        fail("Annotations match no crate of any repository they apply to. Please remove them: {}".format(
            ", ".join(dead_annotations),
        ))

    if hubs:
        # Pooling renders from the lockfiles and reads no toolchain.
        _generate_pool(
            module_ctx,
            new_cargo_bazel_fn(repository_ctx = module_ctx, cargo_bazel_path = generator),
            hubs,
            read_manifest = build_wide_render_config["generate_cargo_toml_env_vars"] or build_wide_render_config["generate_rules_license_metadata"],
        )

    metadata_kwargs = {}
    if bazel_features.external_deps.extension_metadata_has_reproducible:
        metadata_kwargs["reproducible"] = reproducible
    if facts:
        metadata_kwargs["facts"] = facts

    return module_ctx.extension_metadata(**metadata_kwargs)

_FROM_COMMON_ATTRS = {
    "cargo_config": CRATES_VENDOR_ATTRS["cargo_config"],
    "cargo_lockfile": CRATES_VENDOR_ATTRS["cargo_lockfile"],
    "generate_binaries": CRATES_VENDOR_ATTRS["generate_binaries"],
    "generate_build_scripts": CRATES_VENDOR_ATTRS["generate_build_scripts"],
    "host_tools": attr.label(
        doc = (
            "A repository providing the `bin/cargo` and `bin/rustc` to resolve this hub with, in place of " +
            "the Cargo `crate.host_tools` names or the registered toolchain's. Honored for the root " +
            "module's hubs only, since resolving runs on the root's machine. Only fetched when the hub is " +
            "resolved."
        ),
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
            "Without one the resolution is kept in the extension's facts in `MODULE.bazel.lock` instead, " +
            "and redone only when its inputs change. A lockfile shipped by a dependency module is used " +
            "as it is and never modified; a dependency module without one is resolved by the root module, " +
            "from its `cargo_lockfile` when it has one, and the resolution kept in the root's facts."
        ),
    ),
    "lockfile_mode": attr.string(
        doc = LOCKFILE_MODE_DOC,
        values = LOCKFILE_MODES,
        default = "auto",
    ),
    "resolver": CRATES_VENDOR_ATTRS["resolver"],
    "skip_cargo_lockfile_overwrite": attr.bool(
        doc = (
            "Whether to skip writing the cargo lockfile back after resolving. " +
            "You may want to set this if your dependency versions are maintained externally through a non-trivial set-up. " +
            "But you probably don't want to set this."
        ),
        default = False,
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
}

_from_cargo = tag_class(
    doc = "Generates a repo @crates from a Cargo.toml / Cargo.lock pair.",
    # Ordering is controlled for readability in generated docs.
    attrs = {
        "name": attr.string(
            doc = "The name of the repo to generate",
            default = "crates",
        ),
    } | {
        "manifests": CRATES_VENDOR_ATTRS["manifests"],
    } | _FROM_COMMON_ATTRS,
)

# This should be kept in sync with crate_universe/private/crate.bzl.
_ANNOTATION_ATTRS = {
    "crate": attr.string(
        doc = "The name of the crate the annotation is applied to",
        mandatory = True,
    ),
    "labels": attr.label_keyed_string_dict(
        doc = (
            "Labels which the annotation's strings may reference by name. Every `@{name}` in a string " +
            "attribute (`build_script_env`, `rustc_env`, `additive_build_file_content`, ...) is replaced " +
            "with the canonical form of the label mapped to `name`. E.g. `labels = {\"@openssl//:install\": " +
            "\"openssl\"}` with `build_script_env = {\"OPENSSL_DIR\": \"$(execpath @{openssl})\"}`. This is " +
            "needed because strings are copied into a generated repository whose repository mapping does not " +
            "include the calling module's dependencies."
        ),
    ),
    "repositories": attr.string_list(
        doc = (
            "A list of repository names specified from `crate.from_cargo(name=...)` that this annotation is " +
            "applied to. Defaults to every repository defined by the same module, or to every repository " +
            "of every module when the root module declares it."
        ),
        default = [],
    ),
    "version": attr.string(
        doc = "The versions of the crate the annotation is applied to. Defaults to all versions.",
        default = "*",
    ),
}

_ANNOTATION_NORMAL_ATTRS = {
    "additive_build_file": attr.label(
        doc = "A file containing extra contents to write to the bottom of generated BUILD files.",
    ),
    "additive_build_file_content": attr.string(
        doc = "Extra contents to write to the bottom of generated BUILD files.",
    ),
    "alias_rule": attr.string(
        doc = "Alias rule to use instead of `native.alias()`.  Overrides [render_config](#render_config)'s 'default_alias_rule'.",
    ),
    "build_script_data_glob": attr.string_list(
        doc = "A list of glob patterns to add to a crate's `cargo_build_script::data` attribute",
    ),
    "build_script_toolchains": attr.label_list(
        doc = "A list of labels to set on a crates's `cargo_build_script::toolchains` attribute.",
    ),
    "build_script_use_cc_toolchain": attr.string(
        doc = (
            "Whether or not to pull in the resolved `cc_toolchain` when running the build script. " +
            "Supported values are `on`, `off`, and `auto`. Setting `auto` (the default) defers to the " +
            "`@rules_rust//cargo/settings:use_cc_toolchain` build setting (defaults to enabled)."
        ),
        values = _OPT_BOOL_VALUES.keys(),
        default = "auto",
    ),
    "build_script_use_default_shell_env": attr.string(
        doc = (
            "Whether or not to include the default shell environment for the build script action. " +
            "Supported values are `on`, `off`, and `auto`. Setting `auto` (the default) defers to the " +
            "`@rules_rust//cargo/settings:use_default_shell_env` build setting."
        ),
        values = _OPT_BOOL_VALUES.keys(),
        default = "auto",
    ),
    "compile_data_glob": attr.string_list(
        doc = "A list of glob patterns to add to a crate's `rust_library::compile_data` attribute.",
    ),
    "compile_data_glob_excludes": attr.string_list(
        doc = "A list of glob patterns to be excllued from a crate's `rust_library::compile_data` attribute.",
    ),
    "data_glob": attr.string_list(
        doc = "A list of glob patterns to add to a crate's `rust_library::data` attribute.",
    ),
    "disable_pipelining": attr.bool(
        doc = "If True, disables pipelining for library targets for this crate.",
    ),
    "extra_aliased_targets": attr.string_dict(
        doc = "A list of targets to add to the generated aliases in the root crate_universe repository.",
    ),
    "gen_all_binaries": attr.bool(
        doc = "If true, generates `rust_binary` targets for all of the crates bins",
    ),
    "gen_binaries": attr.string_list(
        doc = "As a list, the subset of the crate's bins that should get `rust_binary` targets produced.",
    ),
    "gen_build_script": attr.string(
        doc = "An authoritative flag to determine whether or not to produce `cargo_build_script` targets for the current crate. Supported values are 'on', 'off', and 'auto'.",
        values = _OPT_BOOL_VALUES.keys(),
        default = "auto",
    ),
    "label_injections": attr.label_keyed_string_dict(
        doc = (
            "A mapping of canonical repository labels to the apparent repository prefix used in the annotation's strings. This is necessary for cases where a `build_script_data` " +
            "annotation is given and the new label is used in location expansion via `build_script_env`. E.g. `build_script_data = [\"@xz//:lzma\"]` and `build_script_env = " +
            "{\"LZMA_BIN\": \"$(execpath @xz//:lzma)\"}`. This example would require `label_injections = {\"@xz\": \"@xz\"}` where the key resolves to a canonical repo and the value is " +
            "the apparent repo prefix used throughout this annotation. Target portions (`//pkg:target`) on either side are ignored; the cargo-bazel generator rewrites the apparent repo " +
            "prefix to its canonical form and leaves any user-written target verbatim."
        ),
    ),
    "override_target_bin": attr.label(
        doc = "An optional alternate target to use when something depends on this crate to allow the parent repo to provide its own version of this dependency.",
    ),
    "override_target_build_script": attr.label(
        doc = "An optional alternate target to use when something depends on this crate to allow the parent repo to provide its own version of this dependency.",
    ),
    "override_target_lib": attr.label(
        doc = "An optional alternate target to use when something depends on this crate to allow the parent repo to provide its own version of this dependency.",
    ),
    "override_target_proc_macro": attr.label(
        doc = "An optional alternate target to use when something depends on this crate to allow the parent repo to provide its own version of this dependency.",
    ),
    "patch_args": attr.string_list(
        doc = "The `patch_args` attribute of a Bazel repository rule. See [http_archive.patch_args](https://docs.bazel.build/versions/main/repo/http.html#http_archive-patch_args)",
    ),
    "patch_tool": attr.string(
        doc = "The `patch_tool` attribute of a Bazel repository rule. See [http_archive.patch_tool](https://docs.bazel.build/versions/main/repo/http.html#http_archive-patch_tool)",
    ),
    "patches": attr.label_list(
        doc = "The `patches` attribute of a Bazel repository rule. See [http_archive.patches](https://docs.bazel.build/versions/main/repo/http.html#http_archive-patches)",
    ),
    "shallow_since": attr.string(
        doc = "An optional timestamp used for crates originating from a git repository instead of a crate registry. This flag optimizes fetching the source code.",
    ),
}

def _label_list_attrs(name, doc):
    """A label list attribute paired with a `<name>_str` string list.

    `attr.label_list` resolves through the calling module's repository mapping
    and yields the canonical form, which is valid from any repository. It cannot
    name a target which only exists inside the generated crate repository, such
    as one declared by `additive_build_file`, since `":foo"` would resolve
    against the calling module. The `_str` form is written verbatim for that
    case.

    Args:
        name (str): The attribute name.
        doc (str): The attribute documentation.

    Returns:
        dict: The two attributes.
    """
    return {
        name: attr.label_list(doc = doc),
        name + "_str": attr.string_list(
            doc = (
                "Like `{}`, but strings written verbatim into the generated BUILD file. For targets " +
                "which only exist in the generated repository, such as those declared by `additive_build_file`."
            ).format(name),
        ),
    }

# The documentation of every annotation attribute which takes labels. Each is
# declared through `_label_list_attrs` and so has a `_str` counterpart.
_LABEL_LIST_ATTR_DOCS = {
    "build_script_compile_data": "A list of labels to add to a crate's `cargo_build_script::compile_data` attribute.",
    "build_script_data": "A list of labels to add to a crate's `cargo_build_script::data` attribute.",
    "build_script_deps": "A list of labels to add to a crate's `cargo_build_script::deps` attribute.",
    "build_script_env_files": "A list of labels to set on a crate's `cargo_build_script::build_script_env_files` attribute.",
    "build_script_link_deps": "A list of labels to add to a crate's `cargo_build_script::link_deps` attribute.",
    "build_script_proc_macro_deps": "A list of labels to add to a crate's `cargo_build_script::proc_macro_deps` attribute.",
    "build_script_tools": "A list of labels to add to a crate's `cargo_build_script::tools` attribute.",
    "compile_data": "A list of labels to add to a crate's `rust_library::compile_data` attribute.",
    "data": "A list of labels to add to a crate's `rust_library::data` attribute.",
    "deps": "A list of labels to add to a crate's `rust_library::deps` attribute.",
    "link_deps": "A list of labels to add to a crate's `rust_library::link_deps` attribute.",
    "proc_macro_deps": "A list of labels to add to a crate's `rust_library::proc_macro_deps` attribute.",
    "rustc_env_files": "A list of labels to set on a crate's `rust_library::rustc_env_files` attribute.",
}

# The names of every annotation attribute which takes labels.
_LABEL_LIST_ATTRS = _LABEL_LIST_ATTR_DOCS.keys()

_ANNOTATION_SELECT_ATTRS = {
    "build_script_env": attr.string_dict(
        doc = "Additional environment variables to set on a crate's `cargo_build_script::env` attribute.",
    ),
    "build_script_exec_properties": attr.string_dict(
        doc = "Execution properties to set on a crate's `cargo_build_script::exec_properties` attribute.",
    ),
    "build_script_rundir": attr.string(
        doc = "An override for the build script's rundir attribute.",
    ),
    "build_script_rustc_env": attr.string_dict(
        doc = "Additional environment variables to set on a crate's `cargo_build_script::env` attribute.",
    ),
    "crate_features": attr.string_list(
        doc = "A list of strings to add to a crate's `rust_library::crate_features` attribute.",
    ),
    "rustc_env": attr.string_dict(
        doc = "Additional variables to set on a crate's `rust_library::rustc_env` attribute.",
    ),
    "rustc_flags": attr.string_list(
        doc = "A list of strings to set on a crate's `rust_library::rustc_flags` attribute.",
    ),
} | {
    attr_name: attr_def
    for name, doc in _LABEL_LIST_ATTR_DOCS.items()
    for attr_name, attr_def in _label_list_attrs(name, doc).items()
}

_annotation = tag_class(
    doc = (
        "Extra attributes and settings for the crates matching `crate` and `version` in the " +
        "repositories of its scope; see [Annotations](#annotations)."
    ),
    attrs = _ANNOTATION_ATTRS | _ANNOTATION_NORMAL_ATTRS | _ANNOTATION_SELECT_ATTRS,
)

_from_specs = tag_class(
    doc = "Generates a repo @crates from the defined `spec` tags.",
    attrs = {
        "name": attr.string(
            doc = "The name of the repo to generate.",
            default = "crates",
        ),
    } | _FROM_COMMON_ATTRS,
)

# This should be kept in sync with crate_universe/private/crate.bzl.
_spec = tag_class(
    doc = "A constructor for a crate dependency.",
    attrs = {
        "artifact": attr.string(
            doc = "Set to 'bin' to pull in a binary crate as an artifact dependency. Requires a nightly Cargo.",
        ),
        "branch": attr.string(
            doc = "The git branch of the remote crate. Tied with the `git` param. Only one of branch, tag or rev may be specified. Specifying `rev` is recommended for fully-reproducible builds.",
        ),
        "default_features": attr.bool(
            doc = "Maps to the `default-features` flag.",
            default = True,
        ),
        "features": attr.string_list(
            doc = "A list of features to use for the crate.",
        ),
        "git": attr.string(
            doc = "The Git url to use for the crate. Cannot be used with `version` or `path`.",
        ),
        "lib": attr.bool(
            doc = "If using `artifact = 'bin'`, additionally setting `lib = True` declares a dependency on both the package's library and binary, as opposed to just the binary.",
        ),
        "package": attr.string(
            doc = "The explicit name of the package.",
            mandatory = True,
        ),
        "package_alias": attr.string(
            doc = "Alias for the package.",
        ),
        "path": attr.string(
            doc = "The local path of the remote crate. Cannot be used with `version` or `git`.",
        ),
        "repositories": attr.string_list(
            doc = "A list of repository names specified from `crate.from_cargo(name=...)` that this spec is applied to. Defaults to every repository defined by the same module.",
            default = [],
        ),
        "rev": attr.string(
            doc = "The git revision of the remote crate. Tied with the `git` param. Only one of branch, tag or rev may be specified.",
        ),
        "tag": attr.string(
            doc = "The git tag of the remote crate. Tied with the `git` param. Only one of branch, tag or rev may be specified. Specifying `rev` is recommended for fully-reproducible builds.",
        ),
        "version": attr.string(
            doc = "The exact version of the crate. Cannot be used with `git` or `path`.",
        ),
    },
)

_splicing_config = tag_class(
    doc = "Various settings used to configure Cargo manifest splicing behavior.",
    attrs = {
        "repositories": attr.string_list(
            doc = (
                "A list of repository names specified from `crate.from_cargo(name=...)` that this annotation is " +
                "applied to. Defaults to every repository defined by the same module."
            ),
            default = [],
        ),
    } | {
        "resolver_version": attr.string(
            doc = "The [resolver version](https://doc.rust-lang.org/cargo/reference/resolver.html#resolver-versions) to use in generated Cargo manifests. This flag is **only** used when splicing a manifest from direct package definitions. See `crates_repository::packages`",
            default = "2",
        ),
    },
)

_host_tools = tag_class(
    doc = """\
The Cargo the root module resolves every hub with.

Resolving crates runs Cargo on the machine running Bazel. By default that is the
Cargo of the host's stable toolchain, fetched on its own from the Rust
distribution (at rules_rust's default Rust version when no stable toolchain is
registered); it runs wherever those binaries run. A root module whose host
cannot run them, a NixOS host without `nix-ld` for example, names a Cargo built
for the host instead, such as one `rules_nixpkgs` provides:

```python
crate.host_tools(cargo = "@nix_cargo//:bin/cargo")
```

Resolving needs Cargo alone: `cargo-bazel` stands in for rustc, answering from
the `rustc --print=cfg` tables of the `rustc-cfgs` crate for the registered
stable Rust version. A `rustc` named here is asked instead, for every platform:
the way to a target outside that release's target list, or to a nightly's
exact unstable cfgs. A workspace using unstable Cargo features names a nightly
Cargo here, the `rust_<os>_<arch>__nightly__cargo` repository of a registered
nightly toolchain; its cfgs are read from the newest stable release below it
unless a `rustc` is named too. A hub's own `host_tools` overrides this for that
hub. Only the root module may use this tag.
""",
    attrs = {
        "cargo": attr.label(
            doc = "The `cargo` binary to resolve with.",
            mandatory = True,
        ),
        "rustc": attr.label(
            doc = "A `rustc` to pair with it, asked for `rustc --print=cfg` in place of the `rustc-cfgs` tables.",
        ),
    },
)

_render_config = tag_class(
    doc = """\
Various settings used to configure rendered outputs.

The template parameters each support a select number of format keys. A description of each key
can be found below where the supported keys for each template can be found in the parameter docs

| key | definition |
| --- | --- |
| `name` | The name of the crate. Eg `tokio` |
| `repository` | The rendered repository name for the crate. Directly relates to `crate_repository_template`. |
| `triple` | A platform triple. Eg `x86_64-unknown-linux-gnu` |
| `version` | The crate version. Eg `1.2.3` |
| `target` | The library or binary target of the crate |
| `file` | The basename of a file |
""",
    attrs = {
        "repositories": attr.string_list(
            doc = (
                "A list of repository names specified from `crate.from_cargo(name=...)` that this annotation is " +
                "applied to. Defaults to every repository defined by the same module."
            ),
            default = [],
        ),
    } | {
        "build_file_template": attr.string(
            doc = "The base template to use for BUILD file names. The available format keys are [`{name}`, {version}`].",
            default = "//:BUILD.{name}-{version}.bazel",
        ),
        "crate_alias_template": attr.string(
            doc = (
                "The base template to use for crate aliases. The available format keys are " +
                "[`{repository}`, `{name}`, `{version}`, `{target}`]. Defaults to the per-alias " +
                "subpackage layout (`@{repository}//{name}-{version}`); set to " +
                "`@{repository}//:{name}-{version}` to point `aliases()` / `all_crate_deps()` at " +
                "the legacy root-package aliases (only valid while " +
                "`incompatible_no_root_alias_targets` is off)."
            ),
            default = "@{repository}//{name}-{version}",
        ),
        "crate_label_template": attr.string(
            doc = "The base template to use for crate labels. The available format keys are [`{repository}`, `{name}`, `{version}`, `{target}`].",
            default = "@{repository}__{name}-{version}//:{target}",
        ),
        "crate_repository_template": attr.string(
            doc = "The base template to use for Crate label repository names. The available format keys are [`{repository}`, `{name}`, `{version}`].",
            default = "{repository}__{name}-{version}",
        ),
        "crates_module_template": attr.string(
            doc = "The pattern to use for the `defs.bzl` and `BUILD.bazel` file names used for the crates module. The available format keys are [`{file}`].",
            default = "//:{file}",
        ),
        "default_alias_rule_bzl": attr.label(
            doc = "Alias rule to use when generating aliases for all crates.  Acceptable values are 'alias', 'dbg'/'fastbuild'/'opt' (transitions each crate's `compilation_mode`)  or a string representing a rule in the form '<label to .bzl>:<rule>' that takes a single label parameter 'actual'. See '@crate_index//:alias_rules.bzl' for an example.",
        ),
        "default_alias_rule_name": attr.string(
            doc = "Alias rule to use when generating aliases for all crates.  Acceptable values are 'alias', 'dbg'/'fastbuild'/'opt' (transitions each crate's `compilation_mode`)  or a string representing a rule in the form '<label to .bzl>:<rule>' that takes a single label parameter 'actual'. See '@crate_index//:alias_rules.bzl' for an example.",
            default = "alias",
        ),
        "default_package_name": attr.string(
            doc = "The default package name to use in the rendered macros. This affects the auto package detection of things like `all_crate_deps`.",
            default = "",
        ),
        "generate_cargo_toml_env_vars": attr.bool(
            doc = (
                "Whether crates are compiled with the `CARGO_PKG_*` variables Cargo derives from their manifest " +
                "(authors, description, homepage, repository, license, license file, Rust version and readme). " +
                "No action extracts them: a crate from a registry has them written to `//cargo_manifest:env` of " +
                "its repository when it is fetched, and a crate from git or a path takes them from the lockfile. " +
                "Build-wide: honored only on the root module's `render_config(repositories = [\"*\"])`."
            ),
            default = True,
        ),
        "generate_rules_license_metadata": attr.bool(
            doc = (
                "Whether every crate's BUILD file declares its identity and license through the " +
                "`package_metadata` module: a `package_metadata` with the crate's `purl` and, when the crate " +
                "declares a license the module has a kind for, a `license` attribute with that kind and the " +
                "license text. Each hub subpackage aliases them as `@<hub>//<crate>:package_metadata` and " +
                "`@<hub>//<crate>:license`. Build-wide: honored only on the root module's " +
                "`render_config(repositories = [\"*\"])`."
            ),
            default = True,
        ),
        "generate_target_compatible_with": attr.bool(
            doc = "Whether to generate `target_compatible_with` annotations on the generated BUILD files.  This catches a `target_triple` being targeted that isn't declared in `supported_platform_triples`.",
            default = True,
        ),
        "incompatible_no_root_alias_targets": attr.bool(
            doc = (
                "Incompatibility flag. Suppresses the top-level `alias()` rules in the hub " +
                "repository's root `BUILD.bazel` (e.g. `@crate_index//:clap`). Per-alias " +
                "subpackages (e.g. `@crate_index//clap`) are always emitted, so flipping this " +
                "flag on lets users keep consuming aliases through the subpackage path while " +
                "the root version disappears."
            ),
            default = False,
        ),
        "platforms_template": attr.string(
            doc = (
                "The base template for the `select()` keys of platform specific dependencies. The available " +
                "format key is `{triple}`. Build-wide: honored only on the root module's " +
                "`render_config(repositories = [\"*\"])`, so every hub, including those of dependencies, " +
                "renders against the platforms this build registers. The package it points at must hold one " +
                "`config_setting`, `config_setting_group` or `alias` per triple, named by the triple; " +
                "`declare_platform_aliases` from `@rules_rust//rust/platform:platform.bzl` declares them, " +
                "with overrides for the triples this build distinguishes further."
            ),
            default = "@rules_rust//rust/platform:{triple}",
        ),
        "regen_command": attr.string(
            doc = "An optional command to demonstrate how generated files should be regenerated.",
            default = "",
        ),
        "vendor_mode": attr.string(
            doc = "An optional configuration for rendering content to be rendered into repositories.",
            default = "",
        ),
    },
)

_annotation_select = tag_class(
    doc = "A constructor for a crate dependency with selectable attributes.",
    attrs = _ANNOTATION_ATTRS | {
        "triples": attr.string_list(
            doc = "A list of triples to apply the annotation to.",
            mandatory = True,
        ),
    } | _ANNOTATION_SELECT_ATTRS,
)

crate = module_extension(
    doc = """\
Crate universe module extensions.

Environment Variables:

| variable | usage |
| --- | --- |
| `CARGO_BAZEL_GENERATOR_SHA256` | The sha256 checksum of the file located at `CARGO_BAZEL_GENERATOR_URL` |
| `CARGO_BAZEL_GENERATOR_URL` | The URL of a cargo-bazel binary. This variable takes precedence over attributes and can use `file://` for local paths |
| `CARGO_BAZEL_ISOLATED` | An authoritative flag as to whether or not the `CARGO_HOME` environment variable should be isolated from the host configuration |
| `CARGO_BAZEL_REPIN` | An indicator that the dependencies represented by the rule should be regenerated. `REPIN` may also be used. See [Repinning / Updating Dependencies](crate_universe_workspace.html#repinning--updating-dependencies) for more details. |
| `CARGO_BAZEL_REPIN_ONLY` | A comma-delimited allowlist for rules to execute repinning. Can be useful if multiple instances of the repository rule are used in a Bazel workspace, but repinning should be limited to one of them. |
| `CARGO_BAZEL_LOCKFILE_MODE` | Overrides `lockfile_mode` for every repository: `error` or `update`. Only read once a `lockfile` is found out of date. See [Lockfile modes](crate_universe_bzlmod.html#lockfile-modes). |
| `CARGO_BAZEL_TIMEOUT` | An integer value to override the default timeout setting when running the cargo-bazel binary. This value must be in seconds. |

""",
    implementation = _crate_impl,
    tag_classes = {
        "annotation": _annotation,
        "annotation_select": _annotation_select,
        "from_cargo": _from_cargo,
        "from_specs": _from_specs,
        "host_tools": _host_tools,
        "render_config": _render_config,
        "spec": _spec,
        "splicing_config": _splicing_config,
    },
    environ = CRATES_REPOSITORY_ENVIRON,
)
