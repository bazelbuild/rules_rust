//! Defines an item through a proc macro, so its tokens carry this crate's spans.

dep_srcs_derive::same! {
    /// Returns 42.
    pub const fn answer() -> u32 {
        42
    }
}
