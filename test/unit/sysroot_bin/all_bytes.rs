//! Writes a file that a copy has to reproduce byte for byte.

use std::fs;

fn main() {
    let path = std::env::args().nth(1).expect("an output path");

    // Every byte value, so a copy that decodes the file as text shows up.
    let mut data: Vec<u8> = (0..=u8::MAX).collect();
    data.extend(0..=u8::MAX);

    // Sequences that are not valid UTF-8.
    data.extend(b"\xff\xfe");
    data.extend(b"\xc3\x28");
    data.extend(b"\xe2\x82");
    data.extend(b"\xf0\x9f");
    data.extend(b"\xed\xa0\x80");

    // Line endings that a text copy could change.
    data.extend(b"\x00\r\n\r\x80\n");

    fs::write(path, data).unwrap();
}
