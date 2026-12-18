# Copyright 2020 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""A module defining clippy rules"""

load("@bazel_skylib//lib:structs.bzl", "structs")
load("@rules_cc//cc:find_cc_toolchain.bzl", "use_cc_toolchain")
load("//rust/private:clippy_toolchain.bzl", "clippy_toolchain_from_driver", "find_clippy")
load("//rust/private:common.bzl", "rust_common")
load(
    "//rust/private:lint_test.bzl",
    "LINT_TEST_COMMON_ATTRS",
    "lint_test_aspect_impl",
    "lint_test_rule_impl",
    "platform_transition",
)
load(
    "//rust/private:providers.bzl",
    "CaptureClippyOutputInfo",
    "ClippyInfo",
    "ClippyOutputDiagnosticsInfo",
    "LintsInfo",
)
load(
    "//rust/private:rustc.bzl",
    "collect_deps",
    "collect_inputs",
    "construct_arguments",
    "get_error_format",
)
load(
    "//rust/private:utils.bzl",
    "determine_output_hash",
    "find_cc_toolchain",
    "find_toolchain",
)
load("//rust/settings:incompatible.bzl", "IncompatibleFlagInfo")

ClippyFlagsInfo = provider(
    doc = "Pass each value as an additional flag to clippy invocations",
    fields = {"clippy_flags": "List[string] Flags to pass to clippy"},
)

def _clippy_flag_impl(ctx):
    return ClippyFlagsInfo(clippy_flags = [f for f in ctx.build_setting_value if f != ""])

clippy_flag = rule(
    doc = (
        "Add a custom clippy flag from the command line with `--@rules_rust//rust/settings:clippy_flag`." +
        "Multiple uses are accumulated and appended after the extra_rustc_flags."
    ),
    implementation = _clippy_flag_impl,
    build_setting = config.string_list(flag = True, repeatable = True),
)

def _clippy_flags_impl(ctx):
    return ClippyFlagsInfo(clippy_flags = ctx.build_setting_value)

clippy_flags = rule(
    doc = (
        "Add custom clippy flags from the command line with `--@rules_rust//rust/settings:clippy_flags`."
    ),
    implementation = _clippy_flags_impl,
    build_setting = config.string_list(flag = True),
)

def get_clippy_ready_crate_info(target, aspect_ctx = None):
    """Check that a target is suitable for clippy and extract the `CrateInfo` provider from it.

    Args:
        target (Target): The target the aspect is running on.
        aspect_ctx (ctx, optional): The aspect's context object.

    Returns:
        CrateInfo, optional: A `CrateInfo` provider if clippy should be run or `None`.
    """

    # Ignore external targets
    if target.label.workspace_root.startswith("external"):
        return None

    # Targets with specific tags will not be formatted
    if aspect_ctx:
        ignore_tags = [
            "no_clippy",
            "no_lint",
            "nolint",
            "noclippy",
        ]
        for tag in aspect_ctx.rule.attr.tags:
            if tag.replace("-", "_").lower() in ignore_tags:
                return None

    # Obviously ignore any targets that don't contain `CrateInfo`
    if rust_common.crate_info in target:
        return target[rust_common.crate_info]
    elif rust_common.test_crate_info in target:
        return target[rust_common.test_crate_info].crate
    else:
        return None

