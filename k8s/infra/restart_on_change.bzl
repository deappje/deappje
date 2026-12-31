"""A test that a Deployment restarts when a file it reads once at start changes.

A pod is replaced when its template changes, and a ConfigMap that changes
is not a change of the template: the process keeps the config it read at
start. So the Deployment's pod template carries the file's SHA-256 as an
annotation, and this test fails when the annotation is not the hash of the
file as it stands, naming the value to write.
"""

def _restart_on_change_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        output = script,
        is_executable = True,
        content = """#!/usr/bin/env bash
set -euo pipefail
if command -v sha256sum >/dev/null 2>&1; then
  sum="$(sha256sum "{config}" | cut -d' ' -f1)"
else
  sum="$(shasum -a 256 "{config}" | cut -d' ' -f1)"
fi
want='{annotation}: "'"$sum"'"'
if ! grep -qF "$want" "{deployment}"; then
  echo "{deployment_path} does not restart its pod when {config_path} changes." >&2
  echo "Its pod template must carry this annotation, the file's hash as it stands:" >&2
  echo "        $want" >&2
  exit 1
fi
""".format(
            config = ctx.file.config.short_path,
            config_path = ctx.file.config.path,
            deployment = ctx.file.deployment.short_path,
            deployment_path = ctx.file.deployment.path,
            annotation = ctx.attr.annotation,
        ),
    )
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles(files = [ctx.file.config, ctx.file.deployment]))]

restart_on_change_test = rule(
    doc = "Fails when a Deployment's pod template does not carry the hash of a file its process reads at start.",
    implementation = _restart_on_change_test_impl,
    test = True,
    attrs = {
        "config": attr.label(allow_single_file = True, mandatory = True, doc = "The file the process reads once, at start."),
        "deployment": attr.label(allow_single_file = True, mandatory = True, doc = "The Deployment's manifest."),
        "annotation": attr.string(mandatory = True, doc = "The annotation's key in the pod template."),
    },
)
