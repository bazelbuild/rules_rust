"""Unit tests for the PIE detection helpers in rustc.bzl."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("//rust/platform:triple.bzl", "triple")

# buildifier: disable=bzl-visibility
load(
    "//rust/private:pic_utils.bzl",
    "parse_rustc_version",
    "produces_pie_binaries",
)

# buildifier: disable=bzl-visibility
load("//rust/private:semver.bzl", "semver")

_LATEST = semver("999.0.0")

def _parse_rustc_version_test_impl(env):
    # A parsed semver struct collapses to its (major, minor, patch) tuple.
    env.expect.that_collection(parse_rustc_version(semver("1.94.1"))).contains_exactly([1, 94, 1]).in_order()
    env.expect.that_collection(parse_rustc_version(semver("1.0.0"))).contains_exactly([1, 0, 0]).in_order()
    env.expect.that_collection(parse_rustc_version(semver("10.20.30"))).contains_exactly([10, 20, 30]).in_order()

    # Pre-release and build metadata don't affect the tuple — comparisons
    # operate on the (major, minor, patch) prefix only.
    env.expect.that_collection(parse_rustc_version(semver("1.87.0-nightly"))).contains_exactly([1, 87, 0]).in_order()
    env.expect.that_collection(parse_rustc_version(semver("1.87.0-beta.1"))).contains_exactly([1, 87, 0]).in_order()
    env.expect.that_collection(parse_rustc_version(semver("1.0.0+exp.sha"))).contains_exactly([1, 0, 0]).in_order()

    # `None` (what `rust_toolchain.version_semver` is when the toolchain's
    # version is empty or a channel label like "nightly"/"beta") falls back to
    # the "latest" sentinel.
    env.expect.that_collection(parse_rustc_version(None)).contains_exactly([
        _LATEST.major,
        _LATEST.minor,
        _LATEST.patch,
    ]).in_order()

def _parse_rustc_version_test(name):
    unit_test(
        name = name,
        impl = _parse_rustc_version_test_impl,
    )

def _produces_pie_binaries_always_test_impl(env):
    v = _LATEST

    # Apple platforms are always PIE.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-apple-darwin"), v)).equals(True)
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-apple-darwin"), v)).equals(True)
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-apple-ios"), v)).equals(True)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-apple-tvos"), v)).equals(True)

    # Default linux-gnu falls through to True.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-linux-gnu"), v)).equals(True)
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-unknown-linux-gnu"), v)).equals(True)

    # OS keywords that disable PIE.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-pc-windows-msvc"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-uefi"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("powerpc-wrs-vxworks"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-pc-solaris"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-illumos"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-pc-cygwin"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("powerpc64-ibm-aix"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("nvptx64-nvidia-cuda"), v)).equals(False)

    # Arch prefixes that disable PIE.
    env.expect.that_bool(produces_pie_binaries(triple("wasm32-unknown-unknown"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("xtensa-esp32-none-elf"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("msp430-none-elf"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("avr-unknown-gnu-atmega328"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("amdgcn-amd-amdhsa"), v)).equals(False)

    # Env keywords that disable PIE.
    env.expect.that_bool(produces_pie_binaries(triple("riscv32imc-unknown-nuttx-elf"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("riscv32imc-esp-espidf"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("armv7-unknown-trappist-rtems-eabihf"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("riscv32im-risc0-zkvm-elf"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("mipsel-sony-psp"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("armv7-sony-vita-newlibeabihf"), v)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("armv6k-nintendo-3ds"), v)).equals(False)

    # `solid` substring match.
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-kmc-solid_asp3"), v)).equals(False)

def _produces_pie_binaries_always_test(name):
    unit_test(
        name = name,
        impl = _produces_pie_binaries_always_test_impl,
    )

def _produces_pie_binaries_none_targets_test_impl(env):
    # bpf is PIE starting at 1.75.0.
    env.expect.that_bool(produces_pie_binaries(triple("bpfeb-unknown-none"), semver("1.74.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("bpfeb-unknown-none"), semver("1.75.0"))).equals(True)
    env.expect.that_bool(produces_pie_binaries(triple("bpfel-unknown-none"), semver("1.75.0"))).equals(True)

    # x86_64-unknown-none is always PIE.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-none"), _LATEST)).equals(True)

    # Other bare-metal `none` targets are not PIE.
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-unknown-none"), _LATEST)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("thumbv7m-none-eabi"), _LATEST)).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("riscv32i-unknown-none-elf"), _LATEST)).equals(False)

def _produces_pie_binaries_none_targets_test(name):
    unit_test(
        name = name,
        impl = _produces_pie_binaries_none_targets_test_impl,
    )

def _produces_pie_binaries_version_thresholds_test_impl(env):
    # x86_64-unknown-haiku: PIE starting at 1.29.0.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-haiku"), semver("1.28.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-haiku"), semver("1.29.0"))).equals(True)

    # i686-unknown-haiku is always non-PIE.
    env.expect.that_bool(produces_pie_binaries(triple("i686-unknown-haiku"), _LATEST)).equals(False)

    # arm-linux-androideabi: PIE starting at 1.1.0.
    env.expect.that_bool(produces_pie_binaries(triple("arm-linux-androideabi"), semver("1.0.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("arm-linux-androideabi"), semver("1.1.0"))).equals(True)

    # freebsd: PIE starting at 1.8.0.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-freebsd"), semver("1.7.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-freebsd"), semver("1.8.0"))).equals(True)

    # hermit: PIE starting at 1.40.0.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-hermit"), semver("1.39.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-hermit"), semver("1.40.0"))).equals(True)

    # redox: PIE starting at 1.38.0.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-redox"), semver("1.37.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-redox"), semver("1.38.0"))).equals(True)

    # nto (QNX): PIE starting at 1.75.0.
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-unknown-nto-qnx710"), semver("1.74.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-unknown-nto-qnx710"), semver("1.75.0"))).equals(True)

def _produces_pie_binaries_version_thresholds_test(name):
    unit_test(
        name = name,
        impl = _produces_pie_binaries_version_thresholds_test_impl,
    )

def _produces_pie_binaries_musl_test_impl(env):
    # Standard musl: PIE starting at 1.21.0.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-linux-musl"), semver("1.20.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unknown-linux-musl"), semver("1.21.0"))).equals(True)
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-unknown-linux-musl"), semver("1.20.0"))).equals(False)
    env.expect.that_bool(produces_pie_binaries(triple("aarch64-unknown-linux-musl"), semver("1.21.0"))).equals(True)

    # mips-musl is PIE at any version.
    env.expect.that_bool(produces_pie_binaries(triple("mips-unknown-linux-musl"), semver("1.0.0"))).equals(True)
    env.expect.that_bool(produces_pie_binaries(triple("mipsel-unknown-linux-musl"), semver("1.0.0"))).equals(True)

    # unikraft is always non-PIE.
    env.expect.that_bool(produces_pie_binaries(triple("x86_64-unikraft-linux-musl"), _LATEST)).equals(False)

def _produces_pie_binaries_musl_test(name):
    unit_test(
        name = name,
        impl = _produces_pie_binaries_musl_test_impl,
    )

def rustc_pie_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _parse_rustc_version_test,
            _produces_pie_binaries_always_test,
            _produces_pie_binaries_none_targets_test,
            _produces_pie_binaries_version_thresholds_test,
            _produces_pie_binaries_musl_test,
        ],
    )
