"""Instantiates `cargo_bootstrap_repository` with its default toolchain templates."""

load("@rules_rust//cargo:defs.bzl", "cargo_bootstrap_repository")

def _bootstrap_impl(_module_ctx):
    cargo_bootstrap_repository(
        name = "bootstrapped_hello",
        binary = "hello",
        cargo_lockfile = "//:Cargo.lock",
        cargo_toml = "//:Cargo.toml",
        srcs = ["//:src/main.rs"],
    )

bootstrap = module_extension(implementation = _bootstrap_impl)
