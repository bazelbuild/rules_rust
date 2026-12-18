use std::ffi::OsString;
use std::path::PathBuf;
use std::process::{exit, Command};

const WRAPPED_TOOL_NAME: &str = env!("WRAPPED_TOOL_NAME");
const WRAPPED_TOOL_TARGET: &str = env!("WRAPPED_TOOL_TARGET");
const WRAPPED_TOOL_ROOTPATH: &str = env!("WRAPPED_TOOL_ROOTPATH");
const WRAPPED_TOOL_PATH_TARGETS: &str = env!("WRAPPED_TOOL_PATH_TARGETS");

#[cfg(not(target_os = "windows"))]
const PATH_SEPARATOR: &str = ":";
#[cfg(target_os = "windows")]
const PATH_SEPARATOR: &str = ";";

fn main() {
    let runfiles = runfiles::Runfiles::current();
    let wrapped_tool_path: PathBuf = runfiles
        .as_ref()
        .map_err(|_| ())
        .and_then(|runfiles| {
            let path = runfiles::rlocation!(runfiles, WRAPPED_TOOL_TARGET).ok_or(())?;
            if !path.exists() {
                return Err(());
            }
            Ok(path)
        })
        .unwrap_or_else(|_| {
            std::env::current_dir()
                .expect("Failed to get current directory")
                .join(WRAPPED_TOOL_ROOTPATH)
        });

    if !wrapped_tool_path.exists() {
        panic!(
            "{WRAPPED_TOOL_NAME} does not exist at: {}",
            wrapped_tool_path.display()
        );
    }

    let tool_directory = wrapped_tool_path
        .parent()
        .expect("parent directory of tool binary");
    let mut new_path = OsString::from(tool_directory);
    if let Ok(runfiles) = &runfiles {
        for target in WRAPPED_TOOL_PATH_TARGETS.split_whitespace() {
            if let Some(directory) = runfiles::rlocation!(runfiles, target)
                .as_deref()
                .and_then(std::path::Path::parent)
            {
                new_path.push(PATH_SEPARATOR);
                new_path.push(directory);
            }
        }
    }
    new_path.push(PATH_SEPARATOR);
    new_path.push(std::env::var_os("PATH").unwrap_or_default());

    let working_directory = std::env::var_os("BUILD_WORKING_DIRECTORY")
        .map(PathBuf::from)
        .unwrap_or_else(|| std::env::current_dir().expect("Failed to get build working directory"));

    let args: Vec<OsString> = std::env::args_os().skip(1).collect();

    // `rustc` and `rustdoc` live in `bin/` of the toolchain's generated
    // sysroot, the only place that holds the standard library: their own
    // default sysroot is the downloaded compiler, which does not.
    let sysroot = match WRAPPED_TOOL_NAME {
        "rustc" | "rustdoc" if !has_sysroot_arg(&args) => Some(
            tool_directory
                .parent()
                .expect("sysroot directory of tool binary")
                .to_path_buf(),
        ),
        _ => None,
    };

    let mut command = Command::new(&wrapped_tool_path);
    command
        .current_dir(&working_directory)
        .args(&args)
        .env("PATH", new_path);
    if let Some(sysroot) = sysroot {
        command.arg("--sysroot").arg(sysroot);
    }
    let status = command
        .status()
        .unwrap_or_else(|e| panic!("Failed to run spawn command: {:#?}\n{:#}", command, e));
    if let Some(exit_code) = status.code() {
        exit(exit_code);
    }
    exit_for_signal(&status);
    panic!("Child rustfmt process didn't exit or get a signal - don't know how to handle it");
}

fn has_sysroot_arg(args: &[OsString]) -> bool {
    args.iter().any(|arg| {
        arg.to_str()
            .is_some_and(|arg| arg == "--sysroot" || arg.starts_with("--sysroot="))
    })
}

#[cfg(target_family = "unix")]
fn exit_for_signal(status: &std::process::ExitStatus) {
    use std::os::unix::process::ExitStatusExt;
    if let Some(signal) = status.signal() {
        exit(signal);
    }
}

#[cfg(not(target_family = "unix"))]
#[allow(unused)]
fn exit_for_signal(status: &std::process::ExitStatus) {}
