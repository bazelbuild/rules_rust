"""Re-exports `crate` so that its repositories are named after this module."""

load("@rules_rust//crate_universe:extensions.bzl", _crate = "crate")

crate = _crate
