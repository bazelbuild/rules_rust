extern crate proc_macro;

#[proc_macro]
pub fn answer(_input: proc_macro::TokenStream) -> proc_macro::TokenStream {
    macro_support::value().parse().unwrap()
}
