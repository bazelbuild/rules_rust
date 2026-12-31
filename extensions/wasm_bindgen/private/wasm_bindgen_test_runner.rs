//! A Bazel wrapper for the wasm-bindgen-test-runner binary.

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{exit, Command};

use runfiles::{rlocation, Runfiles};

fn write_webdriver_for_browser(
    original: &Path,
    section: Option<&str>,
    args: &Vec<String>,
    browser: &Option<PathBuf>,
    output: &Path,
) {
    // If no section is provided, simply copy the file and early return.
    let section = match section {
        Some(s) => s,
        None => {
            fs::copy(original, output).unwrap_or_else(|e| {
                panic!(
                    "Failed to copy webdriver config: {} -> {}\n{:?}",
                    original.display(),
                    output.display(),
                    e
                );
            });
            return;
        }
    };

    let content = fs::read_to_string(original).unwrap_or_else(|e| {
        panic!(
            "Failed to read webdriver.json at: {}\n{:?}",
            original.display(),
            e
        )
    });

    let mut json_data: serde_json::Value = serde_json::from_str(&content).unwrap_or_else(|e| {
        panic!(
            "Failed to deserialize json at: {}\n{:?}",
            original.display(),
            e
        )
    });

    let options = json_data
        .as_object_mut()
        .unwrap()
        .entry(section)
        .or_insert_with(|| serde_json::json!({}));

    if let Some(binary) = browser {
        options.as_object_mut().unwrap().insert(
            "binary".to_string(),
            serde_json::Value::String(binary.to_string_lossy().to_string()),
        );
    }

    let current_args = options
        .as_object_mut()
        .unwrap()
        .entry("args")
        .or_insert_with(|| serde_json::json!([]));

    for arg in args {
        current_args
            .as_array_mut()
            .unwrap_or_else(|| panic!("Unable to access args array for section `{}`", section))
            .push(serde_json::json!(arg));
    }

    fs::write(
        output,
        serde_json::to_string_pretty(&json_data).expect("Failed to serialize json data"),
    )
    .unwrap_or_else(|e| {
        panic!(
            "Failed to write webdriver config: {}\n{:?}",
            output.display(),
            e
        )
    });
}

/// Copy the runfiles of the wasm target into a directory of real files.
///
/// `wasm-bindgen-test-runner` serves its working directory but refuses to
/// follow symlinks out of it, which is all a runfiles directory contains (when
/// there is one at all). The directory is laid out as a runfiles directory so
/// `fetch("/<rlocationpath>")` finds each file, which is also what
/// `Runfiles::builder().directory("/")` resolves to.
fn stage_wasm_runfiles(runfiles: &Runfiles, manifest: &Path, output: &Path) {
    let workspace = env::var("TEST_WORKSPACE").expect("Failed to find TEST_WORKSPACE env var");

    let content = fs::read_to_string(manifest)
        .unwrap_or_else(|e| panic!("Failed to read {}\n{:?}", manifest.display(), e));

    fs::create_dir_all(output)
        .unwrap_or_else(|e| panic!("Failed to create directory: {}\n{:?}", output.display(), e));

    for short_path in content.lines().filter(|line| !line.is_empty()) {
        let rlocationpath = match short_path.strip_prefix("../") {
            Some(path) => path.to_string(),
            None => format!("{}/{}", workspace, short_path),
        };
        let src = rlocation!(runfiles, &rlocationpath)
            .unwrap_or_else(|| panic!("Failed to locate runfile: {}", rlocationpath));
        let dest = output.join(&rlocationpath);
        fs::create_dir_all(dest.parent().unwrap())
            .unwrap_or_else(|e| panic!("Failed to create parent of {}\n{:?}", dest.display(), e));
        fs::copy(&src, &dest).unwrap_or_else(|e| {
            panic!(
                "Failed to copy runfile: {} -> {}\n{:?}",
                src.display(),
                dest.display(),
                e
            )
        });
    }
}

/// Joins arguments for `GECKODRIVER_ARGS`, which `wasm-bindgen-test-runner` splits like a shell.
/// Versions before 0.2.102 keep both `\` of an escaped one, which Windows accepts in a drive path.
fn escape_args(args: &[String]) -> String {
    let escape = |arg: &String| {
        let mut escaped = String::new();
        for c in arg.chars() {
            if c.is_whitespace() || matches!(c, '\\' | '\'' | '"') {
                escaped.push('\\');
            }
            escaped.push(c);
        }
        escaped
    };
    args.iter().map(escape).collect::<Vec<_>>().join(" ")
}

