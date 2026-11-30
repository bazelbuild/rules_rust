# Experimental Miri tests

The proposed API wraps an existing test without replacing its ordinary native
test target:

```starlark
load("@rules_rust//rust:miri.bzl", "miri_test")

miri_test(
    name = "sdk_miri_test",
    crate = ":sdk_test",
    tags = ["manual"],
    timeout = "long",
)
```

The `crate` edge selects the nightly Rust channel and collects crate configuration.
An aspect rebuilds interpreted libraries with the direct Miri driver, using its
target compilation mode to preserve MIR. Procedural macros and build scripts
remain native. Features, dependency aliases, generated sources, build-script
flags, and `OUT_DIR` are taken from the existing crate graph.

The test executable is a compiled Rust launcher. It stages only declared runfiles
in a temporary execroot so paths embedded in generated sources and build-script
environment files continue to work. It then invokes the existing native process
wrapper and Miri. There is no generated shell launcher, `cargo test` invocation,
network download, or toolchain installation at test time. The launcher forwards
`--test_filter` and `--test_arg`; libtest runs with one thread by default. Miri's
isolation and aliasing checks remain enabled unless explicitly changed by the
caller.

## Toolchain contract and draft scope

This draft deliberately does not provision a compiler or build the Miri standard
library. The consumer must supply those as explicit Bazel inputs. In particular,
an ordinary downloaded Rust standard library is not a Miri sysroot.

```starlark
load("@rules_rust//rust:miri.bzl", "rust_miri_toolchain")

rust_miri_toolchain(
    name = "miri_impl",
    miri = ":pinned_miri_driver",
    runtime_files = [":pinned_driver_runtime"],
    sysroot_anchor = ":miri_sysroot/anchor",
    sysroot_files = [":miri_sysroot_files"],
    target_triple = "x86_64-unknown-linux-gnu",
)

toolchain(
    name = "miri_toolchain",
    exec_compatible_with = ["@platforms//os:linux", "@platforms//cpu:x86_64"],
    target_compatible_with = ["@platforms//os:linux", "@platforms//cpu:x86_64"],
    toolchain = ":miri_impl",
    toolchain_type = "@rules_rust//rust:miri_toolchain_type",
)
```

Register that target with `register_toolchains` or `--extra_toolchains`. Its driver,
runtime libraries, standard library, and the ordinary nightly Rust toolchain used
for native proc macros **must come from the same nightly**. Other Rust targets
continue using their original configuration.

Automatic, hermetic Miri sysroot construction and toolchain downloading are open
follow-up work. The initial execution scope is native Linux; cross-platform
execution and native C/C++ dependencies are not supported. Crate groups and the
full `rust_test` attribute surface also need follow-up coverage. Direct Miri
invocation is an unstable upstream interface, so these rules are experimental.

## Fixtures

With a matching Miri toolchain registered:

```text
bazel test //tools/miri:runner_test
bazel test //test/miri:miri_tests //test/miri:detects_aliasing_test
bazel test //test/miri:miri_tests --test_filter=config_destroy_drops_inner_config
bazel test //test/miri:miri_tests --noenable_runfiles
```

`miri_tests` exercises an inherited feature, generated source and environment
variables in both the root and a dependency, and a native proc macro with its own
dependency and compile data. It also exercises dropping an opaque boxed trait
object. `detects_aliasing_test` requires the invalid raw-pointer destruction
variant to fail with a Miri undefined-behavior diagnostic. The Miri fixtures are
manual so ordinary test sweeps do not require installing a Miri toolchain.

For local development, a sysroot can be prepared outside Bazel with a pinned
`cargo miri setup`, then exposed through a local repository together with that
nightly's `miri` and runtime libraries. Such a development fixture is not the
proposed hermetic provisioning solution and should not be used as CI setup.

Related designs: [rules_rust #3720](https://github.com/bazelbuild/rules_rust/issues/3720),
[rules_rust #4055](https://github.com/bazelbuild/rules_rust/pull/4055), and
[rules_rs experimental Miri](https://github.com/hermeticbuild/rules_rs/tree/8b2a2318c4c89cc43c9b92b1b2344b6c21a12e44/rs/experimental/miri).

🤖 tyoneda's Aimee
