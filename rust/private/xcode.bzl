"""Xcode support for Rust actions that run without a C++ toolchain."""

def _current_xcode_config_impl(ctx):
    return [ctx.attr._xcode_config[apple_common.XcodeVersionConfig]]

current_xcode_config = rule(
    doc = "Forwards the Xcode configuration selected by `--xcode_version_config`.",
    implementation = _current_xcode_config_impl,
    attrs = {
        "_xcode_config": attr.label(
            default = configuration_field(
                fragment = "apple",
                name = "xcode_config_label",
            ),
        ),
    },
    fragments = ["apple"],
)

def _apple_sdk(target_triple):
    """Find the Apple SDK a target triple links against.

    Args:
        target_triple (struct): The target triple.

    Returns:
        struct: The SDK `name` and the `apple_common.platform` it is
            versioned by, or `None` for non-Apple targets.
    """
    system = target_triple.system
    is_simulator = target_triple.abi == "sim" or target_triple.arch == "x86_64"

    if system == "macos" or (system == "ios" and target_triple.abi == "macabi"):
        return struct(name = "MacOSX", platform = apple_common.platform.macos)
    if system == "ios":
        return struct(
            name = "iPhoneSimulator" if is_simulator else "iPhoneOS",
            platform = apple_common.platform.ios_device,
        )
    if system == "tvos":
        return struct(
            name = "AppleTVSimulator" if is_simulator else "AppleTVOS",
            platform = apple_common.platform.tvos_device,
        )
    if system == "watchos":
        return struct(
            name = "WatchSimulator" if is_simulator else "WatchOS",
            platform = apple_common.platform.watchos_device,
        )
    if system == "visionos":
        return struct(
            name = "XRSimulator" if is_simulator else "XROS",
            platform = getattr(apple_common.platform, "visionos_device", None),
        )
    return None

_NO_XCODE = struct(env = {}, execution_requirements = {})

def xcode_action_requirements(xcode_config, exec_triple, target_triple):
    """Compute what an action needs for `rustc` to find the Apple SDK.

    This is the same contract the Apple C++ toolchain uses. Bazel turns
    `XCODE_VERSION_OVERRIDE` and `APPLE_SDK_*` into absolute `DEVELOPER_DIR`
    and `SDKROOT` values when it runs the action on macOS.

    Args:
        xcode_config (Target): A target providing `apple_common.XcodeVersionConfig`, or `None`.
        exec_triple (struct): The execution platform triple.
        target_triple (struct): The target triple, or `None` for custom target specifications.

    Returns:
        struct: The `env` and `execution_requirements` to add to the action.
            Both are empty unless Xcode can run on the execution platform and
            the target links against an Apple SDK.
    """
    if not xcode_config or not target_triple or exec_triple.system != "macos":
        return _NO_XCODE

    sdk = _apple_sdk(target_triple)
    if not sdk or not sdk.platform:
        return _NO_XCODE

    config = xcode_config[apple_common.XcodeVersionConfig]
    if config.xcode_version():
        env = {
            "APPLE_SDK_PLATFORM": sdk.name,
            "APPLE_SDK_VERSION_OVERRIDE": str(config.sdk_version_for_platform(sdk.platform)),
            "XCODE_VERSION_OVERRIDE": str(config.xcode_version()),
        }
    elif sdk.name == "MacOSX":
        # No Xcode means only the Command Line Tools are installed.
        env = {
            "DEVELOPER_DIR": "/Library/Developer/CommandLineTools",
            "SDKROOT": "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk",
        }
    else:
        return _NO_XCODE

    return struct(
        env = env,
        execution_requirements = dict(config.execution_info()),
    )
