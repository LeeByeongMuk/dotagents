"""Exercise make targets with actual terminal I/O and isolated global homes."""
import errno
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


class Fixture:
    def __init__(self, repo, name):
        self.repo = repo
        self.base = repo.parent / name
        self.home = self.base / "test home"
        self.home.mkdir(parents=True)
        self.state = self.base / "state"
        self.ledger = self.state / "dotagents/install.tsv"
        self.metadata = self.ledger.with_suffix(".tsv.meta.tsv")
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith(("DOTAGENTS_", "CLAUDE_", "MAKE", "GIT_", "MFLAGS"))}
        self.env.update(DOTAGENTS_HOME=str(self.home), XDG_STATE_HOME=str(self.state),
                        HOME=str(self.base), PYTHONDONTWRITEBYTECODE="1", PYTHONUTF8="1")

    def run(self, *args, fail=False):
        result = subprocess.run(args, cwd=self.repo, env=self.env, input="", text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40)
        assert bool(result.returncode) == fail, (args, result.stdout)
        return result.stdout

    def terminal(self, *steps, target="install", fail=False):
        """Wait for the named prompt before replying or simulating a concurrent writer."""
        master, slave = pty.openpty()
        proc = subprocess.Popen(["make", target], cwd=self.repo, env=self.env, stdin=slave,
                                stdout=slave, stderr=slave, start_new_session=True)
        os.close(slave)
        output = b""
        offset = 0
        pending = list(steps)
        deadline = time.monotonic() + 40
        try:
            while True:
                if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
                    raise AssertionError(("terminal timeout", pending, output.decode()))
                try:
                    chunk = os.read(master, 65536)
                except OSError as error:
                    if error.errno != errno.EIO:
                        raise
                    break
                if not chunk:
                    break
                output += chunk
                while pending and pending[0][0].encode() in output[offset:]:
                    prompt, action = pending.pop(0)
                    offset = output.index(prompt.encode(), offset) + len(prompt.encode())
                    if callable(action):
                        action = action()
                    os.write(master, action if isinstance(action, bytes) else (action + "\n").encode())
            transcript = output.decode()
            assert bool(proc.wait(timeout=5)) == fail, transcript
            assert not pending, (pending, transcript)
            assert "Traceback" not in transcript, transcript
            return transcript
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()
            os.close(master)

    def choices(self):
        return json.loads(next(row.split("\t", 1)[1] for row in self.metadata.read_text().splitlines()
                               if row.startswith("choices\t")))

    def clean(self):
        assert not any(self.base.rglob("*.transaction.*"))
        assert not any(self.base.rglob("install.tsv.lock"))
        assert not any(self.home.rglob(".dotagents-edit.*"))
        assert not any(self.home.rglob(".dotagents-remove.*"))


DEFAULT = ("설치 방식", "1")
APPLY = ("적용 전 확인", "1")
CLAUDE = ".claude/settings.json"
CODEX = ".codex/hooks.json"
DOC = ".codex/AGENTS.md"


def basic(repo):
    f = Fixture(repo, "basic")
    assert "interactive terminal" in f.run("make", "configure", fail=True)
    assert "Dry run" in f.run("make", "install-dry")
    assert not f.state.exists()
    assert "취소" in f.terminal(DEFAULT, ("적용 전 확인", "q"))
    assert "중단" in f.terminal(("선택 [1]", b"\x04"), fail=True)
    assert not f.state.exists() and not list(f.home.iterdir())
    output = f.terminal(("설치 방식", "invalid"), ("목록에서", ""), ("적용 전 확인", "d"),
                        ("선택 >", "1"))
    assert "설치 진단을 통과" in output and "~/.agents/rules" in output
    assert (f.home / DOC).is_symlink()
    assert f.choices()["hooks"] == ["claude", "codex"]
    assert "최신 상태" in f.terminal()
    assert "doctor checks passed" in f.run("make", "doctor")
    duplicate = json.loads((f.home / CODEX).read_bytes())
    duplicate["hooks"]["PreToolUse"] *= 2
    (f.home / CODEX).write_text(json.dumps(duplicate))
    assert "invalid: Codex" in f.run("make", "doctor", fail=True)
    (f.home / CODEX).unlink()
    assert "missing: Codex" in f.run("make", "doctor", fail=True)
    f.run("make", "install")
    assert (f.home / CODEX).is_file()
    f.terminal(("사용할 에이전트", "2"), ("기본 스킬", "2,3"), ("훅 등록", "0"),
               ("별도 확인할 항목", "0"), APPLY, target="configure")
    assert len(list((f.home / ".agents/skills").iterdir())) == 2
    assert not list((f.home / ".claude/skills").iterdir())
    assert f.choices()["hosts"] == ["codex"] and not f.choices()["hooks"]
    assert not json.loads((f.home / CODEX).read_bytes())["hooks"]["PreToolUse"]
    assert "excluded: Codex required" in f.run("make", "doctor")
    assert "cannot include" in f.run("./tooling/scripts/install.sh", "--global", "--include",
                                     ".gemini/GEMINI.md", fail=True)
    assert "최신 상태" in f.terminal()
    f.run("make", "uninstall")
    assert not f.ledger.exists() and not (f.home / DOC).exists()
    f.clean()


