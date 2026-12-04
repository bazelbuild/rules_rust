# Calling Rust from Java

A `rust_shared_library` loaded from Java through
[JNA](https://github.com/java-native-access/jna), with the library found at
run time through runfiles.

`java_calling_rust/rust-crate` exports one `extern "C"` function from a
`rust_shared_library`. `java_calling_rust/com/example/rustjni` declares the
same function on a JNA `Library` interface, resolves the shared library's
runfiles path for the host's naming (`lib*.so`, `lib*.dylib` or `*.dll`),
and loads it. A `java_test` checks the result.

```sh
bazel test //...
```

`MODULE.bazel` brings in `rules_java` for the JDK and `rules_jvm_external`
for JNA and Hamcrest from Maven, pinned in `maven_install.json`.

Rust calling C and C calling Rust are covered by the tests of the rules in
`test/ffi`.
