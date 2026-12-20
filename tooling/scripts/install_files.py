"""Plan reversible edits to the five user-owned global files. Never log their contents."""
from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
import signal
import stat
import sys
import time
from contextlib import ExitStack
from pathlib import Path

from install_merge import (
    MergeError, merge_hook, merge_markdown,
    remove_hook, remove_markdown,
)


class InstallError(Exception):
    pass


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def stamp(path, *, directory=None) -> list[int]:
    """Do not follow a conflict symlink, including a dangling one."""
    try:
        info = os.stat(path, dir_fd=directory, follow_symlinks=False)
    except FileNotFoundError:
        return []
    return [info.st_dev, info.st_ino, info.st_mode, info.st_size, info.st_mtime_ns]


def regular(path, *, directory=None, links=1) -> bytes:
    if directory is None and (path.parent.is_symlink() or path.parent.parent.is_symlink()):
        raise InstallError(f"심볼릭 링크를 통과할 수 없습니다. {path}")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != links or info.st_uid != os.getuid():
            raise InstallError(f"단일 사용자 소유 일반 파일을 확인하세요. {path}")
        with os.fdopen(fd, "rb", closefd=False) as stream:
            return stream.read()
    finally:
        os.close(fd)


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise InstallError("중복된 설치 설정 키가 있습니다.")
    return result


def read_choices(raw: str, files: dict[str, Path]) -> dict:
    """The metadata is untrusted. Only exact fixed destinations can be edited."""
    hosts = {"claude", "codex", "gemini"}
    if not raw:
        return {"version": 1, "hosts": sorted(hosts), "hooks": ["claude", "codex"], "files": {}}
    try:
        data = json.loads(raw, object_pairs_hook=unique_object)
        if (set(data) != {"version", "hosts", "hooks", "files", "excluded"}
                or type(data["version"]) is not int or data["version"] != 1):
            raise ValueError
        for key, allowed in (("hosts", hosts), ("hooks", {"claude", "codex"})):
            items = data[key]
            if not isinstance(items, list) or items != sorted(set(items)) or not set(items) <= allowed:
                raise ValueError
        if not data["hosts"] or not set(data["hooks"]) <= set(data["hosts"]):
            raise ValueError
        excluded = data["excluded"]
        if not isinstance(excluded, list) or excluded != sorted(set(excluded)):
            raise ValueError
        for name in excluded:
            if not ((name in files and name.endswith(".md")) or
                    re.fullmatch(r"\.(agents|claude)/skills/[a-z0-9][a-z0-9-]*", name)):
                raise ValueError
        for name, entry in data["files"].items():
            keys = {"kind", "backup", "original", "installed"}
            if name.endswith(".json"):
                keys.add("template")
                if not re.fullmatch("[0-9a-f]{64}", entry["template"]):
                    raise ValueError
            if name not in files or set(entry) != keys:
                raise ValueError
            host = name.split("/")[0][1:]
            if name.endswith(".md"):
                if entry["kind"] != "markdown" or host not in data["hosts"] or name not in excluded:
                    raise ValueError
            elif entry["kind"] not in ("hook", "seed", "replace") or host not in data["hooks"]:
                raise ValueError
            if not re.fullmatch("[0-9a-f]{64}", entry["installed"]):
                raise ValueError
            if entry["kind"] in ("seed", "replace") and entry["installed"] != entry["template"]:
                raise ValueError
            if entry["kind"] == "seed":
                if entry["backup"] != "" or entry["original"] != "":
                    raise ValueError
            elif not (BACKUP.fullmatch(entry["backup"])
                      and re.fullmatch("[0-9a-f]{64}", entry["original"])):
                raise ValueError
    except (TypeError, AttributeError, ValueError, KeyError, RecursionError) as error:
        raise InstallError("대화형 설치 기록이 손상되었습니다. install.tsv.meta.tsv를 확인하세요.") from error
    return data


