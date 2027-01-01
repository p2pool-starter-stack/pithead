#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export ENGINE_CONTRACT_SCRIPT="$ROOT/tests/os/engine-contract.py"
echo '== engine contract literal, loop and unresolved-wrapper controls =='
python3 - <<'PY'
import importlib.util
import json
import os
import re
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("engine", os.environ["ENGINE_CONTRACT_SCRIPT"])
engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine)
with tempfile.TemporaryDirectory() as directory:
    file = Path(directory) / "fixture.sh"
    file.write_text("docker inspect --format '{{.State.Running}}' tor\nfor status in running restarting paused; do\n ids=$(docker ps -q --filter status=\"$status\")\ndone\n")
    rows = engine.extract(directory)
    assert len(rows) == 4, rows
    assert any(row["args"] == ["ps", "-q", "--filter", "status=restarting"] for row in rows)
    file.write_text("unknown_wrapper() {\n docker ps \"$@\"\n}\n")
    try:
        engine.extract(directory)
    except ValueError as error:
        assert "unexpandable" in str(error)
    else:
        raise AssertionError("unexpandable wrapper passed")
    file.write_text("docker ps --filter status=\"$unknown\"\n")
    try:
        engine.extract(directory)
    except ValueError:
        pass
    else:
        raise AssertionError("unknown filter variable passed")
    for engine_word in ('"$1"', '"$(container_engine)"', "podman", '"${engine}"', "$engine"):
        file.write_text(f"{engine_word} ps -q --filter status=restarting\n")
        rows = engine.extract(directory)
        assert rows == [{"args": ["ps", "-q", "--filter", "status=restarting"]}], (engine_word, rows)
    for form in (
        "docker compose -p pithead ps --status restarting -q",
        "docker container inspect tor",
        "timeout 5 docker ps -q",
        'true || "$runtime" inspect tor',
        "docker-compose ps --status restarting -q",
        '''"$engine" ps -a --format '{{.Names}}'; sudo "$engine" ps -q''',
    ):
        file.write_text(f"docker ps\n{form}\n")
        try:
            engine.extract(directory)
        except ValueError as error:
            assert "unseen engine call form" in str(error), (form, error)
        else:
            raise AssertionError(f"unseen form passed: {form}")
    for form, message in (
        ('"${compose[@]}" ps -q', "unknown engine word"),
        ('for s in created dead; do\n docker ps -q --filter status="$s"\ndone', "unexpandable status filter"),
    ):
        file.write_text(f"{form}\n")
        try:
            engine.extract(directory)
        except ValueError as error:
            assert message in str(error), (form, error)
        else:
            raise AssertionError(f"unreadable form passed: {form}")
    loop = 'for status in {}; do\n docker ps -q --filter status="$status"\ndone\n'
    file.write_text(loop.format("running") + loop.format("created dead"))
    states = {row["args"][-1] for row in engine.extract(directory)}
    assert states == {"status=running", "status=created", "status=dead"}, states
    file.write_text(loop.format("running") + 'docker ps -q --filter status="$status"\n')
    try:
        engine.extract(directory)
    except ValueError as error:
        assert "no enclosing loop" in str(error), error
    else:
        raise AssertionError("filter outside its loop passed")
with tempfile.TemporaryDirectory() as directory:
    file = Path(directory) / "fixture.sh"
    file.write_text('docker ps --filter "label=com.docker.compose.project=$project" --format "{{.Names}}"\n')
    rows = engine.extract(directory)
    manifest = file.with_suffix(".json")
    manifest.write_text(json.dumps(rows))
    def run(argv, **kwargs):
        assert argv == ["docker", "ps", "--filter", "label=com.docker.compose.project=fixture-project", "--format", "{{.Names}}"], argv
        return SimpleNamespace(returncode=0, stdout="fixture-container\n")
    with patch.object(engine.subprocess, "run", side_effect=run):
        engine.run_manifest(manifest, "fixture-project", "fixture-compose", "fixture-container")
    def refuse(argv, **kwargs):
        return SimpleNamespace(returncode=125, stdout="")
    manifest.write_text(json.dumps([{"args": ["ps", "--filter", "status=restarting"]}]))
    with patch.object(engine.subprocess, "run", side_effect=refuse):
        try:
            engine.run_manifest(manifest, "fixture-project", "fixture-compose", "fixture-container")
        except ValueError as error:
            assert re.search("status=restarting.*exit 125", str(error)), error
        else:
            raise AssertionError("refused engine form passed")
for value in ("running healthy", "exited none"):
    engine.check_shape(["inspect", "--format", "{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}"], value)
try:
    engine.check_shape(["inspect", "--format", "{{.State.Running}}"], "wrong")
except ValueError:
    pass
else:
    raise AssertionError("invalid inspect output passed")
for timestamp in (
    "2026-09-24T22:06:05.123456789Z",
    "2026-09-24T22:06:05+00:00",
    "2026-09-24 22:06:05.123456789 +0000 UTC",
):
    engine.check_shape(["inspect", "--format", "{{.State.StartedAt}}"], timestamp)
    for running in ("true", "false"):
        engine.check_shape(["inspect", "--format", "{{.Id}} {{.State.StartedAt}} {{.State.Running}}"], f"012abc {timestamp} {running}")
for template, output in (
    ("{{.State.StartedAt}}", "not-a-timestamp"),
    ("{{.State.StartedAt}}", "2026-09-24"),
    ("{{.State.StartedAt}}", "2026-09-24 22:06:05 UTC"),
    ("{{.Id}} {{.State.StartedAt}} {{.State.Running}}", "wrong 2026-09-24T22:06:05Z true"),
    ("{{.Id}} {{.State.StartedAt}} {{.State.Running}}", "012abc 2026-09-24T22:06:05Z maybe"),
    ("{{.Id}} {{.State.StartedAt}} {{.State.Running}}", "012abc 2026-09-24T22:06:05Z true extra"),
):
    try:
        engine.check_shape(["inspect", "--format", template], output)
    except ValueError:
        pass
    else:
        raise AssertionError(f"invalid timestamp identity passed: {template}")
try:
    engine.check_shape(["inspect", "--format", "{{.State.Running}}"], "fixture-private-token")
except ValueError as error:
    assert "fields=1" in str(error), error
    assert "fixture-private-token" not in str(error), error
else:
    raise AssertionError("invalid running state passed")
root = Path(os.environ["ENGINE_CONTRACT_SCRIPT"]).parents[2] / "lib/pithead"
rows = engine.extract(root)
for args in (
    ["compose", "ps", "--all", "--format", "{{.Name}}"],
    ["compose", "ps", "--all"],
    ["ps", "-a", "--format", "{{.Names}}"],
):
    assert {"args": args} in rows, args
assert any("exit_code={{.ExitCode}}" in row["args"][-1] for row in rows)
for row in rows:
    try:
        engine.check_shape(row["args"], "")
    except ValueError as error:
        assert "unclassified" not in str(error), (row, error)
print("engine contract selftest: PASS")
PY
