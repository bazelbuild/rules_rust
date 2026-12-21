//! A doctest can read a generated file declared on its test target.
//!
//! ```
//! use std::path::PathBuf;
//!
//! let root = PathBuf::from(std::env::var("TEST_SRCDIR")?)
//!     .join(std::env::var("TEST_WORKSPACE")?)
//!     .join("test/rustdoc_generated_inputs");
//! assert_eq!(
//!     std::fs::read_to_string(root.join("generated_runtime_data.txt"))?.trim_end(),
//!     "from a file generated for the doctest",
//! );
//! assert_eq!(
//!     std::fs::read_to_string(root.join("generated_group_data.txt"))?.trim_end(),
//!     "from the data target's runfiles",
//! );
//! # Ok::<(), Box<dyn std::error::Error>>(())
//! ```