BACKUP = re.compile(r"\.dotagents-backup\.[0-9]{14}(\.[0-9]+)?")


def backup_path(path: Path, suffix: str) -> Path:
    return path.with_name(path.name + suffix)


def available_suffix(path: Path) -> str:
    prefix = time.strftime(".dotagents-backup.%Y%m%d%H%M%S")
    suffix = prefix
    index = 0
    while stamp(backup_path(path, suffix)):
        index += 1
        suffix = f"{prefix}.{index}"
    return suffix


def render(action: str, before: bytes, example: Path) -> bytes:
    if action == "remove-markdown":
        return remove_markdown(before)
    source = example.read_bytes()
    if action == "markdown":
        return merge_markdown(before, source)
    if action == "hook":
        return merge_hook(before, source)
    if action == "remove-hook":
        return remove_hook(before, source)
    if action in ("seed", "replace"):
        return source
    raise InstallError("잘못된 설정 작업입니다.")


class FilePlan:
    def __init__(self, root: Path, sources: dict[str, Path], choices: dict):
        self.root = root
        self.sources = sources
        self.files = choices["files"]
        self.edits = {}

    def add(self, name: str, kind: str, before: bytes, after: bytes, *, expected=None):
        path = self.root / name
        new = name not in self.files
        if not new:
            # A refresh cannot convert personal changes into installer-owned text.
            if kind != "markdown":
                raise InstallError(f"이미 등록된 설정입니다. {path}")
            if self.files[name]["installed"] == digest(before):
                self.files[name]["installed"] = digest(after)
        else:
            self.files[name] = {
                "kind": kind,
                "backup": "" if kind == "seed" else available_suffix(path),
                "original": "" if kind == "seed" else digest(before),
                "installed": digest(after),
            }
            if kind != "markdown":
                self.files[name]["template"] = digest(self.sources[name].read_bytes())
        if before != after:
            save = self.files[name]["backup"] if new else ""
            self.edit(name, kind, before, after, save, expected=expected)

    def edit(self, name: str, action: str, before: bytes, after: bytes, suffix: str, *, expected=None):
        current = stamp(self.root / name)
        if ((action == "seed") != (not current)
                or expected is not None and expected != current):
            raise InstallError(f"선택 후 대상이 변경되었습니다. ~/{name}")
        self.edits[name] = dict(action=action, stamp=current,
                                before=digest(before), after=digest(after), backup=suffix)

    def release(self, name: str):
        """Restore a pristine original or subtract just the part we inserted."""
        item = self.files.pop(name)
        path = self.root / name
        suffix = item["backup"]
        backup = backup_path(path, suffix) if suffix else None
        if path.parent.is_symlink() or self.root.is_symlink():
            raise InstallError(f"설정 경로의 상위 링크를 확인하세요. {path}")
        current = stamp(path)
        if current and stat.S_ISREG(current[2]):
            data = regular(path)
            if backup and digest(data) == item["original"] and not stamp(backup):
                return  # The last removal restored it before record cleanup stopped.
            if backup and digest(data) == item["installed"]:
                original = regular(backup)
                if digest(original) != item["original"]:
                    raise InstallError(f"기존 백업이 변경되었습니다. {backup}")
                if item["kind"] != "markdown" or remove_markdown(data) == original:
                    self.edit(name, "restore", data, original, suffix, expected=current)
                    return
            try:
                if name.endswith(".md"):
                    action, after = "remove-markdown", remove_markdown(data)
                else:
                    example = self.sources[name].read_bytes()
                    if digest(example) != item["template"]:
                        raise MergeError("hook example changed")
                    action, after = "remove-hook", remove_hook(data, example)
            except MergeError:
                pass
            else:
                self.edit(name, action, data, after, "", expected=current)
                if backup:
                    print(f"개인 변경 유지, 이전 백업 보관  {backup}", file=sys.stderr)
                return
        print(f"수정되었거나 사라진 파일 보존  {path}", file=sys.stderr)
        if backup:
            print(f"이전 백업 보관  {backup}", file=sys.stderr)


