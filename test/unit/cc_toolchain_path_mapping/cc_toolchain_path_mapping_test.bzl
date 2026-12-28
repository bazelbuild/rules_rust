"""Tests which Rustc actions are path mapped, depending on what the C++ toolchain and native deps add to them."""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "action_config", "env_entry", "env_set", "feature", "flag_group", "flag_set", "tool")
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load("//rust:defs.bzl", "rust_binary", "rust_library")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")
load("//test/unit:common.bzl", "assert_argv_contains")

_SOURCE_LINKER = "/usr/bin/not-a-generated-linker"

def _cc_toolchain_config_impl(ctx):
    files = []
    linker_tool = tool(path = _SOURCE_LINKER)
    flags = ["-Wl,--as-needed"]
    env_sets = []

    if ctx.attr.generated_linker:
        linker = ctx.actions.declare_file(ctx.label.name + "/linker")
        ctx.actions.write(linker, "", is_executable = True)
        files.append(linker)
        linker_tool = tool(tool = linker)

    # The script path and the `LIB` directory are plain strings because Bazel
    # 7 does not expand `%{path:...}`. They need that form to be path mapped.
    if ctx.attr.generated_flag:
        script = ctx.actions.declare_file(ctx.label.name + "/linker.ld")
        ctx.actions.write(script, "SECTIONS {}")
        files.append(script)
        flags = ["-Wl,-T," + script.path] + flags
    if ctx.attr.generated_env:
        lib = ctx.actions.declare_file(ctx.label.name + "/lib/placeholder")
        ctx.actions.write(lib, "")
        files.append(lib)
        env_sets = [env_set(
            actions = [ACTION_NAMES.cpp_link_executable],
            env_entries = [env_entry(
                key = "LIB",
                value = lib.dirname,
            )],
        )]

    return [
        DefaultInfo(files = depset(files)),
        cc_common.create_cc_toolchain_config_info(
            ctx = ctx,
            action_configs = [action_config(
                action_name = ACTION_NAMES.cpp_link_executable,
                enabled = True,
                tools = [linker_tool],
            )],
            features = [feature(
                name = "link_inputs",
                enabled = True,
                flag_sets = [flag_set(
                    actions = [ACTION_NAMES.cpp_link_executable],
                    flag_groups = [flag_group(flags = flags)],
                )],
                env_sets = env_sets,
            )],
            toolchain_identifier = "path-mapping-test-toolchain",
            host_system_name = "unknown",
            target_system_name = "unknown",
            target_cpu = "unknown",
            target_libc = "unknown",
            compiler = "unknown",
            abi_version = "unknown",
            abi_libc_version = "unknown",
        ),
    ]

_cc_toolchain_config = rule(
    implementation = _cc_toolchain_config_impl,
    attrs = {
        "generated_env": attr.bool(
            doc = "Whether the `LIB` directory in the link environment is generated.",
        ),
        "generated_flag": attr.bool(
            doc = "Whether a link argument names a generated linker script.",
        ),
        "generated_linker": attr.bool(
            doc = "Whether the linker is a generated file.",
        ),
    },
    provides = [CcToolchainConfigInfo],
)

def _generated_linkopts_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + "/linker.ld")
    ctx.actions.write(script, "SECTIONS {}")
    return [CcInfo(linking_context = cc_common.create_linking_context(
        linker_inputs = depset([cc_common.create_linker_input(
            owner = ctx.label,
            user_link_flags = ["-Wl,-T," + script.path],
            additional_inputs = depset([script]),
        )]),
    ))]

_generated_linkopts = rule(
    doc = "A native dependency with the path of a generated linker script in its `linkopts`.",
    implementation = _generated_linkopts_impl,
)

def _subject_transition_impl(settings, attr):
    return {
        "//command_line_option:extra_toolchains": attr.extra_toolchains,
        "//command_line_option:platforms": attr.platform or settings["//command_line_option:platforms"],
    }

_subject_transition = transition(
    implementation = _subject_transition_impl,
    inputs = ["//command_line_option:platforms"],
    outputs = [
        "//command_line_option:extra_toolchains",
        "//command_line_option:platforms",
    ],
)

