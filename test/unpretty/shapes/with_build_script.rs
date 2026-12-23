//! A library which needs what its build script wrote, set and enabled.

include!(concat!(env!("OUT_DIR"), "/generated.rs"));

/// The variable the build script set.
#[cfg(from_build_script)]
pub fn from_build_script() -> &'static str {
    env!("FROM_BUILD_SCRIPT")
}
