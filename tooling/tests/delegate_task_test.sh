#!/usr/bin/env bash
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"

python3 -B - "$REPO_ROOT" <<'PY'
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

helper = Path(sys.argv[1]) / "agents/skills/delegate-task/scripts/herdr_delegate.py"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    work = root / "project with spaces"
    work.mkdir()
    log = work / "calls"
    # No live Herdr socket, provider CLI, credentials, or user config in this environment.
    env = dict(HOME=str(root), PATH=str(root), HERDR_ENV="1", HERDR_WORKSPACE_ID="w3", HERDR_PANE_ID="w3:p6")
    stub = root / "herdr"
    stub.write_text(f"#!{sys.executable}\n" + r'''
import json, os, sys
from pathlib import Path

args = sys.argv[1:]
with open("calls", "a") as log:
    print(json.dumps(args), file=log)
case = os.environ["CASE"]
info = dict(pane_id="w3:p7", terminal_id="term-7", cwd=str(Path.cwd()), agent_status="idle")
if case == "letter-pane": info["pane_id"] = "w3:pH"
if case == "missing-dir": del info["cwd"]
if args[:2] == ["pane", "split"]:
    if case == "malformed": sys.exit("broken split")
    if case == "bad-pane": info["pane_id"] = "--current"
    if case == "other-workspace": info["pane_id"] = "wA:pH"
    if case == "wrong-metadata": info["workspace_id"] = "w7"
    if case == "current": info["pane_id"] = "w3:p6"
    if case == "bad-suffix": info["pane_id"] = "w3:pH:other"
    if case == "occupied": info["agent"] = "claude"
    if case == "wrong-dir": info["cwd"] = "/"
    result = dict(type="pane_info", pane=info)
elif args[:2] == ["agent", "start"]:
    info.update(name=args[2], agent=args[4], interactive_ready=True)
    if case == "start-blocked": info["agent_status"] = "blocked"
    if case == "unready": info["interactive_ready"] = False
    if case == "other-agent": info["agent"] = "codex"
    if case == "other-name": info["name"] = "unrelated"
    if case == "moved": info["pane_id"] = "w9:p3"
    if case == "moved-workspace": info["workspace_id"] = "w7"
    if case == "missing-terminal": del info["terminal_id"]
    if case == "new-terminal": info["terminal_id"] = "term-8"
    if case == "changed-dir": info["cwd"] = "/"
    if case == "lost-dir": del info["cwd"]
    result = dict(type="agent_started", agent=info, argv=args[8:])
elif args[:2] == ["agent", "prompt"]:
    if case == "timeout": sys.exit("timeout " + args[3])
    if case == "bad-json":
        print(args[3])
        sys.exit()
    info.update(name=args[2], agent_status="done")
    if case in ("blocked", "unknown", "working"): info["agent_status"] = case
    if case == "replaced": info["terminal_id"] = "term-9"
    result = dict(type="agent_prompted", agent=info)
else:
    sys.exit("unexpected operation")
print(json.dumps(dict(result=result)))
''')
    stub.chmod(0o755)
    brief = 'proof-only $(touch unexpected) "테스트" --run'

    def invoke(*args, case="ok", reject=False, count=0, body=brief, inside=True, workspace=True, caller="w3:p6"):
        log.unlink(missing_ok=True)
        child = dict(env, CASE=case, HERDR_PANE_ID=caller)
        if not workspace:
            del child["HERDR_WORKSPACE_ID"]
        if not inside:
            del child["HERDR_ENV"]
        p = subprocess.run([sys.executable, "-IB", helper, *args], cwd=work, env=child,
                           input=body, text=True, capture_output=True, timeout=10)
        assert bool(p.returncode) == reject, (args, case, p.stderr)
        assert "proof-only" not in p.stdout + p.stderr and "Traceback" not in p.stderr
        calls = [json.loads(s) for s in log.read_text().splitlines()] if log.exists() else []
        assert len(calls) == count, (case, len(calls))
        if count == 3:
            assert calls[-1][:2] == ["agent", "prompt"] and "task-" in p.stderr
        if not reject:
            return json.loads(p.stdout), calls

    claude = ("--agent", "claude", "--task", "review")
    agy = ("--agent", "agy", "--model", "fixture-model", "--task", "standard")
    # All previews are offline, even without the target executables.
    for task, model, effort, google in (("quick", "sonnet", "medium", "low"),
                                        ("standard", "sonnet", "high", "medium"),
                                        ("complex", "opus", "max", "high"),
                                        ("review", "opus", "max", "high")):
        assert invoke("--agent", "claude", "--task", task, inside=False)[0] == dict(
            agent="claude", model=model, effort=effort)
        assert invoke("--agent", "agy", "--task", task, "--model", "fixture-model")[0] == dict(
            agent="agy", model="fixture-model", effort=google)
    invoke(*claude, "--run", reject=True)
    for cli in ("claude", "agy"):
        (root / cli).symlink_to(stub)
    invoke(*claude, "--run", reject=True, inside=False)
    for bad in (("--task", "quick"), ("--agent", "agy", "--task", "quick"),
                (*claude, "--model=--help"), (*claude, "--model", "x;echo"),
                (*agy, "--effort", "max"), ("--agent", "agy", "--task", "review", "--model", "Orchestrator")):
        invoke(*bad, "--run", reject=True)
    for bad in ("", "  ", "a\nb", "a\x1bb", "x" * 8193, "x" * 8192 + "\ny"):
        invoke(*claude, "--run", reject=True, body=bad)

    names = set()
    for args, cli, model, effort in ((claude, "claude", "opus", "max"),
                                     ((*claude, "--model", "sonnet", "--effort", "high"), "claude", "sonnet", "high"),
                                     (agy, "agy", "fixture-model", "medium")):
        result, calls = invoke(*args, "--run", count=3, body=brief + "\n")
        name = result["name"]
        assert re.fullmatch(r"task-[a-f0-9]+", name) and name not in names
        names.add(name)
        assert result == dict(name=name, pane="w3:p7", status="done")
        assert calls[0] == ["pane", "split", "--current", "--direction", "right", "--no-focus", "--cwd", str(work)]
        assert calls[1] == ["agent", "start", name, "--kind", cli, "--pane", "w3:p7",
                            "--", "--model", model, "--effort", effort]
        assert calls[2][:3] == ["agent", "prompt", name] and calls[2][3].endswith(brief)
        assert calls[2][4:] == ["--wait", "--timeout", "120000"]

    result, calls = invoke(*claude, "--model", "fable", "--run", case="letter-pane", count=3)
    assert result["pane"] == "w3:pH" and calls[1][6] == "w3:pH"
    readonly = (*claude, "--model", "fable", "--read-only")
    preview = invoke(*readonly, inside=False)[0]
    assert preview == dict(agent="claude", model="fable", effort="max", read_only=True)
    result, calls = invoke(*readonly, "--run", case="letter-pane", count=3)
    assert calls[1][8:] == ["--model", "fable", "--effort", "max", "--safe-mode", "--restricted",
                            "--strict-mcp-config", "--disable-slash-commands", "--tools", "Read,Glob,Grep",
                            "--permission-mode", "dontAsk"]
    invoke(*agy, "--read-only", "--run", reject=True)
    invoke(*readonly, "--run", case="missing-dir", reject=True, count=1)
    invoke(*readonly, "--run", case="lost-dir", reject=True, count=2)
    invoke(*readonly, "--run", case="letter-pane", workspace=False, count=3)
    invoke(*readonly, "--run", case="other-workspace", workspace=False, reject=True, count=1)
    for caller in ("", "w3:p6:extra", "wA:pH"):
        invoke(*readonly, "--run", caller=caller, reject=True)
    # No prompt on startup failure, no retry or fallback after uncertain delivery.
    for case in ("malformed", "bad-pane", "bad-suffix", "current", "other-workspace",
                 "wrong-metadata", "occupied", "wrong-dir"):
        invoke(*claude, "--run", case=case, reject=True, count=1)
    for case in ("start-blocked", "unready", "other-agent", "other-name", "moved",
                 "missing-terminal", "new-terminal", "changed-dir", "moved-workspace"):
        invoke(*claude, "--run", case=case, reject=True, count=2)
    for case in ("timeout", "bad-json", "blocked", "working", "unknown", "replaced"):
        invoke(*claude, "--run", case=case, reject=True, count=3)
    assert not (work / "unexpected").exists()
PY
