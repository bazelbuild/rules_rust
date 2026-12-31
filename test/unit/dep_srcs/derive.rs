//! A function-like proc macro that returns its input.

use proc_macro::TokenStream;

/// Returns `input` unchanged.
#[proc_macro]
pub fn same(input: TokenStream) -> TokenStream {
    input
}
