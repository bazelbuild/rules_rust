//! Uses crates of the compiler, which `rustc-dev` puts in the sysroot.

#![feature(rustc_private)]

extern crate rustc_driver;
extern crate rustc_public;
extern crate rustc_span;

pub fn intern(name: &str) -> rustc_span::Symbol {
    rustc_span::Symbol::intern(name)
}