fn main() {
    let runfiles = Runfiles::create().expect("Failed to locate runfiles");

    let test_runner = rlocation!(
        runfiles,
        env::var("WASM_BINDGEN_TEST_RUNNER").expect("Failed to find TEST_WASM_BINARY env var")
    )
    .expect("Failed to locate test binary");
    let test_bin = rlocation!(
        runfiles,
        env::var("TEST_WASM_BINARY").expect("Failed to find TEST_WASM_BINARY env var")
    )
    .expect("Failed to locate test binary");

    let browser_type = env::var("BROWSER_TYPE").expect("Failed to find `BROWSER_TYPE` env var");
    let browser = env::var_os("BROWSER").map(|_| {
        rlocation!(runfiles, env::var("BROWSER").unwrap()).expect("Failed to locate browser")
    });

    let webdriver = rlocation!(
        runfiles,
        env::var("WEBDRIVER").expect("Failed to find WEBDRIVER env var.")
    )
    .expect("Failed to locate webdriver");

    let webdriver_json = rlocation!(
        runfiles,
        env::var("WEBDRIVER_JSON").expect("Failed to find WEBDRIVER_JSON env var.")
    )
    .expect("Failed to locate webdriver");

    // The test runs from a different working directory so nothing may stay
    // relative to the current one.
    let test_runner = std::path::absolute(test_runner).expect("Failed to resolve test runner");
    let test_bin = std::path::absolute(test_bin).expect("Failed to resolve test binary");
    let browser = browser.map(|path| std::path::absolute(path).expect("Failed to resolve browser"));
    let webdriver = std::path::absolute(webdriver).expect("Failed to resolve webdriver");

    // Update any existing environment variables.
    let mut env = env::vars().collect::<BTreeMap<_, _>>();
    env.insert("TMP".to_string(), env["TEST_TMPDIR"].clone());
    env.insert("TEMP".to_string(), env["TEST_TMPDIR"].clone());
    env.insert("TMPDIR".to_string(), env["TEST_TMPDIR"].clone());
    env.insert("HOME".to_string(), env["TEST_TMPDIR"].clone());
    env.insert("USERPROFILE".to_string(), env["TEST_TMPDIR"].clone());

    let webdriver_args =
        env::var("WEBDRIVER_ARGS").expect("Failed to find WEBDRIVER_ARGS env var.");

    let undeclared_test_outputs = PathBuf::from(
        env::var("TEST_UNDECLARED_OUTPUTS_DIR")
            .expect("TEST_UNDECLARED_OUTPUTS_DIR should always be defined for tests."),
    );

    let updated_webdriver_json = undeclared_test_outputs.join("webdriver.json");
    env.insert(
        "WASM_BINDGEN_TEST_WEBDRIVER_JSON".to_string(),
        updated_webdriver_json.to_string_lossy().to_string(),
    );

    // Configure the appropriate environment and config values for the browser.
    match browser_type.as_str() {
        "chrome" => {
            env.insert(
                "CHROMEDRIVER".to_string(),
                webdriver.to_string_lossy().to_string(),
            );

            let user_data_dir = undeclared_test_outputs.join("user_data_dir");

            write_webdriver_for_browser(
                &webdriver_json,
                Some("goog:chromeOptions"),
                &vec![format!("user-data-dir={}", user_data_dir.display())],
                &browser,
                &updated_webdriver_json,
            );

            env.insert("CHROMEDRIVER_ARGS".to_string(), webdriver_args);
        }
        "firefox" => {
            env.insert(
                "GECKODRIVER".to_string(),
                webdriver.to_string_lossy().to_string(),
            );

            write_webdriver_for_browser(
                &webdriver_json,
                Some("moz:firefoxOptions"),
                &Vec::new(),
                &browser,
                &updated_webdriver_json,
            );

            // Sandboxing is always disabled as by default tests run in sandboxes anyway
            // and creating an additional one would result in errors.
            env.insert("MOZ_DISABLE_CONTENT_SANDBOX".to_string(), "1".to_string());

            let mut args = Vec::new();

            // Define a clean profile root that can be checked at the end of tests.
            let profile_root = undeclared_test_outputs.join("profile_root");
            fs::create_dir_all(&profile_root).unwrap_or_else(|e| {
                panic!(
                    "Failed to create directory: {}\n{:?}",
                    profile_root.display(),
                    e
                )
            });

            // geckodriver directly accepts the profile root arg so it's tracked here
            // as there's no way to write this info in a usable way to the `webdriver.json`.
            args.push(format!("--profile-root={}", profile_root.display()));

            // geckodriver explicitly accepts a browser flag so we pass that in addition
            // to setting it in the webdriver.json config.
            if let Some(browser) = browser {
                args.push(format!("--binary={}", browser.display()));
            }

            // Ensure logs are always complete.
            args.push("--log-no-truncate".to_string());

            // Some arguments must be passed to geckodriver directly to ensure it's
            // launched in an expected manner
            env.insert("GECKODRIVER_ARGS".to_string(), escape_args(&args));
        }
        "safari" => {
            write_webdriver_for_browser(
                &webdriver_json,
                None,
                &Vec::new(),
                &browser,
                &updated_webdriver_json,
            );

            env.insert("SAFARIDRIVER_ARGS".to_string(), webdriver_args);
        }
        _ => {
            panic!("Unexpected browser type: {}", browser_type)
        }
    }

    let wasm_runfiles = rlocation!(
        runfiles,
        env::var("TEST_WASM_RUNFILES").expect("Failed to find TEST_WASM_RUNFILES env var.")
    )
    .expect("Failed to locate wasm runfiles");
    let server_root = PathBuf::from(&env["TEST_TMPDIR"]).join("wasm_runfiles");
    stage_wasm_runfiles(&runfiles, &wasm_runfiles, &server_root);

    // Run the test
    let mut command = Command::new(test_runner);
    command
        .envs(env)
        .current_dir(server_root)
        .arg(test_bin)
        .args(env::args().skip(1));
    let result = command
        .status()
        .unwrap_or_else(|_| panic!("Failed to spawn command: {:#?}", command));

    if !result.success() {
        exit(
            result
                .code()
                .expect("Completed processes will always have exit codes."),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escapes_what_a_shell_would_change() {
        let args = [
            "--profile-root=/tmp/profile_root".to_string(),
            r"--profile-root=C:\tmp\profile root".to_string(),
            "--binary=/it's/firefox".to_string(),
        ];
        assert_eq!(
            escape_args(&args),
            r"--profile-root=/tmp/profile_root --profile-root=C:\\tmp\\profile\ root --binary=/it\'s/firefox"
        );
    }
}
