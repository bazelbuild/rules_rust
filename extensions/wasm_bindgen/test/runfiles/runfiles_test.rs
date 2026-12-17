//! Reads the `data` of `runfiles_lib` natively and from a browser.

#[cfg(target_family = "wasm")]
use wasm_bindgen::prelude::*;

#[cfg(target_family = "wasm")]
#[wasm_bindgen(inline_js = "
export function read_to_string(url) {
    const request = new XMLHttpRequest();
    request.open('GET', url, false);
    request.send();
    return request.status === 200 ? request.responseText : undefined;
}
")]
extern "C" {
    fn read_to_string(url: &str) -> Option<String>;
}

/// A `.wasm` module has no environment, `argv[0]` or filesystem to discover
/// runfiles from, so the host says where it serves them before calling
/// anything else. Native programs need nothing.
#[cfg(target_family = "wasm")]
#[wasm_bindgen]
pub fn set_runfiles_dir(dir: &str) {
    runfiles::Runfiles::builder()
        .directory(dir)
        .install()
        .expect("Failed to install runfiles");
}

#[cfg(not(target_family = "wasm"))]
fn read_to_string(path: &str) -> Option<String> {
    std::fs::read_to_string(path).ok()
}

/// The contents of the `data` file of `runfiles_lib`.
pub fn runfile_data() -> Option<String> {
    read_to_string(runfiles_lib::runfile_data().to_str()?)
}

#[cfg(test)]
mod tests {
    #[cfg(target_family = "wasm")]
    use wasm_bindgen_test::wasm_bindgen_test as test;

    #[test]
    fn test_library_runfile_is_readable() {
        // `rust_wasm_bindgen_test` serves the runfiles at the server root.
        #[cfg(target_family = "wasm")]
        super::set_runfiles_dir("/");

        assert_eq!(
            super::runfile_data().as_deref().map(str::trim),
            Some("wasm_bindgen runfile propagation fixture"),
        );
    }
}