def rust_clippy_action(
        ctx,
        clippy_executable = None,
        process_wrapper = None,
        crate_info = None,
        config = None,
        output = None,
        success_marker = None,
        cap_at_warnings = False,
        extra_clippy_flags = [],
        error_format = None,
        clippy_diagnostics_file = None,
        rust_toolchain = None,
        clippy_toolchain = None):
    """Run clippy with the specified parameters.

    Clippy comes from `clippy_executable` when set, run from the `rust_toolchain`'s
    sysroot as before `@rules_rust//rust/clippy:toolchain_type` existed. Otherwise
    it comes from `clippy_toolchain`, and failing that from the toolchains the
    caller resolved, through `find_clippy`. Callers which set neither must list
    `config_common.toolchain_type(rust_common.clippy_toolchain_type, mandatory = False)`
    in their `toolchains`.

    Args:
        ctx (ctx): The aspect's context object. This function should not read ctx.attr, but it might read ctx.rule.attr
        clippy_executable (File, optional): A `clippy-driver` to run instead of the one of the resolved
            `clippy_toolchain`. It is the only input added for Clippy, so it must find `librustc_driver` itself.
        process_wrapper (File): An executable process wrapper that can run clippy, usually @rules_rust//utils/process_wrapper
        crate_info (CrateInfo): The source crate information
        config (File): The clippy configuration file. Reference: https://doc.rust-lang.org/clippy/configuration.html#configuring-clippy
        output (File): The output file for clippy stdout/stderr. If None, no output will be captured
        success_marker (File): A file that will be written if clippy succeeds
        cap_at_warnings (bool): If set, it will cap all reports as warnings, allowing the build to continue even with clippy failures
        extra_clippy_flags (List[str]): A list of extra options to pass to clippy. If not set, every warnings will be turned into errors
        error_format (str): Which error format to use. Must be acceptable by rustc: https://doc.rust-lang.org/beta/rustc/command-line-arguments.html#--error-format-control-how-errors-are-produced
        clippy_diagnostics_file (File): File to output diagnostics to. If None, no diagnostics will be written
        rust_toolchain (ToolchainInfo, optional): The `rust_toolchain` to compile the crate against. Defaults to
            the one the caller resolved, through `find_toolchain`.
        clippy_toolchain (ToolchainInfo, optional): The `clippy_toolchain` to run, as returned by `find_clippy`: its
            `clippy_driver` runs with its `sysroot_anchor` as `--sysroot` and its `all_files` as inputs.
            Ignored when `clippy_executable` is set.

    Returns:
        None
    """
    for name, value in (("process_wrapper", process_wrapper), ("crate_info", crate_info), ("config", config)):
        if value == None:
            fail("rust_clippy_action: `{}` is required".format(name))

    if rust_toolchain == None:
        rust_toolchain = find_toolchain(ctx)
    if clippy_executable:
        clippy_toolchain = clippy_toolchain_from_driver(ctx, rust_toolchain, clippy_executable)
    elif clippy_toolchain == None:
        clippy_toolchain = find_clippy(ctx, rust_toolchain)
        if not clippy_toolchain:
            fail("{}: no `clippy_toolchain` is registered for the current platform and the `rust_toolchain` has no `clippy_driver`".format(ctx.label))

    cc_toolchain, feature_configuration = find_cc_toolchain(ctx)

    dep_info, build_info, _ = collect_deps(
        deps = crate_info.deps.to_list(),
        proc_macro_deps = crate_info.proc_macro_deps.to_list(),
        aliases = crate_info.aliases,
        extra_named_deps = crate_info.extra_named_deps,
    )

    # Gather the necessary rust flags to apply lints, if they were provided.
    clippy_flags = []
    lint_files = []
    if hasattr(ctx.rule.attr, "lint_config") and ctx.rule.attr.lint_config:
        clippy_flags = clippy_flags + \
                       ctx.rule.attr.lint_config[LintsInfo].rustc_lint_flags + \
                       ctx.rule.attr.lint_config[LintsInfo].clippy_lint_flags
        lint_files = lint_files + \
                     ctx.rule.attr.lint_config[LintsInfo].rustc_lint_files + \
                     ctx.rule.attr.lint_config[LintsInfo].clippy_lint_files

    compile_inputs, out_dir, build_env_files, build_flags_files, linkstamp_outs, ambiguous_libs = collect_inputs(
        ctx,
        ctx.rule.file,
        ctx.rule.files,
        # Clippy doesn't need to invoke transitive linking, therefore doesn't need linkstamps.
        depset([]),
        rust_toolchain,
        cc_toolchain,
        feature_configuration,
        crate_info,
        dep_info,
        build_info,
        lint_files,
        sysroot_files = clippy_toolchain.all_files,
        depend_on_metadata = True,
    )

    if clippy_diagnostics_file:
        crate_info_dict = structs.to_dict(crate_info)
        crate_info_dict["rustc_output"] = clippy_diagnostics_file
        crate_info = rust_common.create_crate_info(**crate_info_dict)

    # Clippy writes a `.rmeta` to check the crate. Left to `--out-dir` it has the name of
    # the one the crate's metadata action declares, which without a sandbox (Windows) is
    # there already and read-only. The path is declared so its directory exists.
    emit = ["dep-info", "metadata"]
    clippy_rmeta = None
    marker = output or success_marker or clippy_diagnostics_file
    if crate_info.metadata and marker:
        clippy_rmeta = ctx.actions.declare_file(
            "_clippy_rmeta/{}/{}".format(marker.basename, crate_info.metadata.basename),
            sibling = marker,
        )
        emit = ["dep-info", ("metadata", clippy_rmeta)]

    args, env = construct_arguments(
        depend_on_metadata = True,
        ctx = ctx,
        attr = ctx.rule.attr,
        file = ctx.file,
        toolchain = rust_toolchain,
        tool_file = clippy_toolchain.clippy_driver,
        sysroot_anchor = clippy_toolchain.sysroot_anchor,
        tool_flags = clippy_toolchain.extra_clippy_flags,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_info = crate_info,
        dep_info = dep_info,
        linkstamp_outs = linkstamp_outs,
        ambiguous_libs = ambiguous_libs,
        output_hash = determine_output_hash(crate_info.root, ctx.label),
        rust_flags = [],
        out_dir = out_dir,
        build_env_files = build_env_files,
        build_flags_files = build_flags_files,
        emit = emit,
        skip_expanding_rustc_env = True,
        use_json_output = bool(clippy_diagnostics_file),
        error_format = error_format,
    )

    if crate_info.is_test:
        args.rustc_flags.add("--test")

    # Then append the clippy flags specified from the command line, so they override what is
    # specified on the library.
    clippy_flags += extra_clippy_flags

    outputs = []

    if output != None:
        args.process_wrapper_flags.add("--stderr-file", output)
        outputs.append(output)

    if success_marker != None:
        args.process_wrapper_flags.add("--touch-file", success_marker)
        outputs.append(success_marker)

    if clippy_flags or lint_files:
        args.rustc_flags.add_all(clippy_flags)
    else:
        # The user didn't provide any clippy flags explicitly so we apply conservative defaults.

        # Turn any warnings from clippy or rustc into an error, as otherwise
        # Bazel will consider the execution result of the aspect to be "success",
        # and Clippy won't be re-triggered unless the source file is modified.
        args.rustc_flags.add("-Dwarnings")

    if cap_at_warnings:
        # If we are capturing the output, we want the build system to be able to keep going
        # and consume the output. Some clippy lints are denials, so we cap everything at warn.
        args.rustc_flags.add("--cap-lints=warn")

    # Upstream clippy requires one of these two filenames or it silently uses
    # the default config. Enforce the naming so users are not confused.
    valid_config_file_names = [".clippy.toml", "clippy.toml"]
    if config.basename not in valid_config_file_names:
        fail("The clippy config file must be named one of: {}".format(valid_config_file_names))
    env["CLIPPY_CONF_DIR"] = "${{pwd}}/{}".format(config.dirname)
    compile_inputs = depset([config], transitive = [compile_inputs])

    ctx.actions.run(
        executable = process_wrapper,
        inputs = compile_inputs,
        outputs = outputs + [x for x in [clippy_diagnostics_file, clippy_rmeta] if x],
        env = env,
        tools = [clippy_toolchain.clippy_driver],
        arguments = args.all,
        mnemonic = "Clippy",
        progress_message = "Running Clippy on %{label}",
        toolchain = "@rules_rust//rust:toolchain_type",
        execution_requirements = {"supports-path-mapping": ""} if args.supports_path_mapping else None,
    )

