# sys crates

Vendored `-sys` crates, which bind a native library through FFI, built two
ways:

1. `basic`: `bzip2-sys` with its build script run by Bazel, which compiles
   the bundled `bzip2` sources through the `cc` crate.
2. `complex`: `libgit2-sys` with its build script disabled and the native
   library supplied by a hand written `BUILD.libgit2.bazel` instead
   (`gen_build_script = False` plus a `deps` annotation), and `libz-sys`
   pointed at the `zlib` module in the same way.

The crates are vendored in `remote` mode. To regenerate them:

```sh
bazel run //test/sys_crates/basic/3rdparty:crates_vendor
bazel run //test/sys_crates/complex/3rdparty:crates_vendor
```
