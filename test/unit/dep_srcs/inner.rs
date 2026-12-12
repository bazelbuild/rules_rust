//! Exports a `macro_rules!` macro that expands `format_args!`.

/// Formats a value as `0x`-prefixed hex.
#[macro_export]
macro_rules! hex {
    ($value:expr) => {
        ::std::format!("{:#x}", $value)
    };
}
