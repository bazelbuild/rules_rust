"""Unit tests for repository_utils.bzl."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//rust/platform:triple.bzl", "triple")

# buildifier: disable=bzl-visibility
load(
    "//rust/private:repository_utils.bzl",
    "BUILD_for_rust_toolchain",
    "lookup_tool_sha256",
    "produce_tool_path",
    "produce_tool_suburl",
    "select_rust_version",
)

_PLATFORM_TRIPLE = triple("x86_64-unknown-linux-gnu")

def _produce_tool_suburl_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "2020-05-22/rust-std-nightly-x86_64-unknown-linux-gnu",
        produce_tool_suburl(
            iso_date = "2020-05-22",
            tool_name = "rust-std",
            version = "nightly",
            target_triple = _PLATFORM_TRIPLE,
        ),
    )
    asserts.equals(
        env,
        "rust-std-nightly-x86_64-unknown-linux-gnu",
        produce_tool_suburl(
            tool_name = "rust-std",
            version = "nightly",
            target_triple = _PLATFORM_TRIPLE,
        ),
    )
    asserts.equals(
        env,
        "2020-05-22/rust-src-nightly",
        produce_tool_suburl(
            iso_date = "2020-05-22",
            tool_name = "rust-src",
            version = "nightly",
            target_triple = None,
        ),
    )
    asserts.equals(
        env,
        "rust-src-nightly",
        produce_tool_suburl(
            tool_name = "rust-src",
            version = "nightly",
            target_triple = None,
        ),
    )
    asserts.equals(
        env,
        "rust-src-1.54.0",
        produce_tool_suburl(
            iso_date = "2021-08-15",
            tool_name = "rust-src",
            version = "1.54.0",
            target_triple = None,
        ),
    )
    return unittest.end(env)

def _produce_tool_path_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "rust-std-nightly-x86_64-unknown-linux-gnu",
        produce_tool_path(
            tool_name = "rust-std",
            version = "nightly",
            target_triple = _PLATFORM_TRIPLE,
        ),
    )
    asserts.equals(
        env,
        "rust-src-nightly",
        produce_tool_path(
            tool_name = "rust-src",
            version = "nightly",
            target_triple = None,
        ),
    )
    return unittest.end(env)

def _lookup_tool_sha256_test_impl(ctx):
    env = unittest.begin(ctx)

    # Release version included in //rust/private:known_shas.bzl
    asserts.equals(
        env,
        ("rustc-1.98.0-x86_64-unknown-linux-gnu.tar.xz", "0e37cb339f447fc44d6d781073bacacebfdc5612f2600e4c7e84c266f5f3aced"),
        lookup_tool_sha256(
            ctx,
            tool_name = "rustc",
            target_triple = _PLATFORM_TRIPLE,
            version = "1.98.0",
            iso_date = "2026-08-20",
        ),
    )

    # Values in //rust/private:known_shas.bzl override sha256 arg
    asserts.equals(
        env,
        ("rustc-1.98.0-x86_64-unknown-linux-gnu.tar.xz", "0e37cb339f447fc44d6d781073bacacebfdc5612f2600e4c7e84c266f5f3aced"),
        lookup_tool_sha256(
            ctx,
            tool_name = "rustc",
            target_triple = _PLATFORM_TRIPLE,
            version = "1.98.0",
            iso_date = "2026-08-20",
        ),
    )

    # Nightly version included in //rust/private:known_shas.bzl
    asserts.equals(
        env,
        ("2026-08-20/rust-std-nightly-x86_64-unknown-linux-gnu.tar.xz", "b702c297f09a7cd3dd39974ce7418996e94264770401339a051c35a25c1ce2d4"),
        lookup_tool_sha256(
            ctx,
            tool_name = "rust-std",
            target_triple = _PLATFORM_TRIPLE,
            version = "nightly",
            iso_date = "2026-08-20",
        ),
    )

    # Lookup failure (returns "") for a nightly version not included in //rust/private:known_shas.bzl
    asserts.equals(
        env,
        ("2077-13-33/rust-std-nightly-x86_64-unknown-linux-gnu.tar.xz", ""),
        lookup_tool_sha256(
            ctx,
            tool_name = "rust-std",
            target_triple = _PLATFORM_TRIPLE,
            version = "nightly",
            iso_date = "2077-13-33",
        ),
    )

    return unittest.end(env)

def _select_rust_version_test_impl(ctx):
    env = unittest.begin(ctx)

    # Show stable releases take highest priority
    asserts.equals(
        env,
        "1.66.0",
        select_rust_version(
            versions = [
                "1.66.0",
                "beta/2022-12-15",
                "nightly/2022-12-15",
            ],
        ),
    )

    # Show nightly releases take priority over beta
    asserts.equals(
        env,
        "nightly/2022-12-15",
        select_rust_version(
            versions = [
                "beta/2022-12-15",
                "nightly/2022-12-15",
            ],
        ),
    )

    # Show single versions are safely used.
    for version in ["1.66.0", "beta/2022-12-15", "nightly/2022-12-15"]:
        asserts.equals(
            env,
            version,
            select_rust_version(
                versions = [version],
            ),
        )

    return unittest.end(env)

def _llvm_tools_only_under_coverage_test_impl(ctx):
    env = unittest.begin(ctx)
    rendered = BUILD_for_rust_toolchain(
        name = "tc",
        exec_triple = _PLATFORM_TRIPLE,
        target_triple = _PLATFORM_TRIPLE,
        version = "1.87.0",
        channel = "stable",
        include_llvm_tools = True,
        llvm_tools_repository = "llvm_tools_repo",
    )

    # The llvm-tools labels must sit behind the coverage `select`, or every
    # build fetches the repository they name.
    for attr, target in (
        ("llvm_cov", "llvm_cov_bin"),
        ("llvm_profdata", "llvm_profdata_bin"),
        ("llvm_lib", "llvm_lib"),
    ):
        asserts.true(
            env,
            ('{} = select({{"@rules_rust//rust/toolchain:collect_code_coverage": ' +
             '"@@llvm_tools_repo//:{}", "//conditions:default": None}}').format(attr, target) in rendered,
            "{} is not selected on coverage in:\n{}".format(attr, rendered),
        )
    return unittest.end(env)

produce_tool_suburl_test = unittest.make(_produce_tool_suburl_test_impl)
produce_tool_path_test = unittest.make(_produce_tool_path_test_impl)
lookup_tool_sha256_test = unittest.make(_lookup_tool_sha256_test_impl)
select_rust_version_test = unittest.make(_select_rust_version_test_impl)
llvm_tools_only_under_coverage_test = unittest.make(_llvm_tools_only_under_coverage_test_impl)

def repository_utils_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    produce_tool_suburl_test(
        name = "produce_tool_suburl_test",
    )
    produce_tool_path_test(
        name = "produce_tool_path_test",
    )
    lookup_tool_sha256_test(
        name = "lookup_tool_sha256_test",
    )
    select_rust_version_test(
        name = "select_rust_version_test",
    )

    llvm_tools_only_under_coverage_test(
        name = "llvm_tools_only_under_coverage_test",
    )

    native.test_suite(
        name = name,
        tests = [
            "produce_tool_suburl_test",
            "produce_tool_path_test",
            "lookup_tool_sha256_test",
            "select_rust_version_test",
            "llvm_tools_only_under_coverage_test",
        ],
    )
