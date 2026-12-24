"""A test-only rule for unit testing `rustc_compile_action`.

The rule compiles an `rlib` by calling `rustc_compile_action` directly, the way
rules and aspects outside of this repository do, and exposes the arguments of
that call as attributes so tests can cover them one at a time. Add an attribute
here when a test needs another argument.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "use_cc_toolchain")

# buildifier: disable=bzl-visibility
load("//rust/private:common.bzl", "COMMON_PROVIDERS")

# buildifier: disable=bzl-visibility
load("//rust/private:providers.bzl", "CrateInfo", "DepInfo")

# buildifier: disable=bzl-visibility
load("//rust/private:rust.bzl", "RUSTC_ATTRS")

# buildifier: disable=bzl-visibility
load("//rust/private:rustc.bzl", "rustc_compile_action")

# buildifier: disable=bzl-visibility
load(
    "//rust/private:utils.bzl",
    "compute_crate_name",
    "determine_lib_name",
    "determine_output_hash",
    "find_toolchain",
    "generate_output_diagnostics",
    "get_edition",
    "transform_deps",
)

def _alias_key(target, kind):
    if kind == "target":
        return target

    # protobuf's Rust aspect only holds the providers of a dependency and has
    # no `Target` to key `aliases` with, so it passes this instead. It is not a
    # supported interface. A stable `rust_common` API for such callers is
    # tracked by https://github.com/bazelbuild/rules_rust/issues/601
    return struct(label = target[CrateInfo].owner)

def _rustc_compile_action_library_impl(ctx):
    toolchain = find_toolchain(ctx)
    crate_name = compute_crate_name(ctx.workspace_name, ctx.label, toolchain, ctx.attr.crate_name)

    # Assume the first file in srcs is the crate root.
    crate_root = ctx.files.srcs[0]

    output_hash = determine_output_hash(crate_root, ctx.label)
    rust_lib = ctx.actions.declare_file(determine_lib_name(crate_name, "rlib", toolchain, output_hash))

    return rustc_compile_action(
        ctx = ctx,
        attr = ctx.attr,
        toolchain = toolchain,
        output_hash = output_hash,
        # buildifier: disable=unsorted-dict-items
        crate_info_dict = dict(
            name = crate_name,
            type = "rlib",
            root = crate_root,
            srcs = ctx.files.srcs,
            deps = transform_deps(ctx.attr.deps),
            proc_macro_deps = [],
            aliases = {
                _alias_key(target, ctx.attr.alias_key_kind): name
                for target, name in ctx.attr.aliases.items()
            },
            output = rust_lib,
            rustc_output = generate_output_diagnostics(ctx, rust_lib),
            metadata = None,
            metadata_supports_pipelining = False,
            rustc_rmeta_output = None,
            edition = get_edition(ctx.attr, toolchain, ctx.label),
            rustc_env = {},
            is_test = False,
            data = depset([]),
            compile_data = depset([]),
            compile_data_targets = depset([]),
            owner = ctx.label,
        ),
    )

rustc_compile_action_library = rule(
    implementation = _rustc_compile_action_library_impl,
    provides = COMMON_PROVIDERS,
    attrs = {
        "alias_key_kind": attr.string(
            doc = "What `aliases` is keyed with in the call: the `Target`, or a `struct(label = ...)` standing in for it.",
            default = "target",
            values = ["target", "struct"],
        ),
        "aliases": attr.label_keyed_string_dict(
            doc = "Dependencies, mapped to the name each is made available under.",
            providers = [[CrateInfo, DepInfo]],
        ),
        "crate_name": attr.string(),
        "deps": attr.label_list(providers = [[CrateInfo, DepInfo]]),
        "edition": attr.string(default = "2021"),
        "srcs": attr.label_list(allow_files = True),
        "_cc_toolchain": attr.label(default = Label("@bazel_tools//tools/cpp:current_cc_toolchain")),
    } | RUSTC_ATTRS,
    fragments = ["cpp"],
    toolchains = [
        str(Label("//rust:toolchain_type")),
    ] + use_cc_toolchain(mandatory = False),
)