_RustcActionsInfo = provider(
    doc = "The actions of a Rust target built with the test toolchains.",
    fields = {"actions": "list[Action]: The actions of the target."},
)

def _subject_impl(ctx):
    return [
        _RustcActionsInfo(actions = ctx.attr.target[0].actions),
        # The target can not be built with the test toolchains, so keep
        # `bazel coverage` from collecting (and building) it through `target`.
        coverage_common.instrumented_files_info(ctx),
    ]

_subject = rule(
    implementation = _subject_impl,
    attrs = {
        "extra_toolchains": attr.string_list(),
        "platform": attr.string(),
        "target": attr.label(cfg = _subject_transition),
    },
)

def _generated_paths(ctx, action, prefix, suffix):
    """Finds the generated paths of the arguments with a prefix and a suffix.

    The paths are matched by suffix since the configuration the toolchain's
    files are built in differs across Bazel versions.
    """
    output_root = ctx.bin_dir.path.split("/")[0] + "/"
    return [
        arg[len(prefix):]
        for arg in action.argv
        if arg.startswith(prefix + output_root) and arg.endswith(suffix)
    ]

def _path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    action = [action for action in target[_RustcActionsInfo].actions if action.mnemonic == "Rustc"][0]

    # Starlark cannot read the execution requirements of an action. With
    # `--experimental_output_paths=strip`, `action.argv` expands `Args` with
    # the action's path mapper, so the action advertises
    # `supports-path-mapping` exactly when its output is under `bazel-out/cfg`.
    mapped = ctx.attr.mapped and ctx.attr.strip
    for path in _generated_paths(ctx, action, "--out-dir=", ctx.label.package):
        asserts.equals(env, mapped, path.split("/")[1] == "cfg", path)

    # The generated paths the C++ toolchain adds are strings that Bazel does
    # not path map until it includes https://github.com/bazelbuild/bazel/pull/30789.
    for prefix, suffix in ctx.attr.unmapped_args.items():
        paths = _generated_paths(ctx, action, prefix, suffix)
        asserts.equals(env, 1, len(paths), "Expected one `{}...{}` in {}".format(prefix, suffix, action.argv))
        for path in paths:
            asserts.false(env, path.split("/")[1] == "cfg", path)

    # A `File` is path mapped whenever the action is.
    for prefix, suffix in ctx.attr.file_args.items():
        paths = _generated_paths(ctx, action, prefix, suffix)
        asserts.equals(env, 1, len(paths), "Expected one `{}...{}` in {}".format(prefix, suffix, action.argv))
        for path in paths:
            asserts.equals(env, mapped, path.split("/")[1] == "cfg", path)

    for arg in ctx.attr.expected_args:
        assert_argv_contains(env, action, arg)

    return analysistest.end(env)

# Without `--experimental_output_paths=strip` nothing is path mapped and the
# tests could not tell which actions support it. Where analysis tests can
# set the flag they do, so every build checks it.
_FORCE_STRIP = bazel_features.rules.analysis_tests_can_transition_on_experimental_incompatible_flags

def _test_rule(linker_preference, cc_common_supports_path_mapping):
    config_settings = {
        str(Label("//rust/settings:experimental_cc_common_supports_path_mapping")): cc_common_supports_path_mapping,
        str(Label("//rust/settings:toolchain_linker_preference")): linker_preference,
    }
    if _FORCE_STRIP:
        config_settings["//command_line_option:experimental_output_paths"] = "strip"
    return analysistest.make(
        _path_mapping_test_impl,
        attrs = {
            "expected_args": attr.string_list(
                doc = "Arguments the action must have.",
            ),
            "file_args": attr.string_dict(
                doc = "Prefix and suffix of arguments that hold a generated `File`.",
            ),
            "mapped": attr.bool(
                doc = "Whether the action is expected to support path mapping.",
                mandatory = True,
            ),
            "strip": attr.bool(
                doc = "Whether `--experimental_output_paths=strip` is set.",
            ),
            "unmapped_args": attr.string_dict(
                doc = "Prefix and suffix of arguments that hold a generated path Bazel does not map.",
            ),
        },
        config_settings = config_settings,
    )

