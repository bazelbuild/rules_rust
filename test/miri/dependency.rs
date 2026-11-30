include!(concat!(env!("OUT_DIR"), "/value.rs"));
pub use answer_macro::answer as macro_answer;

pub fn answer() -> u32 {
    assert_eq!(env!("MIRI_BUILD_SCRIPT"), "value-from-build-script");
    if cfg!(all(miri, from_build_script)) {
        VALUE
    } else {
        0
    }
}
