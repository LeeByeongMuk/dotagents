"""Optional, separately confirmed setup after the managed installer completes."""
import os
import re
from pathlib import Path
import subprocess
import sys


SCRIPTS = Path(__file__).resolve().parent


def _ask(prompt, choices, default):
    while True:
        answer = input(prompt).strip().lower() or default
        if answer in choices:
            return answer
        print("표시된 선택지 중 하나를 입력하세요.")


def _command(script, arguments, env, snapshot=None):
    external_preview = script == "external_skills.py" and "--apply" not in arguments
    if script == "external_skills.py":
        env = dict(env, DOTAGENTS_EXTERNAL_SKILL_REVIEW="preview" if external_preview else snapshot or "invalid")
    result = subprocess.run(
        [sys.executable, "-B", str(SCRIPTS / script), *arguments],
        env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True,
    )
    status, output, reviewed = result.returncode, result.stdout, None
    if external_preview:
        lines = output.splitlines(keepends=True)
        tokens = [line.removeprefix("review-snapshot: ").strip() for line in lines
                  if line.startswith("review-snapshot: ")]
        output = "".join(line for line in lines if not line.startswith("review-snapshot: "))
        if len(tokens) == 1 and re.fullmatch(r"[0-9a-f]{64}", tokens[0]):
            reviewed = tokens[0]
        elif status == 0:
            status = 1
            output += "외부 스킬 미리보기의 확인값을 읽지 못했습니다.\n"
    return status, output, reviewed


def _show(result):
    print(result[1], end="" if result[1].endswith("\n") else "\n")
    return result[0] == 0


def _apply(script, commands, previews, env):
    # Review again after the prompt, in case a config/registry changed while
    # the user was deciding. The CLI still performs its own guarded apply.
    for arguments, preview in zip(commands, previews):
        current = _command(script, arguments, env)
        if current != preview:
            _show(current)
            print("미리보기가 바뀌었습니다. 다시 실행해 확인하세요.")
            return False
    for index, arguments in enumerate(commands):
        # Fetching an earlier skill can take time. Recheck later selections
        # before each independent apply as well.
        if index:
            current = _command(script, arguments, env)
            if current != previews[index]:
                _show(current)
                print("미리보기가 바뀌었습니다. 다시 실행해 확인하세요.")
                return False
        try:
            result = _command(script, [*arguments, "--apply"], env, previews[index][2])
        except KeyboardInterrupt:
            print("부가 기능 적용이 중단되었습니다. 반영된 항목을 전용 도구로 확인하세요.")
            return False
        if not _show(result):
            print("부가 기능 적용 실패. 반영된 항목을 전용 도구로 확인하세요.")
            return False
    return True


def _mcp(hosts, root, state, env):
    from mcp_servers import ROOT, declared, definition, host_config, host_servers, load_state, selection_snapshot

    if "claude" not in hosts:
        print("MCP는 현재 Claude Code 사용자 범위만 지원합니다. 건너뜁니다.")
        return True
    script = "mcp_servers.py"
    registry = Path(env.get("DOTAGENTS_MCP_FILE") or ROOT / "agents/registry/mcp.toml")
    print("\nClaude Code 사용자 범위 MCP 설정. 모든 프로젝트에 적용됩니다.")
    while True:
        offered = {name: definition(server) for name, server in declared(registry).items()
                   if "claude" in server["hosts"]}
        names = sorted(offered)
        current = load_state(state / "dotagents/mcp-servers.json")
        record = current["hosts"].get("claude", {})
        excluded = set(record.get("excluded", []))
        config = host_config(root).resolve()
        snapshot = selection_snapshot("claude", config, offered, current, host_servers(config))
        base = ["sync", "--host", "claude"]
        selection_env = dict(env, DOTAGENTS_EXPECTED_MCP_SELECTION=snapshot)
        print("현재 설정과 적용 기록 미리보기")
        _show(_command(script, base, selection_env))
        print("제외를 선택하면 해당 서버와 기존 사용자 설정을 보존합니다.")
        arguments = list(base)
        for name in names:
            default = "n" if name in excluded else "y"
            hint = "y/N" if default == "n" else "Y/n"
            selection = _ask(f"{name} 포함? [{hint}/b 다시 선택/q 건너뛰기] ", {"y", "n", "b", "q"}, default)
            if selection == "q":
                return True
            if selection == "b":
                break
            if selection == "y" and name in excluded:
                arguments.extend(("--include", name))
            elif selection == "n" and name not in excluded:
                arguments.extend(("--exclude", name))
        else:
            print("선택한 MCP 동기화 미리보기")
            preview = _command(script, arguments, selection_env)
            if not _show(preview):
                choice = _ask("미리보기 실패 [b 다시 선택/q 건너뛰기/Enter 실패 종료] ", {"b", "q", "n"}, "n")
                if choice == "b":
                    continue
                return choice == "q"
            choice = _ask("위 MCP 계획을 적용할까요? [y/N/b 다시 선택] ", {"y", "n", "b"}, "n")
            if choice == "b":
                continue
            if choice == "n":
                return True
            return _apply(script, [arguments], [preview], selection_env)


