#[cfg(test)]
mod tests {
    use serde::Deserialize;

    use std::collections::BTreeSet;
    use std::env;
    use std::path::PathBuf;

    #[allow(clippy::uninlined_format_args)]
    #[test]
    fn test_aspect_traverses_all_the_right_corners_of_target_graph() {
        let rust_project_path = PathBuf::from(env::var("RUST_PROJECT_JSON").unwrap());

        let content = std::fs::read_to_string(&rust_project_path)
            .unwrap_or_else(|_| panic!("couldn't open {:?}", rust_project_path));

        for dep in &[
            "lib_dep",
            "actual_dep",
            "dep_of_aliased_dep",
            "custom_actual_dep",
            "dep_of_custom_aliased_dep",
            "extra_test_dep",
            "proc_macro_dep",
            "extra_proc_macro_dep",
        ] {
            assert!(
                content.contains(dep),
                "expected rust-project.json to contain {}.",
                dep
            );
        }
    }

    #[test]
    fn test_aliases_are_applied() {
        let rust_project_path = PathBuf::from(env::var("RUST_PROJECT_JSON").unwrap());

        let content = std::fs::read_to_string(&rust_project_path)
            .unwrap_or_else(|_| panic!("couldn't open {:?}", rust_project_path));

        let project: Project =
            serde_json::from_str(&content).expect("Failed to deserialize project JSON");

        let renamed_proc_macro_dep_index = project
            .crates
            .iter()
            .enumerate()
            .find(|(_, krate)| krate.display_name == "renamed_proc_macro_dep")
            .map(|(index, _)| index)
            .unwrap();
        let krate = project
            .crates
            .iter()
            .find(|krate| krate.display_name == "mylib")
            .unwrap();
        let dep = krate
            .deps
            .iter()
            .find(|dep| dep.krate == renamed_proc_macro_dep_index)
            .unwrap();
        assert_eq!(dep.name, "shorter_name");
    }

    /// The dependencies are the crates the compile action is given, so a
    /// dependency is found whichever rule or attribute it arrives through.
    #[test]
    fn test_deps_are_the_crates_given_to_the_compile_action() {
        let rust_project_path = PathBuf::from(env::var("RUST_PROJECT_JSON").unwrap());

        let content = std::fs::read_to_string(&rust_project_path)
            .unwrap_or_else(|_| panic!("couldn't open {:?}", rust_project_path));

        let project: Project =
            serde_json::from_str(&content).expect("Failed to deserialize project JSON");

        // `mylib_test` shares the root module of `mylib`, and so its entry.
        let krate = project
            .crates
            .iter()
            .find(|krate| krate.display_name == "mylib")
            .unwrap();
        let deps = krate
            .deps
            .iter()
            .map(|dep| project.crates[dep.krate].display_name.as_str())
            .collect::<BTreeSet<_>>();

        for dep in &[
            "lib_dep",
            // Behind an `alias`.
            "actual_dep",
            // Behind a rule which forwards the providers of another target.
            "custom_actual_dep",
            // Behind a `rust_library_group`.
            "dep_of_group",
            "proc_macro_dep",
            "renamed_proc_macro_dep",
        ] {
            assert!(
                deps.contains(dep),
                "expected mylib to depend on {}: {:?}",
                dep,
                deps
            );
        }

        // Transitive dependencies are not dependencies of the crate.
        for dep in &["dep_of_aliased_dep", "dep_of_custom_aliased_dep"] {
            assert!(
                !deps.contains(dep),
                "expected mylib not to depend on {}: {:?}",
                dep,
                deps
            );
        }
    }

    #[derive(Deserialize)]
    struct Project {
        crates: Vec<Crate>,
    }

    #[derive(Debug, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
    struct Crate {
        display_name: String,
        deps: BTreeSet<Dep>,
    }

    #[derive(Debug, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
    struct Dep {
        #[serde(rename = "crate")]
        krate: usize,
        name: String,
    }
}
