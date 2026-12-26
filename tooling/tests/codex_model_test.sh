#!/usr/bin/env bash
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"

python3 -B - "$REPO_ROOT" <<'PY'
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib

repo = Path(sys.argv[1])
old, new = "gpt-6.2-astra", "gpt-6.3-astra"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    script = root / "tooling/scripts/codex-model.py"
    config = root / "agents/adapters/codex/models.toml"
    for path in (script, config):
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(repo / path.relative_to(root), path)

    # Isolate both Codex discovery and the caller's settings.
    home = root / "home"
    home.mkdir()
    stub = root / "codex"
    stub.write_text('#!/bin/sh\nfor arg do printf "%s\\0" "$arg"; done > args\n')
    stub.chmod(0o755)
    env = dict(PATH=tmp, HOME=str(home), CODEX_HOME=str(home / ".codex"))
    log = root / "args"

    def invoke(*args, reject=False):
        log.unlink(missing_ok=True)
        result = subprocess.run([sys.executable, script, *args], cwd=root, env=env,
                                capture_output=True, text=True, timeout=10)
        assert bool(result.returncode) == reject, (args, result.stderr)
        if reject or "--run" not in args:
            assert not log.exists(), args
            if not reject:
                return json.loads(result.stdout)
        else:
            return log.read_bytes().decode().split("\0")[:-1]

    shipped = tomllib.loads(config.read_text())["models"]
    assert invoke("--check") == {"checked": len(shipped)}
    for model in (old, new):
        entry = shipped[model]
        assert invoke("--model", model) == dict(model=model, effort=entry.get("effort"),
                                                guidance=entry.get("guidance", "").strip())

    sol = "gpt-6.2-sol"
    prompt = '--help $(echo x) "한글"'
    for task, model, effort in (("quick", sol, "medium"), ("standard", sol, "high"),
                                ("complex", new, "max"), ("review", new, "max"),
                                ("parallel", new, "ultra"), ("delegated", new, "persistent")):
        assert invoke("--task", task, "--prompt", prompt) == dict(model=model, effort=effort, guidance="")
        assert invoke("--run", "--task", task, "--prompt", prompt) == [
            "--model", model, "-c", f'model_reasoning_effort="{effort}"', "--", prompt]
    assert invoke("--task", "quick", "--model", new)["effort"] == "medium"
    assert invoke("--task", "quick", "--model", new, "--effort", "max") == dict(
        model=new, effort="max", guidance="")
    assert invoke("--model", new, "--effort", "medium")["effort"] == "medium"
    for args in (("--task", "unknown"), ("--task", "delegated", "--model", sol),
                 ("--task", "quick", "--model", "another/model"), ("--effort", "max"),
                 ("--task", "quick", "--effort", "persistent"), ("--model", new, "--effort", "typo")):
        invoke("--run", *args, reject=True)
    invoke("--check", "--task", "quick", reject=True)
    invoke("--check", "--effort", "max", reject=True)
    for invalid in ('typo = {model = "gpt-6.3-astra", effort = "high"}',
                    'quick = {model = "other", effort = "high"}',
                    'quick = {model = "gpt-6.2-sol", effort = "persistent"}',
                    'quick = {model = "gpt-6.2-sol", effort = 1}',
                    'quick = {model = "gpt-6.2-sol"}',
                    'quick = {model = "gpt-6.2-sol", effort = "high", sandbox = false}'):
        config.write_text(f"[models]\n[tasks]\n{invalid}\n")
        invoke("--check", reject=True)
        invoke("--run", "--task", "quick", reject=True)

    config.write_text(f'[models."{old}"]\neffort = "high"\nguidance = "검토 범위"\n'
                      f'[tasks]\nreview = {{model = "{new}", effort = "max"}}\n')
    assert invoke("--task", "review", "--model", old) == dict(model=old, effort="max", guidance="검토 범위")
    invoke("--run", "--task", "review", "--model", old, reject=True)
    assert invoke("--run", "--task", "review", "--model", old, "--prompt", prompt) == [
        "--model", old, "-c", 'model_reasoning_effort="max"', "--", "검토 범위\n\n" + prompt]

    # A profile-only file remains usable and never silently substitutes a missing task.
    config.write_text(f'[models."{old}"]\neffort = "high"\nguidance = "검토 범위"\n'
                      f'[models."{new}"]\neffort = "medium"\n')
    invoke("--run", "--task", "quick", reject=True)
    assert invoke("--model", old, "--prompt", prompt) == dict(model=old, effort="high", guidance="검토 범위")
    assert invoke("--run", "--model", old, "--prompt", prompt) == [
        "--model", old, "-c", 'model_reasoning_effort="high"', "--", "검토 범위\n\n" + prompt]
    assert invoke("--run", "--model", new, "--prompt", prompt) == [
        "--model", new, "-c", 'model_reasoning_effort="medium"', "--", prompt]
    assert invoke() == dict(model=None, effort=None, guidance="")
    assert invoke("--run") == []
    for unknown in (old + "-other", old.upper(), "provider/model", "local/name:tag-1.0"):
        assert invoke("--model", unknown) == dict(model=unknown, effort=None, guidance="")
        assert invoke("--run", "--model", unknown) == ["--model", unknown]

    invoke("--run", "--model", old, reject=True)
    invoke("--run", "--model", old, "--prompt", "  ", reject=True)
    invoke("--run", "--model=--help", reject=True)
    for bad in ("", "/missing", "invalid/", "bad//model", "bad/../model", "model:", "two words", "x\n"):
        invoke("--model", bad, reject=True)
    assert invoke("--run", "--prompt=--help") == ["--", "--help"]
    for args in (("--run",), ("--model", new), ("--prompt", prompt)):
        invoke("--check", *args, reject=True)
    assert invoke("--check") == {"checked": 2}

    config.write_text(f'[models."{old}"]\neffort = "persistent"\n'
                      f'[models."{new}"]\neffort = "persistent"\n')
    invoke("--check", reject=True)
    invoke("--model", old, reject=True)
    assert invoke("--model", new)["effort"] == "persistent"
    assert invoke("--run", "--model", new) == [
        "--model", new, "-c", 'model_reasoning_effort="persistent"']
    assert invoke("--run") == []
    config.write_text(f'[models."{old}"]\neffort = "max"\n[models."{new}"]\neffort = "none"\n')
    assert invoke("--model", old)["effort"] == "max"
    invoke("--run", "--model", new, reject=True)
    for model in ("gpt-6.2-sol", "gpt-6.1-sol", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna"):
        config.write_text(f'[models."{model}"]\neffort = "persistent"\n')
        invoke("--run", "--model", model, reject=True)
        invoke("--check", reject=True)
        assert invoke("--model", new)["effort"] is None
        config.write_text(f'[models."{model}"]\neffort = "ultra"\n')
        if model == "gpt-5.6-luna":
            invoke("--model", model, reject=True)
            config.write_text(f'[models."{model}"]\neffort = "max"\n')
        assert invoke("--check") == {"checked": 1}
    config.write_text('[models."provider/name:tag"]\neffort = "none"\n')
    assert invoke("--run", "--model", "provider/name:tag") == [
        "--model", "provider/name:tag", "-c", 'model_reasoning_effort="none"']
    assert invoke("--check") == {"checked": 1}
    for invalid in ('effort = "unknown"', 'sandbox_mode = "read-only"', 'guidance = 0', "[broken"):
        config.write_text(f'[models."{new}"]\n{invalid}\n')
        invoke("--run", "--model", new, "--prompt", prompt, reject=True)
        invoke("--check", reject=True)
    assert not list(home.iterdir())
PY
