#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
python3 -IB - "$SCRIPT_DIR/../../agents/skills/owned/repo-activity-review/scripts/branch_activity.py" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

script = Path(sys.argv[1]).resolve()
env = {"PATH": os.environ["PATH"], "TMPDIR": tempfile.gettempdir(),
       "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
       "GIT_AUTHOR_NAME": "fixture reviewer", "GIT_AUTHOR_EMAIL": "fixture@example.invalid",
       "GIT_COMMITTER_NAME": "fixture reviewer", "GIT_COMMITTER_EMAIL": "fixture@example.invalid"}
start, end = "2026-01-01T00:00:00+09:00", "2026-01-02T00:00:00+09:00"


def git(*args, **extra):
    return subprocess.check_output(["git", *args], cwd=repo, env={**env, **extra}).decode().strip()


def commit(stamp, *parents):
    args = [flag for parent in parents for flag in ("-p", parent)]
    return git("commit-tree", tree, *args, "-m", "private title", GIT_COMMITTER_DATE=stamp,
               GIT_AUTHOR_DATE="2001-01-01T00:00:00Z")


def inspect(*refs, code=0, root=None, since=start, until=end):
    args = [sys.executable, "-IB", script, "--repo", root or repo, "--start", since, "--end", until, *refs]
    result = subprocess.run(args, capture_output=True, text=True, env={**env, "GIT_DIR": "wrong"})
    assert result.returncode == code, result.stderr
    assert "fixture reviewer" not in result.stdout and "private title" not in result.stdout
    if code == 2 and not result.stdout:
        return
    return json.loads(result.stdout)


with tempfile.TemporaryDirectory() as tmp:
    repo = Path(tmp) / "한글 경로"
    repo.mkdir()
    git("init", "-q", "-b", "main")
    tree = git("write-tree")
    root = commit("2025-12-31T14:59:59Z")
    shared = commit("2025-12-31T15:00:00Z", root)
    # A skewed clock must not hide the newer-dated parent just inside the window.
    skew = commit("2025-12-15T00:00:00Z", shared)
    topic = commit("2026-01-01T23:59:59+09:00", shared)
    merge = commit("2026-01-01T12:00:00Z", skew, topic)
    tail = commit(end, merge)
    main, feature, stale = "refs/heads/main", "refs/remotes/origin/작업", "refs/heads/stale"
    for ref, sha in [(main, tail), (feature, topic), (stale, skew)]:
        git("update-ref", ref, sha)
    (repo / "draft").write_text("draft")
    git("add", "draft")
    (repo / "draft").write_text("additional edit")
    before = (repo / ".git/index").read_bytes()

    result = inspect("HEAD", feature, feature, stale)
    assert result["heads"] == {"HEAD": tail, feature: topic, stale: skew}
    assert result["status"] == "complete" and result["unresolvedRefs"] == []
    assert (result["refEntries"], result["uniqueCommits"]) == (6, 3)
    a, b, c = result["commits"]
    assert [r["sha"] for r in (a, b, c)] == [shared, merge, topic]
    assert a["refs"] == sorted(["HEAD", feature, stale]) and b["refs"] == ["HEAD"]
    assert b["merge"] and not c["merge"] and c["refs"] == ["HEAD", feature]
    assert inspect(stale)["commits"][0]["sha"] == shared
    assert inspect(main, since=end, until="2026-01-03T00:00:00Z")["uniqueCommits"] == 1
    assert inspect(main, since="2026-01-03T00:00:00Z", until="2026-01-04T00:00:00Z")["commits"] == []
    missing = "refs/heads/not-found"
    partial = inspect(feature, missing, code=1)
    assert partial["unresolvedRefs"] == [missing] and partial["status"] == "partial"
    assert inspect(missing, code=2)["status"] == "failed"
    for ref in ["main", "refs/heads/main~1", "HEAD..other", "--all", "refs/tags/v1"]:
        inspect(ref, code=2)
    inspect("HEAD", code=2, since="2026-01-01")
    inspect("HEAD", code=2, since=end)
    (repo / "nested").mkdir()
    inspect("HEAD", code=2, root=repo / "nested")
    # Neither a replacement ref nor a legacy graft is part of the requested history.
    git("update-ref", "refs/replace/" + merge, root)
    graft = repo / ".git/info/grafts"
    graft.parent.mkdir(exist_ok=True)
    graft.write_text(merge + "\n")
    assert inspect(main)["commits"] == [dict(row, refs=[main]) for row in result["commits"]]
    assert graft.read_text() == merge + "\n"
    (repo / ".git/shallow").write_text(merge + "\n")
    short = inspect(main, code=1)
    assert short["status"] == "partial" and short["shallow"] and short["uniqueCommits"] == 1
    assert short["commits"][0]["merge"] is None
    assert before == (repo / ".git/index").read_bytes()
    assert (repo / "draft").read_text() == "additional edit" and git("rev-parse", "HEAD") == tail
PY
