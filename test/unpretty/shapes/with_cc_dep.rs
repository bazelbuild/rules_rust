//! A library with a C dependency.

extern "C" {
    fn native_answer() -> i32;
}

/// The answer of the C library.
pub fn answer() -> i32 {
    unsafe { native_answer() }
}
