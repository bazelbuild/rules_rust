"""Runs a binary built with `--dynamic_mode=fully`."""

def _dynamic_mode_fully_transition_impl(_settings, _attr):
    return {"//command_line_option:dynamic_mode": "fully"}

_dynamic_mode_fully_transition = transition(
    implementation = _dynamic_mode_fully_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:dynamic_mode"],
)

def _dynamic_mode_fully_test_impl(ctx):
    binary = ctx.attr.binary[0][DefaultInfo]
    executable = binary.files_to_run.executable

    # Run the binary from its runfiles, where its RPATH finds its shared libraries.
    launcher = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        output = launcher,
        content = "#!/usr/bin/env bash\nexec \"${{TEST_SRCDIR}}/{}/{}\" \"$@\"\n".format(
            ctx.workspace_name,
            executable.short_path,
        ),
        is_executable = True,
    )
    return [DefaultInfo(
        executable = launcher,
        runfiles = ctx.runfiles(files = [executable]).merge(binary.default_runfiles),
    )]

dynamic_mode_fully_test = rule(
    doc = "Builds `binary` with `--dynamic_mode=fully` and runs it.",
    implementation = _dynamic_mode_fully_test_impl,
    attrs = {
        "binary": attr.label(
            doc = "The binary to run.",
            cfg = _dynamic_mode_fully_transition,
            executable = True,
            mandatory = True,
        ),
    },
    test = True,
)