def _numbered(items, prompt, multiple=False):
    for index, item in enumerate(items, 1):
        print(f"  {index}. {item}")
    while True:
        answer = input(prompt).strip().lower()
        if answer in ("", "0", "q"):
            return []
        if answer == "b":
            return None
        numbers = answer.replace(",", " ").split()
        if (numbers and (multiple or len(numbers) == 1) and
                all(number.isascii() and number.isdecimal() and len(number) <= len(str(len(items)))
                    and 1 <= int(number) <= len(items) for number in numbers)):
            return [items[index - 1] for index in dict.fromkeys(map(int, numbers))]
        print("목록에 표시된 번호를 입력하세요.")


def _path(prompt, default, root):
    from external_skills import guarded

    while True:
        answer = input(f"{prompt} [{default}] (b 뒤로, q 건너뛰기) ").strip()
        if answer in ("b", "q"):
            return answer
        path = Path(answer or default)
        if path.parts[:1] == ("~",):
            path = root.joinpath(*path.parts[1:])
        if not path.is_absolute():
            print("절대 경로를 입력하세요.")
            continue
        return guarded(path)


def _prepare_directories(dest, cache, defaults, root, created):
    """Create only confirmed, missing default directories, leaving custom paths to their owner."""
    from external_skills import ROOT, common_directory, guarded, includes, selected_root

    if dest == cache or dest in cache.parents or cache in dest.parents:
        raise ValueError("목적지와 상태 디렉터리는 서로 분리되어야 합니다.")
    missing = []
    for path, default in zip((dest, cache), defaults):
        if path == root:
            raise ValueError("홈 자체는 스킬 목적지나 상태 디렉터리로 사용할 수 없습니다.")
        if path.exists():
            selected_root(path)
            continue
        if path != default:
            raise ValueError("직접 지정한 경로는 이미 존재하는 일반 디렉터리여야 합니다.")
        parent = next(ancestor for ancestor in path.parents if ancestor.exists())
        source_common, target_common = common_directory(ROOT), common_directory(parent)
        if (not parent.is_dir() or includes(ROOT, parent) or
                (source_common and target_common and source_common.samefile(target_common)) or
                any(part.casefold() == ".git" for part in path.parts)):
            raise ValueError("원본 저장소 또는 안전하지 않은 경로에 디렉터리를 만들 수 없습니다.")
        missing.append(path)
    if missing:
        print("정확한 미리보기를 위해 다음 빈 디렉터리가 필요합니다.")
        for path in missing:
            print(f"  {path}")
        choice = _ask("디렉터리를 만들까요? [y/N/b 뒤로] ", {"y", "n", "b"}, "n")
        if choice != "y":
            return choice
        for path in missing:
            for directory in (*reversed(path.parents), path):
                guarded(directory)
                if directory.is_dir():
                    continue
                directory.mkdir()
                info = directory.lstat()
                created.append((directory, info.st_dev, info.st_ino))
    selected_root(dest)
    selected_root(cache)
    return "y"


def _clean_directories(created):
    # A cancelled preview leaves no empty directories of its own behind.
    # Keep directories containing applied records, other files or a replacement.
    from external_skills import guarded

    for directory, device, inode in reversed(created):
        try:
            guarded(directory)
            info = directory.lstat()
            if not directory.is_symlink() and (info.st_dev, info.st_ino) == (device, inode):
                directory.rmdir()
        except (OSError, ValueError):
            pass


