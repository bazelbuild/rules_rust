fn main() {
    let cwd = std::env::current_dir().expect("The current working directory is always set.");
    println!("Hello, world from {}", cwd.display());
}
