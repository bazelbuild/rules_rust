# Rust Analyzer

`rules_rust` ships a one-shot installer that configures
[rust-analyzer](https://rust-analyzer.github.io/) to use the project's Bazel
toolchain. After setup, rust-analyzer, the proc-macro server, and rustfmt
all come from Bazel — no host Rust install required.

## Quick start

Pick your editor below. Each runs the same `setup` tool with a different
subcommand — `setup` is re-runnable any time.

### VSCode

1. Install the
   [rust-analyzer extension](https://marketplace.visualstudio.com/items?itemName=rust-lang.rust-analyzer).
2. ```
   bazel run @rules_rust//tools/rust_analyzer:setup -- vscode
   ```
3. Reload the VSCode window.

`.vscode/settings.json` is always written; a `*.code-workspace` at
the workspace root is picked up too. Existing user keys and comments
survive re-runs, so `.vscode/settings.json` and `.code-workspace` are
safe to commit.

Add the launcher dir to `.gitignore`:

```
.vscode/.rules_rust_analyzer/
```

Re-run `setup` after a toolchain change (rustup update, `MODULE.bazel`
edit, `bazel clean --expunge`).

### Neovim

```
bazel run @rules_rust//tools/rust_analyzer:setup -- neovim
```

Prints an `nvim-lspconfig` Lua snippet to stdout. Paste it into your
`init.lua` (or pipe to a file you `require`). Restart Neovim.

For [`rustaceanvim`](https://github.com/mrcjkb/rustaceanvim) users:
pass the printed `cmd` and `settings` table through its `server`
option (`vim.g.rustaceanvim = { server = { cmd = ..., settings = ... } }`).

### Helix

```
bazel run @rules_rust//tools/rust_analyzer:setup -- helix
```

Prints a `languages.toml` snippet. Paste it into
`<workspace>/.helix/languages.toml`. Restart Helix.

### Other editors (`coc.nvim`, `vim-lsp`, ALE, etc.)

```
bazel run @rules_rust//tools/rust_analyzer:setup -- print
```

Prints a generic JSON snippet using the `rust-analyzer.*` keys VSCode
uses. `coc.nvim` reads them via `coc-settings.json` (open with
`:CocConfig`); `vim-lsp` / ALE / `LanguageClient-neovim` accept the
same keys via plugin-specific config files.

## Flags

Re-runnable at any time. Global flags work on any subcommand.

| Flag | Effect |
|---|---|
| `--skip-rustfmt` | Don't manage the formatter key (use host rustfmt). |
| `--per-package-workspaces` / `--no-per-package-workspaces` | Opt this developer in/out of per-package workspace splitting (see below). |
| `--clippy` / `--no-clippy` | Opt this developer in/out of running clippy on save and streaming its diagnostics alongside rustc's. |
| `--root-target-query <query>` | Set the `bazel query` expression whole-workspace discovery uses instead of `//...` (see below). Pass `''` to clear it. |
| `--clean` | Wipe the analyzer's Bazel server before running the rest of setup. See Troubleshooting. |

The `--clippy`, `--per-package-workspaces` and `--root-target-query` settings are **per-user**: they mutate `<launcher-dir>/user_config.json` (gitignored) instead of the shared committed settings file. Two developers on the same workspace can hold different preferences without touching the checked-in configuration. Editing `user_config.json` by hand works too.

The `vscode` subcommand adds:

| Flag | Effect |
|---|---|
| `--settings-json <path>` | Override the settings.json output. Defaults to `<workspace>/.vscode/settings.json`. |
| `--code-workspace <path>` | `.code-workspace` file to also update. Required when the workspace root has more than one. |
| `--no-code-workspace` | Skip the `.code-workspace` write. |
| `--settings-key <key>` | Nest managed keys under this key inside the `.code-workspace` (default: `settings`). |
| `--dry-run` | Print each would-be-written file to stdout. |
| `--replace` | Overwrite managed keys instead of merging. Sibling `folders` / `tasks` / `extensions` in a `.code-workspace` survive. |

## What you get

- **`▶ Run Tests` / `▶ Run Test`** codelens on every `#[cfg(test)] mod` and
  individual `#[test]`.
- **On-save squiggles** from rustc diagnostics. Matches `cargo check` —
  errors anywhere in the dep graph surface at their actual file paths, and
  the full compiler diagnostic view keeps rustc's colors.
- **Format-on-save** via the Bazel-toolchain rustfmt.
- **Workspace reload** on watched `BUILD` / `MODULE.bazel` changes.

## Toolchain

Everything rust-analyzer runs comes from Bazel: the `rust-analyzer` binary,
its proc-macro server, the `rustc` it asks about each target, the standard
library sources and `rustfmt`. A Rust install on the host is never consulted.

With toolchains registered through the `rust` module extension there is
nothing to declare. Every `rust_toolchain` it registers comes with a
`rust_analyzer_toolchain` of the same release, fetched the first time
rust-analyzer is set up or run and not before. The `rust_analyzer_version`
attribute of `rust.toolchain` is no longer needed and is ignored.

With a hand-written `rust_toolchain`, declare a
[`rust_analyzer_toolchain`](./rust_analyzer_toolchain.md) beside it and
register both. Its `rust_analyzer`, `proc_macro_srv` and `rust_src` are the
`rust-analyzer` binary, the `rust-analyzer-proc-macro-srv` found in `libexec/`
of the `rustc` component and the files of the `rust-src` component, all of the
toolchain's release, and `rust_toolchain` points at your toolchain. The sysroot
rust-analyzer sees is derived from that toolchain's, which keeps the proc-macro
server and the compiler which built the proc-macro crates in step.

The discovery build lays that sysroot out in the output base it runs in, so a
`bazel clean` or a different `--output_base` costs a rebuild of a few symlinks
and no setup step.

## How discovery works

Discovery starts with a loading-phase `bazel query` which picks, among the
targets of interest, the targets which compile Rust (the ones depending on
the `rules_rust` process wrapper, whatever their rule is called) and the
targets depending on one directly (wrappers such as `rust_wasm_bindgen`,
which compile their crate in a configuration of their own). Nothing else the patterns match is ever
analyzed. It then reads the crate graph out of Bazel's analysis phase with
one `bazel cquery`: every crate those targets reach, in every configuration
it is reached in, from the `RustAnalyzerInfo` each crate rule provides. No
action runs for that, and a crate which does not compile is still in the
project. A rule which compiles a crate with the `rules_rust` compile action
has nothing to add for that: the entry and its dependencies come from the
action itself. Only a crate an aspect compiles needs help, since a query
sees no provider of an aspect: the rule which collects such crates returns
their `RustAnalyzerInfo`s in a `RustAnalyzerGroupInfo`, as
`rust_prost_library` does. A `bazel build` then fetches only what
rust-analyzer loads at runtime, the proc-macro dylibs, build script outputs
and the sysroot, and it is skipped when the project needs none.

Both commands, and flycheck's build on save, run against the analyzer's own
Bazel server, whose output base is the `rules_rust_analyzer` directory
inside your output base. Your own server is never locked by the IDE, and the
`json` diagnostics flags the IDE needs never discard its analysis cache. The
analyzer server keeps a single analysis cache for discovery and flycheck,
reuses the disk and remote caches your `.bazelrc` configures, and goes away
with your `bazel clean --expunge`. Nothing is cached anywhere else.

## Multiple configurations

A crate built in several configurations is several rust-analyzer crates, one
per target. A library behind `rust_wasm_bindgen` which the host also uses, for
instance, appears once for `wasm32-unknown-unknown` with the `cfg`s and
dependencies of that build and once for the host. rust-analyzer analyzes a
file against each crate it belongs to.

A rule of your own which builds a crate in another configuration needs one
thing for this: `aspects = [rust_analyzer_aspect]` on the attribute naming
the crate. It does not have to forward any provider or output group.

A `rust_test(crate = ":lib")` and its library share a target and remain one
crate, with the union of their dependencies and the test's label for the
codelens runnables.

## The proc-macro server

The server is never configured: rust-analyzer finds it in the sysroot
(`libexec/rust-analyzer-proc-macro-srv`), where it matches the `rustc` which
built the proc macros. `setup` removes the `rust-analyzer.procMacro.server`
key an earlier release wrote.

## Troubleshooting

### Symbols / deps look wrong

Restart rust-analyzer (or save a `BUILD` file). If that doesn't fix
it, re-run setup with `--clean` to wipe the analyzer's Bazel server:

```
bazel run @rules_rust//tools/rust_analyzer:setup -- --clean vscode
```

Works with any subcommand (`vscode` / `neovim` / `helix` / `print`).

### Diagnostics stopped appearing

Save a `BUILD` file to trigger a new discovery and look at its progress
messages in the rust-analyzer output. The warnings of the last discovery
are kept in `rules_rust_analyzer_warnings.log` in the analyzer's output
base, the `rules_rust_analyzer` directory inside `bazel info output_base`.

### After `bazel clean --expunge` or toolchain changes

Re-run `setup`.

### Noisy `cargo metadata` errors on startup

`setup` does not manage `rust-analyzer.files.excludeDirs`. If your
workspace has stub `Cargo.toml` files that aren't meant to be
auto-loaded (common in `rules_rust` itself under `examples/`,
`crate_universe/`, etc.), rust-analyzer still finds them and logs
errors. Silence them by adding the directory names to `settings.json`
yourself — your entries survive future `setup` runs:

```
"rust-analyzer.files.excludeDirs": ["examples", "some_other_dir"]
```

Trade-off: `files.excludeDirs` also hides those sources from
rust-analyzer's virtual filesystem, so files under those directories
won't get IDE features even if they're part of a Bazel-discovered
crate. Only exclude directories whose sources you're willing to lose
IDE support on.

## Workspace splitting

By default the whole project is treated as a single workspace.

For monorepos where indexing the whole graph is too slow, pass
`--per-package-workspaces`. Discover then scopes to the saved file's
package + deps; rust-analyzer reloads when you jump to a different
package. Caveat: _dependents_ of the package you're working on aren't
indexed, so "find usages" can miss callers in other packages.

Switch any time by re-running `setup` with or without the flag.

## Discovered targets

Discovery resolves the package's targets (`//pkg:all`), or `//...` for
the whole workspace, with `bazel query`, keeps the targets which compile Rust and
their direct dependents, and reads their crate graph with `bazel cquery`.
Targets tagged `manual` are included. Incompatible targets are skipped.

In a large or mixed-language workspace, limit whole-workspace discovery
to the targets you edit:

```
bazel run @rules_rust//tools/rust_analyzer:setup -- --root-target-query='kind("rust_.* rule", //...)' vscode
```

The query only replaces `//...`. Per-package discovery still uses the
saved file's package.

## Debugging

The `▶ Debug` codelens VSCode renders next to `#[test]` functions
**does not work** for Bazel projects. Use `.vscode/launch.json` + F5
instead:

```
bazel run @rules_rust//tools/vscode:gen_launch_json
```

Install
[CodeLLDB](https://marketplace.visualstudio.com/items?itemName=vadimcn.vscode-lldb)
first. Set a breakpoint inside the test and run the target — one
launch config covers every test in that binary.
