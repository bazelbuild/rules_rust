"""Experimental Miri rules. The driver and sysroot must match the nightly Rust toolchain."""

load("//rust/private:miri.bzl", _miri_test = "miri_test", _rust_miri_toolchain = "rust_miri_toolchain")

miri_test = _miri_test
rust_miri_toolchain = _rust_miri_toolchain
