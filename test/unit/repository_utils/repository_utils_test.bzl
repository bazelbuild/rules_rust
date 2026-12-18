"""Unit tests for repository_utils.bzl."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("//rust/platform:triple.bzl", "triple")

# buildifier: disable=bzl-visibility
load(
    "//rust/private:repository_utils.bzl",
    "lookup_tool_sha256",
    "produce_tool_path",
    "produce_tool_suburl",
    "select_rust_version",
)

_PLATFORM_TRIPLE = triple("x86_64-unknown-linux-gnu")

def _produce_tool_suburl_test_impl(env):
    env.expect.that_str(
        produce_tool_suburl(
            iso_date = "2020-05-22",
            tool_name = "rust-std",
            version = "nightly",
            target_triple = _PLATFORM_TRIPLE,
        ),
    ).equals("2020-05-22/rust-std-nightly-x86_64-unknown-linux-gnu")
    env.expect.that_str(
        produce_tool_suburl(
            tool_name = "rust-std",
            version = "nightly",
            target_triple = _PLATFORM_TRIPLE,
        ),
    ).equals("rust-std-nightly-x86_64-unknown-linux-gnu")
    env.expect.that_str(
        produce_tool_suburl(
            iso_date = "2020-05-22",
            tool_name = "rust-src",
            version = "nightly",
            target_triple = None,
        ),
    ).equals("2020-05-22/rust-src-nightly")
    env.expect.that_str(
        produce_tool_suburl(
            tool_name = "rust-src",
            version = "nightly",
            target_triple = None,
        ),
    ).equals("rust-src-nightly")
    env.expect.that_str(
        produce_tool_suburl(
            iso_date = "2021-08-15",
            tool_name = "rust-src",
            version = "1.54.0",
            target_triple = None,
        ),
    ).equals("rust-src-1.54.0")

def _produce_tool_suburl_test(name):
    unit_test(
        name = name,
        impl = _produce_tool_suburl_test_impl,
    )

def _produce_tool_path_test_impl(env):
    env.expect.that_str(
        produce_tool_path(
            tool_name = "rust-std",
            version = "nightly",
            target_triple = _PLATFORM_TRIPLE,
        ),
    ).equals("rust-std-nightly-x86_64-unknown-linux-gnu")
    env.expect.that_str(
        produce_tool_path(
            tool_name = "rust-src",
            version = "nightly",
            target_triple = None,
        ),
    ).equals("rust-src-nightly")

def _produce_tool_path_test(name):
    unit_test(
        name = name,
        impl = _produce_tool_path_test_impl,
    )

def _lookup_tool_sha256_test_impl(env):
    # Release version included in //rust/private:known_shas.bzl
    env.expect.that_collection(
        lookup_tool_sha256(
            env.ctx,
            tool_name = "rustc",
            target_triple = _PLATFORM_TRIPLE,
            version = "1.98.0",
            iso_date = "2026-08-20",
        ),
    ).contains_exactly([
        "rustc-1.98.0-x86_64-unknown-linux-gnu.tar.xz",
        "0e37cb339f447fc44d6d781073bacacebfdc5612f2600e4c7e84c266f5f3aced",
    ]).in_order()

    # Values in //rust/private:known_shas.bzl override sha256 arg
    env.expect.that_collection(
        lookup_tool_sha256(
            env.ctx,
            tool_name = "rustc",
            target_triple = _PLATFORM_TRIPLE,
            version = "1.98.0",
            iso_date = "2026-08-20",
        ),
    ).contains_exactly([
        "rustc-1.98.0-x86_64-unknown-linux-gnu.tar.xz",
        "0e37cb339f447fc44d6d781073bacacebfdc5612f2600e4c7e84c266f5f3aced",
    ]).in_order()

    # Nightly version included in //rust/private:known_shas.bzl
    env.expect.that_collection(
        lookup_tool_sha256(
            env.ctx,
            tool_name = "rust-std",
            target_triple = _PLATFORM_TRIPLE,
            version = "nightly",
            iso_date = "2026-08-20",
        ),
    ).contains_exactly([
        "2026-08-20/rust-std-nightly-x86_64-unknown-linux-gnu.tar.xz",
        "b702c297f09a7cd3dd39974ce7418996e94264770401339a051c35a25c1ce2d4",
    ]).in_order()

    # Lookup failure (returns "") for a nightly version not included in //rust/private:known_shas.bzl
    env.expect.that_collection(
        lookup_tool_sha256(
            env.ctx,
            tool_name = "rust-std",
            target_triple = _PLATFORM_TRIPLE,
            version = "nightly",
            iso_date = "2077-13-33",
        ),
    ).contains_exactly([
        "2077-13-33/rust-std-nightly-x86_64-unknown-linux-gnu.tar.xz",
        "",
    ]).in_order()

def _lookup_tool_sha256_test(name):
    unit_test(
        name = name,
        impl = _lookup_tool_sha256_test_impl,
    )

def _select_rust_version_test_impl(env):
    # Show stable releases take highest priority
    env.expect.that_str(
        select_rust_version(
            versions = [
                "1.66.0",
                "beta/2022-12-15",
                "nightly/2022-12-15",
            ],
        ),
    ).equals("1.66.0")

    # Show nightly releases take priority over beta
    env.expect.that_str(
        select_rust_version(
            versions = [
                "beta/2022-12-15",
                "nightly/2022-12-15",
            ],
        ),
    ).equals("nightly/2022-12-15")

    # Show single versions are safely used.
    for version in ["1.66.0", "beta/2022-12-15", "nightly/2022-12-15"]:
        env.expect.that_str(
            select_rust_version(
                versions = [version],
            ),
        ).equals(version)

def _select_rust_version_test(name):
    unit_test(
        name = name,
        impl = _select_rust_version_test_impl,
    )

def repository_utils_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    test_suite(
        name = name,
        tests = [
            _produce_tool_suburl_test,
            _produce_tool_path_test,
            _lookup_tool_sha256_test,
            _select_rust_version_test,
        ],
    )