def _clippy_aspect_impl(target, ctx):
    # Exit early if a target already has a clippy output group. This
    # can be useful for rules which always want to inhibit clippy.
    if OutputGroupInfo in target:
        if hasattr(target[OutputGroupInfo], "clippy_checks"):
            return []

    crate_info = get_clippy_ready_crate_info(target, ctx)
    if not crate_info:
        return [ClippyInfo(output = depset([]))]

    rust_toolchain = find_toolchain(ctx)
    clippy_toolchain = find_clippy(ctx, rust_toolchain)
    if not clippy_toolchain:
        fail("{}: no `clippy_toolchain` is registered for the current platform and the `rust_toolchain` has no `clippy_driver`".format(ctx.label))

    # For remote execution purposes, the clippy_out file must be a sibling of crate_info.output
    # or rustc may fail to create intermediate output files because the directory does not exist.
    if ctx.attr._capture_output[CaptureClippyOutputInfo].capture_output:
        clippy_out = ctx.actions.declare_file(ctx.label.name + ".clippy.out", sibling = crate_info.output)
        clippy_success_marker = None
    else:
        # A marker file indicating clippy has executed successfully.
        # This file is necessary because "ctx.actions.run" mandates an output.
        clippy_success_marker = ctx.actions.declare_file(ctx.label.name + ".clippy.ok", sibling = crate_info.output)
        clippy_out = None

    use_clippy_error_format = ctx.attr._incompatible_change_clippy_error_format[IncompatibleFlagInfo].enabled
    error_format = get_error_format(
        ctx.attr,
        "_clippy_error_format" if use_clippy_error_format else "_error_format",
    )

    clippy_flags = ctx.attr._clippy_flags[ClippyFlagsInfo].clippy_flags

    if hasattr(ctx.attr, "_clippy_flag"):
        clippy_flags = clippy_flags + ctx.attr._clippy_flag[ClippyFlagsInfo].clippy_flags

    clippy_diagnostics = None
    if ctx.attr._clippy_output_diagnostics[ClippyOutputDiagnosticsInfo].output_diagnostics:
        clippy_diagnostics = ctx.actions.declare_file(ctx.label.name + ".clippy.diagnostics", sibling = crate_info.output)

    # Run clippy using the extracted function
    rust_clippy_action(
        ctx = ctx,
        rust_toolchain = rust_toolchain,
        clippy_toolchain = clippy_toolchain,
        process_wrapper = ctx.executable._process_wrapper,
        crate_info = crate_info,
        config = ctx.file._config,
        output = clippy_out,
        cap_at_warnings = clippy_out != None or clippy_diagnostics != None,  # Collecting output for a tool -> cap so the build continues.
        success_marker = clippy_success_marker,
        extra_clippy_flags = clippy_flags,
        error_format = error_format,
        clippy_diagnostics_file = clippy_diagnostics,
    )

    clippy_checks = [file for file in [clippy_out, clippy_success_marker] if file != None]
    output_group_info = {"clippy_checks": depset(clippy_checks)}
    if clippy_diagnostics:
        output_group_info["clippy_output"] = depset([clippy_diagnostics])

    return [
        OutputGroupInfo(**output_group_info),
        ClippyInfo(output = depset([clippy_out])),
    ]