def open_dir(stack, name, *, directory=None):
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
    stack.callback(os.close, fd)
    return fd


class StagedFile:
    """Pin both directories. Never discard an unconfirmed recovery copy."""

    def __init__(self, stack, home, path, edit):
        self.path = path
        self.edit = edit
        self.name = path.name
        self.backup = self.name + edit["backup"] if edit["backup"] else None
        self.restore = edit["action"] == "restore"
        self.output = "restored" if self.restore else "next"
        self.parent = open_dir(stack, path.parent.name, directory=home)
        self.stage_name = ".dotagents-edit." + secrets.token_hex(8)
        os.mkdir(self.stage_name, 0o700, dir_fd=self.parent)
        self.stage = open_dir(stack, self.stage_name, directory=self.parent)
        self.new_stamp = None

    def check_parent(self):
        if (self.path.parent.parent.is_symlink()
                or not os.path.samestat(self.path.parent.lstat(), os.fstat(self.parent))):
            raise InstallError(f"설정 디렉터리가 바뀌었습니다. {self.path.parent}")

    def prepare(self, source):
        self.check_parent()
        edit, action = self.edit, self.edit["action"]
        current = stamp(self.name, directory=self.parent)
        if current != edit["stamp"] or (not current) != (action == "seed"):
            raise InstallError(f"선택 후 대상이 변경되었습니다. {self.path}")
        before = regular(self.name, directory=self.parent) if current else b""
        mode = current[2] & 0o777 if current else 0o600
        if self.restore:
            # Publish the actual backup inode, including its ACL and attributes.
            # Keep a separate copy in next in case a writer edits it in place.
            os.link(self.backup, self.output, src_dir_fd=self.parent, dst_dir_fd=self.stage,
                    follow_symlinks=False)
            after = regular(self.output, directory=self.stage, links=2)
            mode = stamp(self.output, directory=self.stage)[2] & 0o777
        else:
            after = render(action, before, source)
        if digest(before) != edit["before"] or digest(after) != edit["after"]:
            raise InstallError(f"선택 후 내용이 변경되었습니다. {self.path}")
        with os.fdopen(os.open("next", os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                               0o600, dir_fd=self.stage), "wb") as stream:
            stream.write(after)
            os.fchmod(stream.fileno(), mode)
        # Check support for exclusive hard-link publication before claiming any original.
        os.link("next", "probe", src_dir_fd=self.stage, dst_dir_fd=self.stage)
        os.unlink("probe", dir_fd=self.stage)
        self.new_stamp = stamp(self.output, directory=self.stage)

    def link(self, source, dest):
        os.link(source, dest, src_dir_fd=self.stage, dst_dir_fd=self.parent, follow_symlinks=False)

    def original_intact(self):
        if not self.edit["stamp"]:
            return True
        linked = bool(self.backup and not self.restore)
        return (stamp("original", directory=self.stage) == self.edit["stamp"]
                and (not linked or stamp(self.backup, directory=self.parent) == self.edit["stamp"])
                and digest(regular("original", directory=self.stage, links=1 + linked)) == self.edit["before"])

    def output_intact(self):
        return (self.new_stamp and stamp(self.name, directory=self.parent) == self.new_stamp
                and (not self.restore or stamp(self.backup, directory=self.parent) == self.new_stamp)
                and digest(regular(self.output, directory=self.stage, links=2 + self.restore)) == self.edit["after"])

    def publish(self):
        self.check_parent()
        if self.edit["stamp"]:
            os.rename(self.name, "original", src_dir_fd=self.parent, dst_dir_fd=self.stage)
            if (stamp("original", directory=self.stage) != self.edit["stamp"]
                    or digest(regular("original", directory=self.stage)) != self.edit["before"]):
                raise InstallError(f"설정이 변경되었습니다. {self.path}")
            if self.backup and not self.restore:
                self.link("original", self.backup)
        self.link(self.output, self.name)

    def verify(self):
        self.check_parent()
        if not self.original_intact() or not self.output_intact():
            raise InstallError(f"게시 중 설정이 변경되었습니다. {self.path}")

    def backed_up(self):
        return (self.backup and not self.restore
                and stamp(self.backup, directory=self.parent)[:2] == self.edit["stamp"][:2]
                and stamp("original", directory=self.stage)[:2] == self.edit["stamp"][:2])

    def undo(self):
        if stamp("original", directory=self.stage):
            if self.backed_up():
                os.unlink(self.backup, dir_fd=self.parent)
            # Never overwrite a concurrently created target, even on rollback.
            self.link("original", self.name)

    def detach_restore(self, success):
        if (self.new_stamp
                and stamp(self.name, directory=self.parent)[:2] == self.new_stamp[:2]
                and stamp(self.backup, directory=self.parent)[:2] == self.new_stamp[:2]):
            # A concurrent edit to the restored inode belongs at the target.
            # Detach the backup so the host file stays singly linked.
            keep_copy = not success or not self.output_intact()
            os.unlink(self.backup, dir_fd=self.parent)
            if keep_copy:
                self.link("next", self.backup)
        if stamp("next", directory=self.stage):
            os.unlink("next", dir_fd=self.stage)

    def finish(self, success):
        try:
            try:
                if not success and self.output_intact():
                    os.unlink(self.name, dir_fd=self.parent)
                if self.restore:
                    self.detach_restore(success)
                if not success:
                    self.undo()
                elif not self.original_intact():
                    if not self.backed_up():
                        raise InstallError("원본이 변경되었습니다.")
                    print(f"변경된 원본 백업 보관  {self.path.parent / self.backup}", file=sys.stderr)
                if stamp("original", directory=self.stage):
                    os.unlink("original", dir_fd=self.stage)
            finally:
                # Even if the destination is occupied, release staging aliases.
                for name in ("probe", self.output):
                    if stamp(name, directory=self.stage):
                        os.unlink(name, dir_fd=self.stage)
            os.rmdir(self.stage_name, dir_fd=self.parent)
        except (InstallError, OSError):
            # Continue undoing the other files. A failed rollback may leave the
            # only surviving original here, so never recursively delete stages.
            print(f"복구 파일 확인 필요  {self.path.parent / self.stage_name}", file=sys.stderr)