def conflicts(repo):
    f = Fixture(repo, "mixed conflicts")
    personal = b"Personal instructions\r\n"
    document = write(f.home / DOC, personal)
    keep = write(f.home / ".claude/CLAUDE.md", b"mine")
    skill = write(f.home / ".agents/skills/usage-guide/SKILL.md", b"foreign")
    old = write(f.home / CLAUDE, b'{"local":"user-value","number":1.2300000000000000001}\n')
    other = write(f.home / CODEX, b'{ "other": true }\n')
    original, replaced = old.read_bytes(), other.read_bytes()
    preview = f.run("make", "install-dry")
    assert "conflict" in preview and "Review hook registration" in preview
    assert "user-value" not in preview
    assert "Conflicts detected" in f.run("make", "install", fail=True)
    steps = [DEFAULT, ("충돌  ~/.claude/CLAUDE.md", "1"), ("충돌  ~/" + DOC, "3"),
             ("충돌  ~/.agents/skills/usage-guide", "2"), ("훅 확인  ~/" + CLAUDE, "d"),
             ("선택 >", "1"), ("훅 확인  ~/" + CODEX, "3")]
    assert "취소" in f.terminal(*steps, ("적용 전 확인", "q"))
    assert not f.state.exists() and old.read_bytes() == original and skill.read_bytes() == b"foreign"
    output = f.terminal(*steps, APPLY)
    assert "user-value" not in output and "user-value" not in f.metadata.read_text()
    assert "훅 병합" in output and "전체 설정 교체" in output and "지침 병합" in output
    assert keep.read_bytes() == b"mine" and skill.parent.is_symlink()
    assert list((f.home / ".agents").glob(".dotagents-skill-backup.usage-guide.*"))
    assert b"1.2300000000000000001" in old.read_bytes()
    assert json.loads(old.read_bytes())["local"] == "user-value"
    assert "other" not in json.loads(other.read_bytes())
    assert document.read_bytes().startswith(personal) and not document.is_symlink()
    assert "최신 상태" in f.terminal()
    assert len(json.loads(old.read_bytes())["hooks"]["PreToolUse"]) == 1
    assert document.read_bytes().count(b"dotagents:begin") == 1
    assert "merged host entry point" in f.run("make", "doctor")
    # A missing or truncated exclusion record must fail closed, even with --force.
    exclusions = f.ledger.with_suffix(".tsv.excluded.tsv")
    saved = exclusions.read_bytes()
    exclusions.unlink()
    for truncated in (False, True):
        if truncated:
            exclusions.write_bytes((str(document) + "\n").encode())
        assert "제외 기록" in f.run("./tooling/scripts/install.sh", "--global", "--force", fail=True)
        f.run("make", "doctor", fail=True)
        f.run("make", "uninstall", fail=True)
        assert not keep.is_symlink() and keep.read_bytes() == b"mine"
    exclusions.write_bytes(saved)
    assert "restore" in f.run("./tooling/scripts/uninstall.sh", "--global", "--dry-run")
    assert document.read_bytes() != personal
    f.run("make", "uninstall")
    assert keep.read_bytes() == b"mine" and skill.read_bytes() == b"foreign"
    assert document.read_bytes() == personal and old.read_bytes() == original
    assert other.read_bytes() == replaced and not list(f.home.rglob("*.dotagents-backup.*"))
    f.clean()