# Example: Run the clippy checker on all targets in the codebase.
#   bazel build --aspects=@rules_rust//rust:defs.bzl%rust_clippy_aspect \
#               --output_groups=clippy_checks \
#               //...
rust_clippy_aspect = aspect(
    fragments = ["cpp"],
    attrs = {
        "_capture_output": attr.label(
            doc = "Value of the `capture_clippy_output` build setting",
            default = Label("//rust/settings:capture_clippy_output"),
        ),
        "_clippy_error_format": attr.label(
            doc = "The desired `--error-format` flags for clippy",
            default = "//rust/settings:clippy_error_format",
        ),
        "_clippy_flag": attr.label(
            doc = "Arguments to pass to clippy." +
                  "Multiple uses are accumulated and appended after the extra_rustc_flags.",
            default = Label("//rust/settings:clippy_flag"),
        ),
        "_clippy_flags": attr.label(
            doc = "Arguments to pass to clippy",
            default = Label("//rust/settings:clippy_flags"),
        ),
        "_clippy_output_diagnostics": attr.label(
            doc = "Value of the `clippy_output_diagnostics` build setting",
            default = "//rust/settings:clippy_output_diagnostics",
        ),
        "_config": attr.label(
            doc = "The `clippy.toml` file used for configuration",
            allow_single_file = True,
            default = Label("//rust/settings:clippy.toml"),
        ),
        "_error_format": attr.label(
            doc = "The desired `--error-format` flags for rustc",
            default = "//rust/settings:error_format",
        ),
        "_extra_rustc_flag": attr.label(
            default = Label("//rust/settings:extra_rustc_flag"),
        ),
        "_incompatible_change_clippy_error_format": attr.label(
            doc = "Whether to use the _clippy_error_format attribute",
            default = "//rust/settings:incompatible_change_clippy_error_format",
        ),
        "_per_crate_rustc_flag": attr.label(
            default = Label("//rust/settings:per_crate_rustc_flag"),
        ),
        "_process_wrapper": attr.label(
            doc = "A process wrapper for running clippy on all platforms",
            default = Label("//util/process_wrapper"),
            executable = True,
            cfg = "exec",
        ),
    },
    provides = [ClippyInfo],
    required_providers = [
        [rust_common.crate_info],
        [rust_common.test_crate_info],
    ],
    toolchains = [
        str(Label("//rust:toolchain_type")),
        config_common.toolchain_type(rust_common.clippy_toolchain_type, mandatory = False),
    ] + use_cc_toolchain(mandatory = False),
    implementation = _clippy_aspect_impl,
    doc = """\
Executes the clippy checker on specified targets.

This aspect applies to existing rust_library, rust_test, and rust_binary rules.

As an example, if the following is defined in `examples/hello_lib/BUILD.bazel`:

```python
load("@rules_rust//rust:defs.bzl", "rust_library", "rust_test")

rust_library(
    name = "hello_lib",
    srcs = ["src/lib.rs"],
)

rust_test(
    name = "greeting_test",
    srcs = ["tests/greeting.rs"],
    deps = [":hello_lib"],
)
```

Then the targets can be analyzed with clippy using the following command:

```output
$ bazel build --aspects=@rules_rust//rust:defs.bzl%rust_clippy_aspect \
              --output_groups=clippy_checks //hello_lib:all
```
""",
)

