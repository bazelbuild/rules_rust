# Runfiles

Finding files and binaries at run time with `@rules_rust//rust/runfiles`.

`pkg_a` has a library that locates the `say_hello` binary and runs it, a
binary and a test that use the library. `pkg_b` does the same from one
package further away, and also locates `pkg_a`'s binary, which needs
runfiles of its own.

Each lookup is written three ways: with the rlocation path spelled out, with
the `$(rlocationpath ...)` the BUILD file puts in the environment at compile
time, and by resolving a directory and joining the file name afterwards.
The last one only works when runfiles are a directory tree. `bazel run`
and `--noenable_runfiles` resolve through a manifest, which lists files and
not directories, so those lookups skip themselves there.

```sh
bazel test //runfiles/...
bazel run //runfiles/pkg_b:pkg_b_binary
```
