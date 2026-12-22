//! Environment values containing single quotes must reach rustdoc unchanged.
//!
//! The legacy launcher writes them into a generated script, inside single quotes. With one
//! unescaped quote the script fails to parse, and with two the shell joins the pieces.
//!
//! ```
//! assert_eq!(env!("ODD_QUOTES"), "it's here");
//! assert_eq!(env!("EVEN_QUOTES"), "a'b'c");
//! ```