def refreshed(repo):
    f = Fixture(repo, "refresh")
    document = write(f.home / DOC, b"original\n")
    settings = write(f.home / CODEX, b'{"custom":1}')
    replaced = write(f.home / CLAUDE, b'{"original":true}')
    f.terminal(DEFAULT, ("충돌  ~/" + DOC, "3"), ("훅 확인  ~/" + CLAUDE, "3"),
               ("훅 확인  ~/" + CODEX, "1"), APPLY)
    original_backup = replaced.with_name(replaced.name + f.choices()["files"][CLAUDE]["backup"])
    replaced.write_text(json.dumps(dict(json.loads(replaced.read_bytes()), later=True)))
    document.write_bytes(b"user-added\n" + document.read_bytes() + b"trailing\n")
    settings.write_bytes(settings.read_bytes().replace(b'"custom":1', b'"custom":2'))
    source = repo / "dist/codex/AGENTS.md"
    original = source.read_bytes()
    try:
        source.write_bytes(original + b"updated instructions\n")
        assert "관리 영역" in f.run("make", "doctor", fail=True)
        before = document.read_bytes()
        f.run("make", "install-dry")
        assert document.read_bytes() == before
        f.terminal(APPLY)
        assert b"updated instructions" in document.read_bytes()
        assert "최신 상태" in f.terminal()
        f.run("make", "uninstall")
        assert document.read_bytes() == b"user-added\noriginal\ntrailing\n"
        data = json.loads(settings.read_bytes())
        assert data["custom"] == 2 and data["hooks"]["PreToolUse"] == []
        assert json.loads(replaced.read_bytes()) == {"later": True, "hooks": {"PreToolUse": []}}
        assert original_backup.read_bytes() == b'{"original":true}'
        f.clean()
    finally:
        source.write_bytes(original)


def custom(repo):
    f = Fixture(repo, "custom")
    f.terminal(DEFAULT, ("적용 전 확인", "2"), ("사용할 에이전트", "3"),
               ("기본 스킬", "0"), ("별도 확인할 항목", "0"), APPLY)
    assert (f.home / ".gemini/GEMINI.md").is_symlink()
    assert not (f.home / ".claude").exists() and not (f.home / ".codex").exists()
    assert not (f.home / ".agents/skills").exists()
    assert "최신 상태" in f.terminal()
    f.run("make", "doctor")
    f.run("make", "uninstall")
    f.clean()


def invalid_and_kept(repo):
    f = Fixture(repo, "keep")
    broken = write(f.home / CLAUDE, b'{"private-value":invalid}')
    kept = write(f.home / CODEX, b'{"local":2}')
    output = f.terminal(DEFAULT, ("훅 확인  ~/" + CLAUDE, "1"), ("훅 확인  ~/" + CODEX, "2"), APPLY)
    assert "private-value" not in output and f.choices()["hooks"] == []
    assert "최신 상태" in f.terminal()
    assert "excluded: Claude" in f.run("make", "doctor")
    assert broken.read_bytes() == b'{"private-value":invalid}' and kept.read_bytes() == b'{"local":2}'
    # Missing choices must not be mistaken for a metadata v1 installation.
    good = f.metadata.read_bytes()
    for damaged in (good.split(b"choices\t")[0], good.replace(b'"version":1', b'"version":true'),
                    good.replace(b'"files":{}', b'"files":{"../escape":{}}')):
        f.metadata.write_bytes(damaged)
        f.run("make", "doctor", fail=True)
        f.run("make", "install", fail=True)
        f.run("make", "uninstall", fail=True)
        assert (f.home / DOC).is_symlink()
    f.metadata.write_bytes(good)
    f.run("make", "uninstall")
    f.clean()
    f = Fixture(repo, "symlink")
    outside = write(f.base / "outside", b"untouched")
    target = f.home / CODEX
    target.parent.mkdir()
    target.symlink_to(outside)
    assert "일반 파일" in f.terminal(DEFAULT, fail=True)
    assert not f.ledger.exists() and outside.read_bytes() == b"untouched"


