#[cfg(test)]
mod tests {
    use serde::Deserialize;
    use std::env;

    #[derive(Deserialize)]
    struct Project {
        crates: Vec<Crate>,
    }

    #[derive(Deserialize, Debug)]
    struct Crate {
        display_name: String,
        deps: Vec<Dep>,
    }

    #[derive(Deserialize, Debug)]
    struct Dep {
        #[serde(rename = "crate")]
        index: usize,
        name: String,
    }

    #[test]
    fn test_toolchain_crate_is_a_dependency() {
        let runfiles = runfiles::Runfiles::create().unwrap();
        let rust_project_path =
            runfiles::rlocation!(runfiles, env::var("RUST_PROJECT_JSON").unwrap())
                .expect("rust-project.json is not in the runfiles");
        let content = std::fs::read_to_string(&rust_project_path)
            .unwrap_or_else(|_| panic!("couldn't open {:?}", rust_project_path));
        println!("{}", content);
        let project: Project =
            serde_json::from_str(&content).expect("Failed to deserialize project JSON");

        let mylib = project
            .crates
            .iter()
            .find(|c| c.display_name == "mylib")
            .expect("no crate for mylib");

        // The crate the toolchain provides is in the project, and `mylib`
        // depends on it.
        let dep = mylib
            .deps
            .iter()
            .find(|d| d.name == "runtime")
            .unwrap_or_else(|| panic!("mylib has no runtime dependency: {:?}", mylib.deps));
        assert_eq!(project.crates[dep.index].display_name, "runtime");
    }
}