def publish_files(root: Path, sources: dict[str, Path], edits: dict):
    """Prepare everything first, then publish under the installer's lock."""
    def interrupted(signum, frame):
        raise InstallError(f"설정 적용 중 신호를 받았습니다 ({signum}).")

    signals = (signal.SIGHUP, signal.SIGINT, signal.SIGTERM)
    previous = {sig: signal.signal(sig, interrupted) for sig in signals}
    stages = []
    success = False
    with ExitStack() as stack:
        try:
            home = open_dir(stack, root)
            for name, edit in edits.items():
                if name not in sources or (edit["backup"] and not BACKUP.fullmatch(edit["backup"])):
                    raise InstallError("허용되지 않은 설정 경로입니다.")
                path = root / name
                # A user can keep an entry point and still opt into a new hook.
                if edit["action"] == "seed":
                    try:
                        os.mkdir(path.parent.name, 0o700, dir_fd=home)
                    except FileExistsError:
                        pass
                stage = StagedFile(stack, home, path, edit)
                stages.append(stage)
                stage.prepare(sources[name])
            for stage in stages:
                stage.publish()
            # A host may still hold a writable descriptor to a renamed original.
            for stage in stages:
                stage.verify()
            for sig in signals:
                signal.signal(sig, signal.SIG_IGN)
            success = True
        finally:
            for sig in signals:
                signal.signal(sig, signal.SIG_IGN)
            for stage in reversed(stages):
                stage.finish(success)
            for sig, handler in previous.items():
                signal.signal(sig, handler)