def drift_and_removal(repo):
    f = Fixture(repo, "drift")
    document = write(f.home / DOC, b"original\n")
    f.terminal(DEFAULT, ("충돌  ~/" + DOC, "3"), APPLY)
    changed = document.read_bytes().replace(b"dotagents:end", b"modified:end")
    document.write_bytes(changed)
    f.run("make", "doctor", fail=True)
    f.run("make", "install", fail=True)
    assert "취소" in f.terminal(("병합 영역이 변경", "q"))
    f.terminal(("병합 영역이 변경", "1"), APPLY)
    assert document.read_bytes() == changed and DOC not in f.choices()["files"]
    # A modified, unrelated link must not strand an installed hook registration.
    gemini = f.home / ".gemini/GEMINI.md"
    gemini.unlink()
    gemini.write_bytes(b"mine")
    f.run("make", "uninstall")
    assert f.ledger.exists() and not f.choices()["files"]
    assert document.read_bytes() == changed and gemini.read_bytes() == b"mine"
    for name in (CODEX, CLAUDE):
        assert not json.loads((f.home / name).read_bytes())["hooks"]["PreToolUse"]
    f.clean()


def concurrent(repo):
    f = Fixture(repo, "changes during review")
    document = write(f.home / DOC, b"first")

    def update():
        document.write_bytes(b"second")
        return "1"

    def seed_race():
        write(f.home / CODEX, b'{"createdByHost":true}')
        return "1"

    f.terminal(DEFAULT, ("충돌  ~/" + DOC, "2"), ("적용 전 확인", update), fail=True)
    assert not f.ledger.exists() and document.read_bytes() == b"second"
    output = f.terminal(DEFAULT, ("충돌  ~/" + DOC, "3"), ("적용 전 확인", seed_race), fail=True)
    assert "rolling back" in output
    assert not f.ledger.exists() and not f.metadata.exists() and not list(f.home.rglob("*.dotagents-backup.*"))
    assert not (f.home / CLAUDE).exists() and document.read_bytes() == b"second"
    assert (f.home / CODEX).read_bytes() == b'{"createdByHost":true}'
    assert not any(p.is_symlink() for p in f.home.rglob("*"))
    f.clean()


def upgrade_and_legacy(repo):
    f = Fixture(repo, "upgrade")
    settings = write(f.home / CLAUDE, b'{"preferred":true}')
    f.run("make", "install")
    assert b"choices\t" not in f.metadata.read_bytes()
    output = f.terminal(("훅 확인  ~/" + CLAUDE, "1"), APPLY)
    assert "버전 2" in output
    assert f.choices()["files"][CLAUDE]["kind"] == "hook"
    assert CODEX not in f.choices()["files"]
    f.run("make", "uninstall")
    assert settings.read_bytes() == b'{"preferred":true}'
    assert json.loads((f.home / CODEX).read_bytes())["hooks"]["PreToolUse"]
    f.clean()
    f = Fixture(repo, "legacy")
    link = f.home / ".agents"
    link.symlink_to(repo / "agents")
    write(f.ledger, f"{link}\t{repo}/agents\t-\n".encode())
    output = f.terminal(fail=True)
    assert "make uninstall" in output and "Would remove managed link" in output
    assert link.is_symlink() and f.ledger.is_file()
    f.clean()


def saved_paths_and_extras(repo):
    f = Fixture(repo, "per-path exclusions")
    rel = ".agents/skills/usage-guide"
    f.run("./tooling/scripts/install.sh", "--global", "--exclude", rel, "--exclude", DOC)
    common = [("사용할 에이전트", ""), ("기본 스킬", "")]
    f.terminal(*common, ("이전에 유지한 경로", ""), ("훅 등록", ""),
               ("별도 확인할 항목", "0"), APPLY, target="configure")
    assert not (f.home / rel).exists() and not (f.home / DOC).exists()
    assert (f.home / ".claude/skills/usage-guide").is_symlink()
    assert "최신 상태" in f.terminal()
    if sys.version_info >= (3, 11):
        optional = [("별도 확인할 항목", "a"), APPLY, ("포함?", "q"), ("호스트 번호", "0")]
    else:
        optional = [("별도 확인할 항목", "0"), APPLY]
    f.terminal(*common, ("이전에 유지한 경로", "a"), ("훅 등록", ""), *optional, target="configure")
    assert (f.home / rel).is_symlink() and (f.home / DOC).is_symlink()
    assert not (f.state / "dotagents/mcp-servers.json").exists()
    assert not (f.state / "dotagents/external-skills").exists()
    f.run("make", "uninstall")
    f.clean()