def _skills(hosts, root, state, env):
    from external_skills import ROOT, keyed, read_toml

    script = "external_skills.py"
    registry = Path(env.get("DOTAGENTS_SKILLS_FILE") or ROOT / "agents/registry/skills.toml")
    skills = keyed(read_toml(registry)["skills"], allow_owned_ids=True)
    supported = {host: sorted(name for name, skill in skills.items()
                              if skill.get("kind") == "external" and host in skill.get("hosts", []))
                 for host in sorted(hosts)}
    choices = [host for host, names in supported.items() if names]
    if not choices:
        print("선택한 호스트에서 지원하는 외부 스킬이 없습니다.")
        return True
    print("\n외부 스킬 설치. 선택한 스킬의 잠금 버전만 가져오며 외부 설치기를 실행하지 않습니다.")
    while True:
        chosen = _numbered(choices, "호스트 번호 (Enter/0 건너뛰기) ")
        if chosen is None:
            continue
        if not chosen:
            return True
        host = chosen[0]
        names = _numbered(supported[host], "스킬 번호 (쉼표로 여러 개, b 뒤로, Enter/0 건너뛰기) ", multiple=True)
        if names is None:
            continue
        if not names:
            return True
        default_dest = root / (".claude" if host == "claude" else ".agents") / "skills"
        default_state = state / "dotagents/external-skills"
        print("공유 .agents/skills를 읽는 여러 호스트에서 같은 스킬을 사용할 수 있습니다.")
        dest = _path("스킬 목적지", default_dest, root)
        if dest == "b":
            continue
        if dest == "q":
            return True
        cache = _path("독립 설치 기록 및 캐시 디렉터리", default_state, root)
        if cache == "b":
            continue
        if cache == "q":
            return True
        created = []
        try:
            prepared = _prepare_directories(dest, cache, (default_dest, default_state), root, created)
            if prepared == "b":
                continue
            if prepared == "n":
                return True
            commands = [["install", name, "--host", host, "--dest", str(dest), "--state-dir", str(cache)]
                        for name in names]
            print(f"외부 스킬 미리보기. 설치 대상 {dest}, 설치 기록 및 캐시 {cache}")
            previews = [_command(script, arguments, env) for arguments in commands]
            for preview in previews:
                _show(preview)
            if any(preview[0] != 0 for preview in previews):
                choice = _ask("미리보기 실패 [b 다시 선택/q 건너뛰기/Enter 실패 종료] ", {"b", "q", "n"}, "n")
                if choice == "b":
                    continue
                return choice == "q"
            choice = _ask("위 스킬을 설치할까요? [y/N/b 다시 선택] ", {"y", "n", "b"}, "n")
            if choice == "b":
                continue
            if choice == "n":
                return True
            return _apply(script, commands, previews, env)
        finally:
            _clean_directories(created)


def run_extras(kinds: set[str], hosts: set[str], root: Path, state: Path) -> bool:
    if not kinds:
        return True
    if sys.version_info < (3, 11):
        print("MCP와 외부 스킬 전용 도구에는 Python 3.11 이상이 필요합니다. 기본 설치는 완료되었습니다.")
        return False
    env = dict(os.environ, HOME=str(root), DOTAGENTS_HOME=str(root), XDG_STATE_HOME=str(state))
    env.pop("DOTAGENTS_EXPECTED_MCP_SELECTION", None)
    env.pop("DOTAGENTS_EXTERNAL_SKILL_REVIEW", None)
    success = True
    for kind in ("mcp", "skills"):
        if kind not in kinds:
            continue
        try:
            result = _mcp(hosts, root, state, env) if kind == "mcp" else _skills(hosts, root, state, env)
            print(f"{kind}: 부가 설정 완료 또는 건너뜀" if result else f"{kind}: 부가 설정 실패")
            success = result and success
        except (EOFError, KeyboardInterrupt):
            print("남은 부가 설정을 건너뜁니다.")
            break
        except (OSError, ValueError, KeyError, TypeError, RuntimeError) as error:
            print(f"{kind}: 부가 설정 실패 ({error})")
            success = False
    return success
