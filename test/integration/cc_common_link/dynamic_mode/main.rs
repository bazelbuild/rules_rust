//! Calls a C++ library that `--dynamic_mode=fully` links as a shared library.

use std::ffi::c_int;

extern "C" {
    fn greeting_length(repeat: c_int) -> c_int;
}

fn main() {
    assert_eq!(unsafe { greeting_length(3) }, 15);
}
