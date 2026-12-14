<!--
Copyright 2026 The Bazel Authors. All rights reserved.
SPDX-License-Identifier: Apache-2.0
-->

# Custom platform labels

This example supplies `crate.render_config(platforms_label = ...)` from a
transitive module. The platform dependency has different apparent names in the
root (`root_platforms`) and requesting module (`selected_platforms`), and neither
name is a dependency of `rules_rust`.

Run `bazel cquery 'set(//:libc //:root_libc //:legacy_libc)'` here to check generated
platform selectors for transitive, root, and legacy callers without compiling the
crate. No canonical repository name or root `inject_repo` is needed.

`platforms_label` can reference an ordinary exported file, without embedding a
sample triple:

```starlark
crate.render_config(
    platforms_label = "@my_platforms//:MODULE.bazel",
    platforms_template = "//rust:cfg_{triple}",
)
```

The label supplies only the caller-resolved repository. The repository-relative
`platforms_template` supplies the package and target naming pattern, and the
generator still substitutes `{triple}`. The anchor's package and target name are
ignored. Without `platforms_label`, `platforms_template` keeps its existing
behavior.

To repin the transitive module's lockfiles, run from `crates/`:

```sh
bazel fetch --repo_env=CARGO_BAZEL_REPIN=1 \
  --override_module=rules_rust=../../.. \
  --override_module=platform_labels_provider=../provider \
  @custom_platform_crates//libc
```
