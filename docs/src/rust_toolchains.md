# Toolchains

A Rust build in Bazel selects its compiler, standard library, and companion tools
through a set of registered [Bazel toolchains][bazel_toolchains]. `rules_rust`
ships one toolchain type per companion tool so that Rust, `rustdoc`, `clippy`,
`rustfmt`, `cargo`, and `rust-analyzer` can be resolved independently, and so
that a compile action depends only on the compiler it runs.

[bazel_toolchains]: https://bazel.build/extending/toolchains

Most users register toolchains via the `rust` module extension (see
[Bzlmod](./rust_bzlmod.md)) rather than declaring these rules directly. The rules
below exist for users who need to define custom toolchains — for example, to point
at a locally built `rustc` or to add a target triple that the extension doesn't
cover.

## Toolchain rules

- [rust_toolchain](./rust_toolchain.md) — Declare a Rust compilation toolchain: the
  `rustc` binary, standard library, linker, and per-target compilation settings.
  Only what every compile action needs lives here; the tools below have
  toolchains of their own so their binaries stay out of compile inputs.
- [rustdoc_toolchain](./rustdoc_toolchain.md) — Declare a toolchain providing the
  `rustdoc` binary used by [rust_doc](./rust_doc.md) and [rust_doc_test](./rust_doc_test.md).
  Build scripts do not see it unless a [cargo_build_script](./cargo_build_script.md)
  lists it in `toolchains` and maps `$(RUSTDOC)` in `build_script_env`. The `rust`
  module extension registers one next to every `rust_toolchain`, from the same
  distribution, since `rustdoc` must match `rustc` exactly. The `rust_doc`
  attribute of `rust_toolchain` is deprecated in its favor and is only consulted
  when no `rustdoc_toolchain` is registered.
- [clippy_toolchain](./clippy_toolchain.md) — Declare a toolchain providing the
  `clippy-driver` (and optionally `cargo-clippy`) binary used by the
  [clippy](./clippy.md) rules. Registered next to every `rust_toolchain` in the
  same way. The `clippy_driver` and `cargo_clippy` attributes of `rust_toolchain`
  are deprecated in its favor and are only consulted when no `clippy_toolchain`
  is registered.
- [rustfmt_toolchain](./rustfmt_toolchain.md) — Declare a toolchain providing the
  `rustfmt` binary used by [rustfmt](./rustfmt.md) rules.
- [rust_analyzer_toolchain](./rust_analyzer_toolchain.md) — Declare a toolchain
  providing the `rust-analyzer` binary, its proc-macro server and the standard
  library sources for the [rust_analyzer](./rust_analyzer.md) integration. The
  `rust` extension declares one beside every `rust_toolchain` it registers;
  declare your own beside a hand-written `rust_toolchain`.
- [cargo_toolchain](./cargo_toolchain.md) — Declare a toolchain providing the
  `cargo` binary used by rules which run Cargo, such as
  [cargo_build_script](./cargo_build_script.md) and
  [crates_vendor](./crates_vendor.md). The `rust` module extension declares one
  in the repository of every `rust_toolchain` it registers and registers the two
  together, so Cargo always comes from the same release as `rustc`; the
  toolchain carries the same `version`, `iso_date` and `channel` identifiers and
  `cargo_build_script` fails when they differ. The `cargo` attribute of
  `rust_toolchain` is deprecated in its favor and is only consulted when no
  `cargo_toolchain` is registered.

## Execution platforms for Rust libraries

`rustc` does not invoke a linker when building an `rlib`, so
[rust_library](./rust_library.md) can use an execution platform without a CC
toolchain. For example, Bazel can compile Rust libraries for iOS on Linux and
link them on macOS.

Declaring the Rust and CC toolchains together in `toolchains` makes Bazel
prefer an execution platform that provides both, even when the CC toolchain
is optional. Rules and aspects that build an `rlib` can follow `rust_library`
and declare `use_cc_toolchain(mandatory = False)` in a separate `cc` execution
group. This keeps the CC toolchain available for split debug info and
MinGW's `dlltool` without affecting where `rustc` runs.

Direct and transitive [rust_proc_macro](./rust_proc_macro.md) dependencies
must be compatible with the execution platform where `rustc` loads them.

## Rule author helpers

`rust_common` carries the label of every toolchain type `rules_rust` defines:
`toolchain_type`, `rustdoc_toolchain_type`, `clippy_toolchain_type`,
`rustfmt_toolchain_type`, `rust_analyzer_toolchain_type` and
`cargo_toolchain_type`. A rule declares the ones it needs in `toolchains`, for
example `config_common.toolchain_type(rust_common.clippy_toolchain_type,
mandatory = False)`, and reads them back with `ctx.toolchains[...]`.

While the deprecated `rust_doc`, `clippy_driver`, `cargo_clippy` and `cargo`
attributes of `rust_toolchain` remain, the matching
[find_rustdoc](./rustdoc_toolchain.md#find_rustdoc),
[find_clippy](./clippy_toolchain.md#find_clippy) and
[find_cargo](./cargo_toolchain.md#find_cargo) helpers prefer the registered
toolchain and fall back to those attributes.

## Data rules

- [rust_stdlib_filegroup](./rust_stdlib_filegroup.md) — Group the files of a Rust
  standard library archive into a target that can be attached to a
  `rust_toolchain` via the `rust_std` attribute.
