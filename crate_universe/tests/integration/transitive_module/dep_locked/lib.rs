//! A library of a dependency module, built against its own crate_universe hub.

pub fn name() -> &'static str {
    cfg_if::cfg_if! {
        if #[cfg(any())] {
            "never"
        } else {
            "dep_locked"
        }
    }
}

/// Whether the `crate.annotation` of this module patched `cfg-if`; see `MODULE.bazel`.
pub fn cfg_if_is_patched() -> bool {
    cfg_if::patched_by_annotation()
}