def _rust_clippy_rule_impl(ctx):
    clippy_ready_targets = [dep for dep in ctx.attr.deps if "clippy_checks" in dir(dep[OutputGroupInfo])]
    files = depset([], transitive = [dep[OutputGroupInfo].clippy_checks for dep in clippy_ready_targets])
    return [DefaultInfo(files = files)]

rust_clippy = rule(
    implementation = _rust_clippy_rule_impl,
    attrs = {
        "deps": attr.label_list(
            doc = "Rust targets to run clippy on.",
            providers = [
                [rust_common.crate_info],
                [rust_common.test_crate_info],
            ],
            aspects = [rust_clippy_aspect],
        ),
    },
    doc = """\
Executes the clippy checker on a specific target.

Similar to `rust_clippy_aspect`, but allows specifying a list of dependencies \
within the build system.

For example, given the following example targets:

```python
load("@rules_rust//rust:defs.bzl", "rust_library", "rust_test")

rust_library(
    name = "hello_lib",
    srcs = ["src/lib.rs"],
)

rust_test(
    name = "greeting_test",
    srcs = ["tests/greeting.rs"],
    deps = [":hello_lib"],
)
```

Rust clippy can be set as a build target with the following:

```python
load("@rules_rust//rust:defs.bzl", "rust_clippy")

rust_clippy(
    name = "hello_library_clippy",
    testonly = True,
    deps = [
        ":hello_lib",
        ":greeting_test",
    ],
)
```
""",
)

RustClippyTestInfo = provider(
    doc = "Clippy check outputs collected by `rust_clippy_test` from the underlying `rust_clippy_aspect`.",
    fields = {
        "checks": "depset[File]: Clippy markers for the visited target plus every crate reached via `deps`, `proc_macro_deps`, and `crate`.",
        "direct": "depset[File]: Clippy markers for the visited target only.",
    },
)

# clippy contributes to two output groups: `clippy_checks` (`.clippy.ok`
# marker in the default config, `.clippy.out` when `capture_clippy_output`
# is on) and `clippy_output` (`.clippy.diagnostics` JSON when
# `clippy_output_diagnostics` is on). Capture modes make clippy exit 0 even
# on real issues, so the runner inspects file contents to decide pass/fail.
_CLIPPY_OUTPUT_GROUPS = ["clippy_checks", "clippy_output"]

