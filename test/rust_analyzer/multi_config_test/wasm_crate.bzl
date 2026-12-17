"""A rule building a crate for wasm32 behind a transition, as `rust_wasm_bindgen` does."""

load("@rules_rust//rust:defs.bzl", "rust_analyzer_aspect", "rust_common")

def _wasm_transition_impl(_settings, _attr):
    return {"//command_line_option:platforms": str(Label("@rules_rust//rust/platform:wasm32"))}

_wasm_transition = transition(
    implementation = _wasm_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _wasm_crate_impl(ctx):
    # Nothing of rust-analyzer's is forwarded: the aspect on `crate` is enough.
    return [DefaultInfo(files = ctx.attr.crate[0][DefaultInfo].files)]

wasm_crate = rule(
    implementation = _wasm_crate_impl,
    doc = "Builds `crate` for `wasm32-unknown-unknown`.",
    attrs = {
        "crate": attr.label(
            doc = "The crate to build for wasm32.",
            aspects = [rust_analyzer_aspect],
            cfg = _wasm_transition,
            mandatory = True,
            providers = [rust_common.crate_info],
        ),
        "_allowlist_function_transition": attr.label(
            default = Label("@bazel_tools//tools/allowlists/function_transition_allowlist"),
        ),
    },
)
