"""Instantiates `cargo_bootstrap_repository` and `crates_repository` with their default toolchain templates."""

load("@rules_rust//cargo:defs.bzl", "cargo_bootstrap_repository")
load("@rules_rust//crate_universe:defs.bzl", "crates_repository")

def _bootstrap_impl(_module_ctx):
    cargo_bootstrap_repository(
        name = "bootstrapped_hello",
        binary = "hello",
        cargo_lockfile = "//:Cargo.lock",
        cargo_toml = "//:Cargo.toml",
        srcs = ["//:src/main.rs"],
    )
    crates_repository(
        name = "crate_index",
        cargo_lockfile = "//:Cargo.lock",
        generator = "@cargo_bazel_bootstrap//:cargo-bazel",
        manifests = ["//:Cargo.toml"],
    )

bootstrap = module_extension(implementation = _bootstrap_impl)
