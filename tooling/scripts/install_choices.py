"""Bridge between the Bash link transaction and opt-in interactive settings."""
from __future__ import annotations

from contextlib import ExitStack
import errno
import json
import os
from pathlib import Path
import sys

if sys.version_info < (3, 9):
    sys.exit("error: interactive install settings require Python 3.9 or later")

from install_files import FilePlan, InstallError, open_dir, publish_files, read_choices, regular, stamp
from install_menu import Cancelled, Planner
from install_merge import MergeError, has_markdown, hook_present, merge_markdown


def move_exclusive(root: Path, source: Path, target: Path):
    """Publish one exact name, even if another process creates a directory or dangling link."""
    import ctypes

    # Python's os.rename replaces files, and BSD mv -n can replace dangling
    # symlinks. Use the filesystem's exclusive rename, never check-then-move.
    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin" and hasattr(libc, "renameatx_np"):
        rename, flags = libc.renameatx_np, 4  # RENAME_EXCL (sys/stdio.h)
    elif sys.platform.startswith("linux") and hasattr(libc, "renameat2"):
        rename, flags = libc.renameat2, 1  # RENAME_NOREPLACE (linux/fs.h)
    else:
        raise InstallError("이 환경에서는 기존 경로를 보호하며 백업을 이동할 수 없습니다.")
    rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
    rename.restype = ctypes.c_int
    staged = source.parent.name.startswith("install.tsv.transaction.") and source.name.startswith("link.")
    if (root not in target.parents or ".." in target.parts or ".." in source.parts
            or (root not in source.parents and not staged)):
        raise InstallError("설치 대상 경로를 확인하세요.")
    with ExitStack() as stack:
        home = open_dir(stack, root)

        def parent_of(path):
            fd = home
            for component in path.parent.relative_to(root).parts:
                fd = open_dir(stack, component, directory=fd)
            return fd

        src = open_dir(stack, source.parent) if staged else parent_of(source)
        dst = parent_of(target)
        if rename(src, os.fsencode(source.name), dst, os.fsencode(target.name), flags) == 0:
            return
        error = ctypes.get_errno()
        # Rollback can move a staged link from a separate state filesystem.
        if error == errno.EXDEV and staged:
            os.symlink(os.readlink(source.name, dir_fd=src), target.name, dir_fd=dst)
            os.unlink(source.name, dir_fd=src)
            return
        raise OSError(error, os.strerror(error), str(target))


def check_choices(root, files, choices, exclusions):
    """Emit only fixed relative names to doctor. It still verifies every enabled hook."""
    for name, source in files.items():
        host = name.split("/")[0][1:]
        if name.endswith(".json"):
            if host not in choices["hooks"]:
                print(f"skip\t{name}")
            elif (root / name).is_file():
                # jq checks for a missing command. Also reject ambiguity that
                # would prevent the interactive editor from identifying it.
                try:
                    hook_present(regular(root / name), source.read_bytes())
                except (OSError, MergeError, InstallError):
                    print(f"invalid\t{name}")
        elif name in choices["files"]:
            target = root / name
            if str(target) not in exclusions:
                raise InstallError(f"병합한 지침과 설치 기록이 일치하지 않습니다. {target}")
            data = regular(target)
            if not has_markdown(data) or data != merge_markdown(data, source.read_bytes()):
                raise InstallError(f"관리 영역을 확인하고 make install을 실행하세요. {target}")
            print(f"merged\t{name}")
    if "claude" not in choices["hosts"]:
        print("skip\t.claude/skills")
    if not {"codex", "gemini"}.intersection(choices["hosts"]):
        print("skip\t.agents/skills")


def main():
    action, root_name, definitions, *args = sys.argv[1:]
    root = Path(root_name)
    if action == "move":
        move_exclusive(root, Path(args[0]), Path(args[1]))
        return
    fixed = {}
    for line in definitions.splitlines():
        name, source, kind, _ = line.split("|")
        fixed[name] = (Path(source), kind)
    files = {name: source for name, (source, kind) in fixed.items() if kind in ("seed", "host")}
    if action == "verify":
        relative, current = args
        plan = json.load(sys.stdin)
        if relative not in plan["replace"] or stamp(Path(current)) != plan["replace"][relative]:
            raise InstallError(f"교체를 승인한 대상이 변경되었습니다. ~/{relative}")
        return
    if action == "apply":
        edits = json.load(sys.stdin)["edits"]
        if edits:
            publish_files(root, files, edits)
        return
    if action == "extras":
        from install_extras import run_extras
        state, kinds, hosts = args
        if not run_extras(set(kinds.split()), set(hosts.split()), root, Path(state)):
            raise InstallError("기본 설치가 끝났지만 일부 부가 설정은 실패했습니다.")
        return
    raw, recorded, *args = args
    choices = read_choices(raw, files)
    exclusions = set(recorded.splitlines())
    # A lost exclusion file must never turn a remembered keep into --force.
    # Final cleanup can be retried after the last row and exclusion were removed.
    cleanup = (action in ("preview-remove", "remove") and not recorded
               and not choices["files"] and len(args[0].splitlines()) == 1)
    if raw and not cleanup and exclusions != {str(root / name) for name in choices["excluded"]}:
        raise InstallError("저장한 선택과 제외 기록이 다릅니다. install.tsv.meta.tsv의 choices와 "
                           "install.tsv.excluded.tsv를 대조해 복원하세요.")
    if action == "plan":
        mode, skills, records, kept = args
        if root.is_symlink() or not root.is_absolute():
            raise InstallError("전역 설치 홈은 절대 경로의 실제 디렉터리여야 합니다.")
        while True:
            result = Planner(root, fixed, choices, records, kept, skills, mode).plan()
            if result is not None:
                print(json.dumps(result, separators=(",", ":")))
                return
            mode = "configure"
    elif action == "check":
        check_choices(root, files, choices, exclusions)
    elif action in ("preview-remove", "remove"):
        rows = {row.partition("\t")[0] for row in args[0].splitlines()}
        if any(str(root / name) in rows for name in choices["files"]):
            raise InstallError("같은 경로가 관리 링크와 병합 파일에 중복 등록되었습니다.")
        plan = FilePlan(root, files, choices)
        for name in list(plan.files):
            plan.release(name)
        for name, edit in plan.edits.items():
            print(f"{edit['action']}  ~/{name}", file=sys.stderr)
        if action == "remove":
            if plan.edits:
                publish_files(root, files, plan.edits)
            print(json.dumps(choices, separators=(",", ":")))
    else:
        raise InstallError("지원하지 않는 설치 작업입니다.")


if __name__ == "__main__":
    try:
        main()
    except Cancelled:
        print("설치를 취소했습니다.", file=sys.stderr)
    except (EOFError, KeyboardInterrupt):
        sys.exit("입력이 중단되어 설치를 취소했습니다.")
    except (OSError, InstallError, MergeError) as error:
        sys.exit(f"error: {error}")