_cc_linker_test = _test_rule("cc", False)
_cc_linker_mapped_cc_common_test = _test_rule("cc", True)
_rust_linker_test = _test_rule("rust", False)

def _cc_toolchain(name, **kwargs):
    _cc_toolchain_config(
        name = name + "_config",
        **kwargs
    )
    cc_toolchain(
        name = name + "_impl",
        all_files = name + "_config",
        compiler_files = name + "_config",
        dwp_files = name + "_config",
        linker_files = name + "_config",
        objcopy_files = name + "_config",
        strip_files = name + "_config",
        toolchain_config = name + "_config",
        toolchain_identifier = "path-mapping-test-toolchain",
    )
    native.toolchain(
        name = name,
        toolchain = name + "_impl",
        toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
    )

def cc_toolchain_path_mapping_test_suite(name):
    """Registers tests for which Rustc actions are path mapped.

    Args:
        name (str): The name of the test suite.
    """
    package = native.package_name()

    _cc_toolchain(name = "source_cc_toolchain")
    _cc_toolchain(
        name = "generated_linker_cc_toolchain",
        generated_linker = True,
    )
    _cc_toolchain(
        name = "generated_flag_cc_toolchain",
        generated_flag = True,
    )
    _cc_toolchain(
        name = "generated_env_cc_toolchain",
        generated_env = True,
    )

    # A Rust toolchain for Windows GNU with no `dlltool`, so its path is
    # derived from the linker of the C++ toolchain.
    native.constraint_setting(name = "mock")
    native.constraint_value(
        name = "windows_gnu_mock",
        constraint_setting = ":mock",
    )
    native.platform(
        name = "windows_gnu",
        constraint_values = [":windows_gnu_mock"],
    )
    rust_stdlib_filegroup(
        name = "std_libs",
        srcs = [],
    )
    for tool_name in ["mock_rustc", "mock_rustdoc"]:
        write_file(
            name = tool_name,
            out = tool_name + ".exe",
            content = [],
            is_executable = True,
        )
    rust_toolchain(
        name = "windows_gnu_rust_toolchain_impl",
        allocator_library = "//rust/private/cc:empty",
        binary_ext = ".exe",
        dylib_ext = ".dll",
        exec_triple = "x86_64-unknown-linux-gnu",
        global_allocator_library = "//rust/private/cc:empty",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "x86_64-pc-windows-gnu",
    )
    native.toolchain(
        name = "windows_gnu_rust_toolchain",
        target_compatible_with = [":windows_gnu_mock"],
        toolchain = ":windows_gnu_rust_toolchain_impl",
        toolchain_type = "@rules_rust//rust:toolchain",
    )

    rust_binary(
        name = "binary",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual", "nobuild"],
    )
    _generated_linkopts(
        name = "generated_linkopts",
        tags = ["manual"],
    )
    rust_binary(
        name = "binary_with_generated_linkopts",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual", "nobuild"],
        deps = [":generated_linkopts"],
    )
    rust_library(
        name = "library",
        srcs = ["main.rs"],
        edition = "2021",
        tags = ["manual", "nobuild"],
    )

    for toolchain in ["source", "generated_linker", "generated_flag", "generated_env"]:
        _subject(
            name = toolchain + "_subject",
            extra_toolchains = ["//{}:{}_cc_toolchain".format(package, toolchain)],
            target = ":binary",
            tags = ["manual"],
        )
    _subject(
        name = "generated_linkopts_subject",
        extra_toolchains = ["//{}:source_cc_toolchain".format(package)],
        target = ":binary_with_generated_linkopts",
        tags = ["manual"],
    )
    _subject(
        name = "windows_gnu_subject",
        extra_toolchains = [
            "//{}:generated_linker_cc_toolchain".format(package),
            "//{}:windows_gnu_rust_toolchain".format(package),
        ],
        platform = "//{}:windows_gnu".format(package),
        target = ":library",
        tags = ["manual"],
    )

    native.config_setting(
        name = "strip_output_paths",
        values = {"experimental_output_paths": "strip"},
    )
    strip = True if _FORCE_STRIP else select({
        ":strip_output_paths": True,
        "//conditions:default": False,
    })

    # Each kind of generated path from the C++ toolchain keeps the action
    # from being path mapped.
    _cc_linker_test(
        name = "generated_linker_test",
        mapped = False,
        strip = strip,
        target_under_test = ":generated_linker_subject",
        unmapped_args = {"--codegen=linker=": "/generated_linker_cc_toolchain_config/linker"},
    )
    _cc_linker_test(
        name = "generated_flag_test",
        mapped = False,
        strip = strip,
        target_under_test = ":generated_flag_subject",
        unmapped_args = {"--codegen=link-arg=-Wl,-T,": "/generated_flag_cc_toolchain_config/linker.ld"},
    )
    _cc_linker_test(
        name = "generated_env_test",
        mapped = False,
        strip = strip,
        target_under_test = ":generated_env_subject",
        unmapped_args = {"--codegen=link-arg=-LIBPATH:": "/generated_env_cc_toolchain_config/lib"},
    )
    _cc_linker_test(
        name = "generated_dlltool_test",
        mapped = False,
        strip = strip,
        target_under_test = ":windows_gnu_subject",
        unmapped_args = {"--codegen=dlltool=": "/generated_linker_cc_toolchain_config/dlltool"},
    )

    # `experimental_cc_common_supports_path_mapping` leaves the linker, the
    # link arguments and `dlltool` to Bazel. The environment of an action is
    # never path mapped, so a generated path there still rules mapping out.
    _cc_linker_mapped_cc_common_test(
        name = "generated_linker_mapped_cc_common_test",
        mapped = True,
        strip = strip,
        target_under_test = ":generated_linker_subject",
    )
    _cc_linker_mapped_cc_common_test(
        name = "generated_flag_mapped_cc_common_test",
        mapped = True,
        strip = strip,
        target_under_test = ":generated_flag_subject",
    )
    _cc_linker_mapped_cc_common_test(
        name = "generated_env_mapped_cc_common_test",
        mapped = False,
        strip = strip,
        target_under_test = ":generated_env_subject",
    )
    _cc_linker_mapped_cc_common_test(
        name = "generated_dlltool_mapped_cc_common_test",
        mapped = True,
        strip = strip,
        target_under_test = ":windows_gnu_subject",
    )

    # The `linkopts` of a native dependency don't come from `cc_common`, so
    # `experimental_cc_common_supports_path_mapping` doesn't change them.
    for test_name, test_rule in {
        "generated_linkopts_mapped_cc_common_test": _cc_linker_mapped_cc_common_test,
        "generated_linkopts_test": _cc_linker_test,
    }.items():
        test_rule(
            name = test_name,
            mapped = False,
            strip = strip,
            target_under_test = ":generated_linkopts_subject",
            unmapped_args = {"--codegen=link-arg=-Wl,-T,": "/generated_linkopts/linker.ld"},
        )

    # Nothing from the C++ toolchain is generated, so the action stays mapped.
    _cc_linker_test(
        name = "source_linker_test",
        expected_args = [
            "--codegen=linker=" + _SOURCE_LINKER,
            "--codegen=link-arg=-Wl,--as-needed",
        ],
        mapped = True,
        strip = strip,
        target_under_test = ":source_subject",
    )

    # `rust_toolchain.linker` is a generated `File`, which Bazel does map. The
    # generated linker of the C++ toolchain is not used.
    _rust_linker_test(
        name = "rust_linker_test",
        file_args = {"--codegen=linker=": ""},
        mapped = True,
        strip = strip,
        target_under_test = ":generated_linker_subject",
    )

    native.test_suite(
        name = name,
        tests = [
            ":generated_dlltool_mapped_cc_common_test",
            ":generated_dlltool_test",
            ":generated_env_mapped_cc_common_test",
            ":generated_env_test",
            ":generated_flag_mapped_cc_common_test",
            ":generated_flag_test",
            ":generated_linker_mapped_cc_common_test",
            ":generated_linker_test",
            ":generated_linkopts_mapped_cc_common_test",
            ":generated_linkopts_test",
            ":rust_linker_test",
            ":source_linker_test",
        ],
    )
