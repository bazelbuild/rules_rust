//! A library which needs `compile_data` and `rustc_env`.

/// The contents of the file `COMPILE_DATA` names.
pub fn data() -> &'static str {
    include_str!(env!("COMPILE_DATA"))
}
