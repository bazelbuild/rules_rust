"""A toolchain which provides a crate, as the pyo3 and prost toolchains do."""

load("@rules_rust//rust:defs.bzl", "rust_common")

_TOOLCHAIN_TYPE = Label(":toolchain_type")

def _runtime_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        runtime = ctx.attr.runtime,
    )]

runtime_toolchain = rule(
    doc = "A toolchain carrying the crate that users of the toolchain link.",
    implementation = _runtime_toolchain_impl,
    attrs = {
        "runtime": attr.label(
            doc = "The crate the toolchain provides.",
            providers = [rust_common.crate_info],
            mandatory = True,
        ),
    },
)

def _toolchain_runtime_impl(ctx):
    runtime = ctx.toolchains[_TOOLCHAIN_TYPE].runtime
    return [runtime[rust_common.crate_info], runtime[rust_common.dep_info]]

toolchain_runtime = rule(
    doc = "The crate of the resolved `runtime_toolchain`. The crate is only reachable through the toolchain.",
    implementation = _toolchain_runtime_impl,
    toolchains = [_TOOLCHAIN_TYPE],
)
