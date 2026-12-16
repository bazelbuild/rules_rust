"""# Cargo

Common definitions for the `@rules_rust//cargo` package
"""

load(
    "//cargo:cargo_build_script.bzl",
    _cargo_build_script = "cargo_build_script",
)
load(
    "//cargo:cargo_toolchain.bzl",
    _cargo_toolchain = "cargo_toolchain",
    _cargo_toolchain_alias = "cargo_toolchain_alias",
)
load(
    "//cargo:extract_cargo_lints.bzl",
    _extract_cargo_lints = "extract_cargo_lints",
)
load(
    "//cargo/private:cargo_toml_env_vars.bzl",
    _cargo_toml_env_vars = "cargo_toml_env_vars",
)

cargo_build_script = _cargo_build_script

cargo_toolchain = _cargo_toolchain
cargo_toolchain_alias = _cargo_toolchain_alias

extract_cargo_lints = _extract_cargo_lints

cargo_toml_env_vars = _cargo_toml_env_vars
