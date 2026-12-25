"""Collect commit evidence for explicitly selected local refs. Never fetch or write."""
import argparse
from datetime import datetime, timezone
import json
import os
import subprocess
import sys


def instant(value):
    try:
        stamp = datetime.fromisoformat(value)
        if stamp.tzinfo is not None:
            return stamp
    except ValueError:
        pass
    raise argparse.ArgumentTypeError("시차가 있는 ISO 8601 시각을 입력하세요.")


def options(root):
    # An inherited GIT_DIR or config override must not redirect this read.
    return dict(cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                env={"PATH": os.environ.get("PATH", os.defpath), "LC_ALL": "C",
                     "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
                     # Legacy info/grafts still rewrites parents when replacements are disabled.
                     "GIT_NO_REPLACE_OBJECTS": "1", "GIT_GRAFT_FILE": os.devnull,
                     "GIT_NO_LAZY_FETCH": "1",
                     "GIT_ALLOW_PROTOCOL": "", "GIT_OPTIONAL_LOCKS": "0"})


def git(root, *args):
    return subprocess.run(["git", *args], check=True, **options(root)).stdout


def resolve(root, refs):
    # Verify a full batch in one process. A single absent ref makes Git stop,
    # so retry smaller batches only on that path to retain the readable refs.
    try:
        lines = git(root, "show-ref", "--head", "--verify", "--", *refs).splitlines()
    except subprocess.CalledProcessError:
        if len(refs) == 1:
            if refs[0] != "HEAD":
                git(root, "check-ref-format", refs[0])
            return {}
        mid = len(refs) // 2
        return resolve(root, refs[:mid]) | resolve(root, refs[mid:])
    heads = {}
    for line in lines:
        sha, name = line.split(b" ", 1)
        heads[os.fsdecode(name)] = sha.decode("ascii")
    if set(heads) != set(refs):
        raise ValueError("unexpected ref")
    return heads


def commits(root, heads, start, end, shallow):
    # Children precede every parent. Carry branch membership through merges and
    # out-of-range dates too: a parent may have a later clock than its child.
    pending = {}
    for ref, sha in heads.items():
        pending.setdefault(sha, set()).add(ref)
    selected = []
    command = ["git", "rev-list", "--timestamp", "--parents", "--topo-order", *pending, "--"]
    with subprocess.Popen(command, **options(root)) as walk:
        for line in walk.stdout:
            stamp, sha, *parents = line.decode("ascii").split()
            refs = pending.pop(sha)
            for parent in parents:
                pending.setdefault(parent, set()).update(refs)
            when = datetime.fromtimestamp(int(stamp), timezone.utc)
            if start <= when < end:
                # A shallow boundary can hide all parents, including a merge.
                merge = None if shallow and not parents else len(parents) > 1
                selected.append({"sha": sha, "committedAt": when.isoformat(),
                                 "merge": merge, "refs": sorted(refs)})
        if walk.wait() or pending:
            raise ValueError("incomplete history")
    return sorted(selected, key=lambda row: (row["committedAt"], row["sha"]))


def collect(args):
    state = git(args.repo, "rev-parse", "--is-inside-work-tree", "--is-shallow-repository", "--show-prefix")
    if state not in (b"true\ntrue\n\n", b"true\nfalse\n\n"):
        raise ValueError("not a worktree root")
    shallow = state.splitlines()[1] == b"true"
    refs = list(dict.fromkeys(args.refs))
    if any(ref != "HEAD" and not ref.startswith(("refs/heads/", "refs/remotes/")) for ref in refs):
        raise ValueError("unsupported ref")
    heads = resolve(args.repo, refs)
    missing = [ref for ref in refs if ref not in heads]
    rows = commits(args.repo, heads, args.start, args.end, shallow) if heads else []
    status = "failed" if not heads else "partial" if shallow or missing else "complete"
    return {"status": status, "source": "local", "repository": os.path.realpath(args.repo),
            "checkedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "start": args.start.isoformat(), "end": args.end.isoformat(), "heads": heads,
            "unresolvedRefs": missing, "shallow": shallow,
            "refEntries": sum(len(row["refs"]) for row in rows), "uniqueCommits": len(rows),
            "commits": rows}


def main():
    parser = argparse.ArgumentParser(description="커밋 시각으로 지정한 로컬 브랜치의 변경 후보를 모읍니다.",
                                     allow_abbrev=False)
    parser.add_argument("--repo", required=True, help="검토할 작업 트리의 루트 경로")
    parser.add_argument("--start", required=True, type=instant, help="시작 시각 포함")
    parser.add_argument("--end", required=True, type=instant, help="종료 시각 제외")
    parser.add_argument("refs", nargs="+", help="HEAD 또는 refs/heads/…, refs/remotes/…")
    args = parser.parse_args()
    if args.start >= args.end:
        parser.error("종료 시각은 시작 시각보다 뒤여야 합니다.")
    try:
        result = collect(args)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, OverflowError):
        print("수집 실패. 작업 트리 루트, 전체 브랜치 ref와 로컬 Git 이력을 확인하세요.", file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False))
    return {"complete": 0, "partial": 1, "failed": 2}[result["status"]]


if __name__ == "__main__":
    sys.exit(main())
