#!/usr/bin/env bash
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
python3 -B - "$REPO_ROOT" <<'PY'
import contextlib
import errno
import io
import os
from pathlib import Path
import signal
import sys
import tempfile
from unittest.mock import patch

repo = Path(sys.argv[1])
sys.path.insert(0, str(repo / "tooling/scripts"))
from install_files import FilePlan, InstallError, StagedFile, publish_files
from install_merge import hook_present, merge_hook


def expect_failure(plan):
    try:
        publish_files(plan.root, plan.sources, plan.edits)
    except (OSError, InstallError):
        return
    raise AssertionError("unsafe edit succeeded")


with tempfile.TemporaryDirectory(prefix="dotagents-files.") as tmp:
    base = Path(tmp).resolve()
    root = base / "home"
    root.mkdir()
    sources = {".claude/settings.json": repo / "agents/adapters/claude/hooks.example.json",
               ".codex/hooks.json": repo / "agents/adapters/codex/hooks.json"}
    original = b'{"user":true}\n'
    plan = FilePlan(root, sources, {"files": {}})
    for name, source in sources.items():
        path = root / name
        path.parent.mkdir()
        path.write_bytes(original)
        path.chmod(0o640)
        plan.add(name, "hook", original, merge_hook(original, source.read_bytes()))

    def pristine():
        for name in sources:
            path = root / name
            assert path.read_bytes() == original and path.stat().st_mode & 0o777 == 0o640
        assert not list(root.rglob(".dotagents-edit.*"))
        assert not list(root.rglob("*.dotagents-backup.*"))

    print("scenario: a filesystem without hard links cannot claim originals")
    with patch("install_files.os.link", side_effect=OSError(errno.ENOTSUP, "unavailable")):
        expect_failure(plan)
    pristine()

    print("scenario: a failure or interruption after publication recovers all files")
    real_publish = StagedFile.publish
    for failure in (None, signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
        def stop(stage):
            real_publish(stage)
            if stage.name == "hooks.json":
                if failure:
                    os.kill(os.getpid(), failure)
                raise OSError("interrupted")
        with patch.object(StagedFile, "publish", stop):
            expect_failure(plan)
        pristine()

    print("scenario: a failed restore retains its original and other files roll back")
    real_link = StagedFile.link
    def no_recovery(stage, src, dest):
        if dest == "hooks.json":
            raise OSError("no space")
        real_link(stage, src, dest)
    errors = io.StringIO()
    with patch.object(StagedFile, "link", no_recovery), contextlib.redirect_stderr(errors):
        expect_failure(plan)
    saved, = root.rglob(".dotagents-edit.*/original")
    assert saved.read_bytes() == original and saved.stat().st_nlink == 1
    assert str(saved.parent) in errors.getvalue()
    assert (root / ".claude/settings.json").read_bytes() == original

    def restored_files(case):
        home = base / case
        choices = {"files": {}}
        install = FilePlan(home, sources, choices)
        for name, source in sources.items():
            path = home / name
            path.parent.mkdir(parents=True)
            path.write_bytes(original)
            install.add(name, "hook", original, merge_hook(original, source.read_bytes()))
        publish_files(home, sources, install.edits)
        release = FilePlan(home, sources, choices)
        for name in sources:
            release.release(name)
        return release

    print("scenario: restoring an unchanged backup preserves its inode and attributes")
    release = restored_files("pristine")
    backups = {name: Path(str(release.root / name) + edit["backup"]) for name, edit in release.edits.items()}
    saved_stats = {name: path.stat() for name, path in backups.items()}
    publish_files(release.root, sources, release.edits)
    for name, info in saved_stats.items():
        path = release.root / name
        assert os.path.samestat(path.stat(), info) and path.stat().st_nlink == 1
        assert path.read_bytes() == original and not backups[name].exists()
    assert not list(release.root.rglob(".dotagents-edit.*"))

    print("scenario: writes through a held descriptor or a published target survive rollback")
    changed = b'{"later":true}\n'
    first, second = sources
    real_finish = StagedFile.finish
    for writer in ("old", "published", "replacement", "cleanup"):
        release = restored_files(writer)
        target, peer = release.root / first, release.root / second
        previous, peer_before = target.read_bytes(), peer.read_bytes()
        backup = Path(str(target) + release.edits[first]["backup"])
        errors = io.StringIO()
        with target.open("r+b", buffering=0) as stream, contextlib.redirect_stderr(errors):
            old_edit = previous.replace(b'"user":true', b'"user":null')
            assert old_edit != previous and len(old_edit) == len(previous)

            def write_old():
                info = os.fstat(stream.fileno())
                stream.write(old_edit)
                os.utime(stream.fileno(), ns=(info.st_atime_ns, info.st_mtime_ns))

            if writer == "cleanup":
                def late(stage, success):
                    if stage.path == target:
                        write_old()
                    real_finish(stage, success)
                with patch.object(StagedFile, "finish", late):
                    publish_files(release.root, sources, release.edits)
            else:
                def race(stage):
                    real_publish(stage)
                    if stage.path == peer:
                        if writer == "old":
                            write_old()
                        else:
                            if writer == "replacement":
                                target.unlink()
                            target.write_bytes(changed)
                with patch.object(StagedFile, "publish", race):
                    expect_failure(release)
        assert target.stat().st_nlink == peer.stat().st_nlink == 1
        if writer == "cleanup":
            assert target.read_bytes() == peer.read_bytes() == original
        else:
            assert target.read_bytes() == (old_edit if writer == "old" else changed)
            assert peer.read_bytes() == peer_before
            assert backup.read_bytes() == original and backup.stat().st_nlink == 1
        if writer == "old":
            assert not list(release.root.rglob(".dotagents-edit.*"))
        else:
            saved, = release.root.rglob(".dotagents-edit.*/original")
            assert saved.read_bytes() == (old_edit if writer == "cleanup" else previous)
            assert saved.stat().st_nlink == 1 and str(saved.parent) in errors.getvalue()

    print("scenario: a late write during initial merge survives as a single-link backup")
    path = base / "merge" / first
    path.parent.mkdir(parents=True)
    path.write_bytes(original)
    install = FilePlan(base / "merge", sources, {"files": {}})
    install.add(first, "hook", original, merge_hook(original, sources[first].read_bytes()))
    backup = Path(str(path) + install.edits[first]["backup"])
    errors = io.StringIO()
    with path.open("r+b", buffering=0) as stream, contextlib.redirect_stderr(errors):
        def late_merge(stage, success):
            stream.write(changed)
            real_finish(stage, success)
        with patch.object(StagedFile, "finish", late_merge):
            publish_files(install.root, sources, install.edits)
    assert backup.read_bytes() == changed and str(backup) in errors.getvalue()
    assert path.stat().st_nlink == backup.stat().st_nlink == 1
    assert not list(install.root.rglob(".dotagents-edit.*"))

    print("scenario: a replaced parent cannot redirect a seed")
    home = base / "new"
    directory = home / ".codex"
    directory.mkdir(parents=True)
    outside = base / "outside"
    outside.mkdir()
    target = ".codex/hooks.json"
    seed = FilePlan(home, sources, {"files": {}})
    seed.add(target, "seed", b"", sources[target].read_bytes())
    def swap(stage):
        directory.rename(home / "original")
        directory.symlink_to(outside)
        real_publish(stage)
    with patch.object(StagedFile, "publish", swap):
        expect_failure(seed)
    assert not list(outside.iterdir()) and not list((home / "original").iterdir())

    print("scenario: an updated hook example cannot claim a pre-existing registration")
    home = base / "changed"
    path = home / target
    path.parent.mkdir(parents=True)
    example = base / "example.json"
    first = sources[target].read_bytes()
    other = first.replace(b"pre-tool-use.sh", b"other-hook.sh")
    example.write_bytes(first)
    path.write_bytes(other)
    plan = FilePlan(home, {target: example}, {"files": {}})
    plan.add(target, "hook", other, merge_hook(other, first))
    publish_files(plan.root, plan.sources, plan.edits)
    example.write_bytes(other)
    path.write_bytes(path.read_bytes() + b"\n")
    release = FilePlan(home, plan.sources, {"files": plan.files})
    with contextlib.redirect_stderr(io.StringIO()):
        release.release(target)
    assert not release.edits and hook_present(path.read_bytes(), other)
PY
