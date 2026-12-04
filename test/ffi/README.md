# FFI

Rust and C calling each other through the C ABI:

- `c_calling_rust`: a `cc_test` that links a `rust_static_library`.
- `rust_calling_c/example_1`: a `rust_shared_library` that depends on a
  `cc_import` with only a static library member, under a non standard
  file name.
- `rust_calling_c/example_2`: a `rust_library` that depends on a
  `cc_library`, and the same library linked as a shared object through a
  `cc_import` of a `cc_binary` built with `linkshared`.

Calling Rust from Java is `examples/ffi`.
