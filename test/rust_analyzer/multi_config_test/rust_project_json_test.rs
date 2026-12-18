#[cfg(test)]
mod tests {
    use serde::Deserialize;
    use std::env;
    use std::path::PathBuf;

    #[derive(Deserialize)]
    struct Project {
        crates: Vec<Crate>,
    }

    #[derive(Deserialize, Debug)]
    struct Crate {
        display_name: String,
        root_module: String,
        target: String,
        cfg: Vec<String>,
        deps: Vec<Dep>,
    }

    #[derive(Deserialize, Debug)]
    struct Dep {
        #[serde(rename = "crate")]
        index: usize,
        name: String,
    }

    const WASM: &str = "wasm32-unknown-unknown";

    fn load_project() -> Project {
        let rust_project_path = PathBuf::from(env::var("RUST_PROJECT_JSON").unwrap());
        let content = std::fs::read_to_string(&rust_project_path)
            .unwrap_or_else(|_| panic!("couldn't open {:?}", rust_project_path));
        println!("{}", content);
        serde_json::from_str(&content).expect("Failed to deserialize project JSON")
    }

    fn dep_names(krate: &Crate) -> Vec<&str> {
        let mut names: Vec<&str> = krate.deps.iter().map(|d| d.name.as_str()).collect();
        names.sort();
        names
    }

    #[test]
    fn test_one_crate_per_target() {
        let project = load_project();

        let mylibs: Vec<&Crate> = project
            .crates
            .iter()
            .filter(|c| c.display_name == "mylib")
            .collect();
        assert_eq!(
            mylibs.len(),
            2,
            "expected a host crate and a wasm32 crate for mylib, got {:#?}",
            mylibs
        );

        let wasm = mylibs
            .iter()
            .find(|c| c.target == WASM)
            .expect("no wasm32 crate for mylib");
        let host = mylibs
            .iter()
            .find(|c| c.target != WASM)
            .expect("no host crate for mylib");

        // Same source, one crate per configuration.
        assert_eq!(wasm.root_module, host.root_module);

        // Each carries the features of its own configuration only.
        assert!(
            wasm.cfg.iter().any(|c| c == "feature=\"wasm\""),
            "{:?}",
            wasm.cfg
        );
        assert!(
            !wasm.cfg.iter().any(|c| c == "feature=\"native\""),
            "{:?}",
            wasm.cfg
        );
        assert!(
            host.cfg.iter().any(|c| c == "feature=\"native\""),
            "{:?}",
            host.cfg
        );
        assert!(
            !host.cfg.iter().any(|c| c == "feature=\"wasm\""),
            "{:?}",
            host.cfg
        );

        // The host crate merged the dependencies of `mylib_test`, which only
        // exists on the host; the wasm32 crate did not.
        assert_eq!(dep_names(host), vec!["extra_test_dep", "lib_dep"]);
        assert_eq!(dep_names(wasm), vec!["lib_dep"]);

        // Dependencies resolve to crates of the same target.
        for krate in [wasm, host] {
            for dep in &krate.deps {
                let dep_crate = &project.crates[dep.index];
                assert_eq!(
                    dep_crate.target, krate.target,
                    "{} of {} ({}) resolved to a crate for {}",
                    dep.name, krate.display_name, krate.target, dep_crate.target
                );
            }
        }
    }
}