def link_race(repo):
    for operation in ("exclude", "uninstall"):
        f = Fixture(repo, "replaced before " + operation)
        f.terminal(DEFAULT, APPLY)
        wrapper = write(f.base / "bin/mv", b"""#!/usr/bin/env bash
set -eu
if [[ "$1" == "$SWAP" && -L "$1" ]]; then
  unlink "$1"
  printf 'concurrent' > "$1"
fi
exec "$REAL_MV" "$@"
""")
        wrapper.chmod(0o755)
        target = f.home / DOC
        f.env.update(SWAP=str(target), REAL_MV=shutil.which("mv"),
                     PATH=str(wrapper.parent) + os.pathsep + f.env["PATH"])
        if operation == "exclude":
            f.run("./tooling/scripts/install.sh", "--global", "--exclude", DOC, fail=True)
        else:
            f.run("make", "uninstall", fail=True)
        assert target.read_bytes() == b"concurrent"
        assert str(target) in f.ledger.read_text()
        f.clean()


def backup_race(repo):
    f = Fixture(repo, "occupied backup")
    target = write(f.home / DOC, b"my file")
    wrapper = write(f.base / "bin/python3", b"""#!/usr/bin/env bash
set -eu
if [[ "${3:-}" == move && "${6:-}" == "$SWAP" ]]; then
  case "$KIND" in
    file) printf 'other' > "$7" ;;
    directory) mkdir "$7" ;;
    dangling) ln -s nowhere "$7" ;;
  esac
  printf '%s' "$7" > "$RACE_PATH"
fi
exec "$REAL_PYTHON" "$@"
""")
    wrapper.chmod(0o755)
    race_path = f.base / "race"
    f.env.update(SWAP=str(target), REAL_PYTHON=sys.executable, RACE_PATH=str(race_path),
                 PATH=str(wrapper.parent) + os.pathsep + f.env["PATH"])
    replace = [DEFAULT, ("충돌  ~/" + DOC, "2"), APPLY]
    for kind in ("file", "directory", "dangling"):
        f.env["KIND"] = kind
        f.terminal(*replace, fail=True)
        occupied = Path(race_path.read_text())
        assert target.read_bytes() == b"my file" and not f.ledger.exists()
        if kind == "file":
            assert occupied.read_bytes() == b"other"
        elif kind == "directory":
            assert occupied.is_dir() and not list(occupied.iterdir())
        else:
            assert os.readlink(occupied) == "nowhere"
        f.clean()

    f.env["SWAP"] = ""
    f.terminal(*replace)
    row, = [r for r in f.ledger.read_text().splitlines() if r.startswith(str(target) + "\t")]
    backup = Path(row.split("\t")[2])
    f.env.update(SWAP=str(backup), KIND="file")
    f.run("make", "uninstall", fail=True)
    assert target.read_bytes() == b"other" and backup.read_bytes() == b"my file"
    assert "restore-pending-v1" in f.ledger.read_text()
    target.unlink()
    f.env["SWAP"] = ""
    f.run("make", "uninstall")
    assert target.read_bytes() == b"my file" and not backup.exists()
    f.clean()


def main():
    source = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="dotagents-menu.") as tmp:
        repo = Path(tmp).resolve() / "source with spaces"
        for name in ("agents", "dist", "tooling/scripts"):
            shutil.copytree(source / name, repo / name, symlinks=True)
        shutil.copy2(source / "Makefile", repo)
        for test in (basic, custom, conflicts, refreshed, invalid_and_kept, drift_and_removal,
                     concurrent, upgrade_and_legacy, saved_paths_and_extras, link_race, backup_race):
            print("scenario:", test.__name__, flush=True)
            test(repo)


if __name__ == "__main__":
    main()