def _rust_clippy_test_aspect_impl(target, ctx):
    return lint_test_aspect_impl(target, ctx, RustClippyTestInfo, _CLIPPY_OUTPUT_GROUPS)

def _rust_clippy_test_impl(ctx):
    return lint_test_rule_impl(ctx, RustClippyTestInfo, _CLIPPY_OUTPUT_GROUPS)

_rust_clippy_test_aspect = aspect(
    implementation = _rust_clippy_test_aspect_impl,
    attr_aspects = ["deps", "proc_macro_deps", "crate"],
    requires = [rust_clippy_aspect],
    provides = [RustClippyTestInfo],
    doc = "Walks `deps`/`proc_macro_deps`/`crate` and rolls up the markers produced by `rust_clippy_aspect` into a transitive `RustClippyTestInfo`.",
)

rust_clippy_test = rule(
    implementation = _rust_clippy_test_impl,
    attrs = dict(LINT_TEST_COMMON_ATTRS, **{
        "targets": attr.label_list(
            doc = "Rust targets to run clippy on.",
            providers = [
                [rust_common.crate_info],
                [rust_common.test_crate_info],
            ],
            aspects = [_rust_clippy_test_aspect],
            cfg = platform_transition,
        ),
    }),
    test = True,
    doc = """\
A test rule that runs `clippy` over a set of Rust targets.

By default (`transitive = False`), only the exact targets listed are checked. Set
`transitive = True` to walk `deps`, `proc_macro_deps`, and `crate` so that listing a
top-level target checks its whole crate graph.

The clippy actions run during the build phase, so a clippy failure fails `bazel test` before
the test executable is invoked. The rule also exposes the collected markers under the
`clippy_checks` output group, so `bazel build //x:my_clippy_test --output_groups=clippy_checks`
drives the clippy actions without running the test.

When `capture_clippy_output` or `clippy_output_diagnostics` is set globally clippy exits 0
even on real issues; in that case the runner inspects the captured stderr / JSON diagnostics
and reports the verdict.

An optional `platform` attribute transitions `targets` to the given platform before running
clippy.

Example:

```python
load("@rules_rust//rust:defs.bzl", "rust_binary", "rust_clippy_test", "rust_library")

rust_library(
    name = "lib",
    srcs = ["src/lib.rs"],
    edition = "2021",
)

rust_binary(
    name = "app",
    srcs = ["src/main.rs"],
    edition = "2021",
    deps = [":lib"],
)

rust_clippy_test(
    name = "clippy_app_only_test",
    targets = [":app"],
)

rust_clippy_test(
    name = "clippy_tree_test",
    targets = [":app"],
    transitive = True,
)
```

Targets tagged `no_clippy`, `no_lint`, `nolint`, or `noclippy` are skipped.
""",
)

def _capture_clippy_output_impl(ctx):
    """Implementation of the `capture_clippy_output` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the CaptureClippyOutputInfo provider
    """
    return [CaptureClippyOutputInfo(capture_output = ctx.build_setting_value)]

capture_clippy_output = rule(
    doc = "Control whether to print clippy output or store it to a file, using the configured error_format.",
    implementation = _capture_clippy_output_impl,
    build_setting = config.bool(flag = True),
)

def _clippy_output_diagnostics_impl(ctx):
    """Implementation of the `clippy_output_diagnostics` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the CaptureClippyOutputInfo provider
    """
    return [ClippyOutputDiagnosticsInfo(output_diagnostics = ctx.build_setting_value)]

clippy_output_diagnostics = rule(
    doc = (
        "Setting this flag from the command line with `--@rules_rust//rust/settings:clippy_output_diagnostics` " +
        "makes rules_rust save lippy json output (suitable for consumption by rust-analyzer) in a file, " +
        "available from the `clippy_output` output group. This is the clippy equivalent of " +
        "`@rules_rust//settings:rustc_output_diagnostics`."
    ),
    implementation = _clippy_output_diagnostics_impl,
    build_setting = config.bool(flag = True),
)
