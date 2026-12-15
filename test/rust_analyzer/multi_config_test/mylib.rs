//! A crate built on the host and for wasm32, with a feature per configuration.

#[cfg(feature = "native")]
pub fn flavor() -> &'static str {
    "native"
}

#[cfg(feature = "wasm")]
pub fn flavor() -> &'static str {
    "wasm"
}

pub fn value() -> i32 {
    lib_dep::value()
}

#[cfg(test)]
mod tests {
    #[test]
    fn flavor_is_native_on_the_host() {
        assert_eq!(super::flavor(), "native");
        assert_eq!(super::value() + extra_test_dep::one(), 43);
    }
}
