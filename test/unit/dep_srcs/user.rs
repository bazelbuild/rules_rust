//! Expands a macro that a direct dependency re-exports from a transitive one.

/// Returns 255 as `0xff`.
pub fn ff() -> String {
    dep_srcs_outer::hex!(255)
}

/// Returns the answer of a crate whose items come from a proc macro.
pub const fn answer() -> u32 {
    dep_srcs_generated::answer()
}
