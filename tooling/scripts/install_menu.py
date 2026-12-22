"""Terminal choices. Only the final plan goes to the installer's stdout pipe."""
from __future__ import annotations

from copy import deepcopy
import os
from pathlib import Path
import sys

from install_files import FilePlan, InstallError, regular, render, stamp
from install_merge import MergeError, has_markdown, hook_present, merge_markdown


HOSTS = {"claude": "Claude Code", "codex": "Codex", "gemini": "Gemini CLI"}
EXTRAS = {"mcp": "Claude MCP 서버", "skills": "외부 스킬"}


class Cancelled(Exception):
    pass


def show(message=""):
    print(message, file=sys.stderr, flush=True)


def ask(prompt):
    print(prompt, end=" ", file=sys.stderr, flush=True)
    line = sys.stdin.readline()
    if not line:
        raise EOFError
    answer = line.strip().lower()
    if answer in ("q", "quit"):
        raise Cancelled
    return answer


def choose(title, options, *, default=None, details=None):
    show(f"\n{title}")
    for number, (_, label) in enumerate(options, 1):
        show(f"  {number}. {label}")
    if details:
        show("  d. 변경 내용 보기")
    show("  q. 설치 취소")
    while True:
        answer = ask(f"선택 [{default}]" if default else "선택 >")
        if not answer and default:
            answer = str(default)
        if answer == "d" and details:
            show(details)
        elif answer in {str(i) for i in range(1, len(options) + 1)}:
            return options[int(answer) - 1][0]
        else:
            show("목록에서 번호를 선택하세요.")


def select_many(title, options, current, *, required=False):
    if not options:
        return set()
    show(f"\n{title}")
    numbers = {}
    for number, (key, label) in enumerate(options.items(), 1):
        numbers[str(number)] = key
        mark = "x" if key in current else " "
        show(f"  {number}. [{mark}] {label}")
    while True:
        none = "" if required else ", 0 없음"
        answer = ask(f"번호 입력 (예 1,2 / Enter 현재 선택 / a 전체{none} / q 취소) >")
        if not answer:
            return set(options) & set(current)
        if answer == "a":
            return set(options)
        if answer == "0" and not required:
            return set()
        parts = answer.replace(",", " ").split()
        if parts and all(part in numbers for part in parts):
            return {numbers[part] for part in parts}
        show("목록에 있는 번호를 입력하세요.")


def enabled(name, hosts):
    if name.startswith(".agents/skills/"):
        return bool({"codex", "gemini"} & set(hosts))
    return name.startswith(".agents/") or name.split("/")[0][1:] in hosts


def customize(choices, skills, excluded):
    old_hosts = set(choices["hosts"])
    hosts = select_many("사용할 에이전트", HOSTS, old_hosts, required=True)
    show("Claude는 .claude/skills, Codex와 Gemini는 공용 .agents/skills를 사용합니다.")
    active = {s for s in skills for directory in (".agents", ".claude")
              if enabled(f"{directory}/skills/{s}", old_hosts)
              and f"{directory}/skills/{s}" not in excluded}
    selected = select_many("기본 스킬", {s: s for s in skills}, active)
    # A skill can be kept on one of the two discovery paths only. Enter on
    # the grouped skill selector must not silently undo a per-path decision.
    kept = {name for name in excluded if name not in choices["files"]
            and enabled(name, old_hosts) and enabled(name, hosts)
            and ("/skills/" not in name or Path(name).name in active & selected)}
    if kept:
        reconsider = select_many("이전에 유지한 경로 중 다시 설치를 검토할 항목 (Enter 유지)",
                                 {name: f"~/{name}" for name in sorted(kept)}, set())
        kept -= reconsider
    hook_hosts = {h: HOSTS[h] for h in ("claude", "codex") if h in hosts}
    if hook_hosts:
        show("직접 등록한 훅은 선택을 해제해도 유지됩니다.")
    hooks = select_many("커밋 메시지 검사 훅 등록", hook_hosts, choices["hooks"])
    extras = select_many("기본 설치 후 별도 확인할 항목 (Python 3.11 이상)",
                         {k: v for k, v in EXTRAS.items() if k != "mcp" or "claude" in hosts}, set())
    choices.update(hosts=sorted(hosts), hooks=sorted(hooks))
    return selected, kept, extras


class Planner:
    def __init__(self, root, fixed, previous, rows, exclusions, skills, mode):
        self.root = root
        self.mode = mode
        self.interactive = mode in ("install", "configure")
        self.previous = previous
        self.choices = deepcopy(previous)
        self.excluded = {str(Path(t).relative_to(root)) for t in exclusions.splitlines()}
        self.skills = skills.splitlines()
        self.settings = {name: source for name, (source, kind) in fixed.items() if kind == "seed"}
        self.links = {name: source for name, (source, kind) in fixed.items() if kind != "seed"}
        for skill in self.skills:
            for directory in (".claude", ".agents"):
                self.links[f"{directory}/skills/{skill}"] = self.links[".agents/rules"].parent / "skills/owned" / skill
        sources = {name: source for name, (source, kind) in fixed.items() if kind in ("seed", "host")}
        self.personal = FilePlan(root, sources, self.choices)
        self.managed = {}
        for row in rows.splitlines()[1:]:
            target, source, backup = row.split("\t")
            self.managed[str(Path(target).relative_to(root))] = (source, backup)
        self.first = not rows
        self.replace = {}
        self.extras = set()
        self.summary = []
        if self.interactive and not self.first and "excluded" not in previous:
            self.summary.append("이전 설치 기록을 버전 2로 갱신  ·  이후 관리에 Python 3.9 이상 필요")
        self.new_links = []
        self.custom = False

    def select(self):
        if self.interactive:
            show("\n  dotagents  ·  전역 설치")
            show(f"  설치 위치  {self.root}")
            if self.first and self.mode != "configure":
                self.custom = choose("설치 방식", [
                    (False, "기본 설치  ·  모든 에이전트, 기본 스킬, 커밋 훅"),
                    (True, "사용자 지정  ·  에이전트, 스킬, 훅, 추가 기능"),
                ], default=1)
            else:
                self.custom = self.mode == "configure"
                if not self.custom:
                    show("저장한 선택을 사용합니다. 설정 변경은 make configure에서 할 수 있습니다.")
        if self.custom:
            selected, kept, self.extras = customize(self.choices, self.skills, self.excluded)
            self.excluded = kept | {name for name in self.links
                                   if "/skills/" in name and Path(name).name not in selected}
        for name in self.links:
            if not enabled(name, self.choices["hosts"]):
                self.excluded.add(name)

    def conflict(self, name, shared=False, merge=False):
        options = [] if shared else [("keep", "기존 항목 유지")]
        options.append(("replace", "원본 백업 후 dotagents 링크로 교체"))
        if merge:
            options.append(("merge", "기존 지침에 dotagents 관리 영역 병합"))
        if shared:
            show("이 공통 경로는 지침과 훅 실행에 필요합니다.")
        details = f"교체 시 기존 항목을 백업하고 다음 원본을 연결합니다.\n  {self.links[name]}"
        if merge:
            details += "\n병합 시 원본을 백업하고 개인 지침 뒤에 공통 지침을 추가합니다. 재설치 시 관리 영역만 갱신합니다."
        return choose(f"충돌  ~/{name}", options, details=details)

    def link(self, name, source):
        path = self.root / name
        if name in self.personal.files:
            self.update_document(name, source)
            return
        if name in self.excluded:
            return
        if path.parent.is_symlink() or path.parent.parent.is_symlink():
            raise InstallError(f"상위 디렉터리의 링크를 확인하세요. {path}")
        current = stamp(path)
        if not current:
            self.new_links.append(name)
            return
        if name in self.managed and path.is_symlink() and os.readlink(path) == self.managed[name][0]:
            if self.managed[name][0] != str(source):
                self.summary.append(f"연결 갱신  ~/{name}")
            return
        if not self.interactive:
            if self.mode == "preview":
                self.summary.append(f"기존 경로 충돌  ~/{name}")
            return  # Normal CLI conflict handling, including explicit --force.
        data = merged = None
        if name.endswith(".md") and not path.is_symlink() and path.is_file():
            try:
                data = regular(path)
                if not has_markdown(data):
                    merged = merge_markdown(data, source.read_bytes())
            except (MergeError, InstallError, OSError):
                show(f"자동 병합할 수 없는 지침입니다. ~/{name}")
        common = name.startswith(".agents/") and "/skills/" not in name
        choice = self.conflict(name, common, merged is not None)
        if choice == "replace":
            self.replace[name] = current
            self.summary.append(f"백업 후 교체  ~/{name}")
            if "/skills/" in name:
                directory, skill = name.split("/skills/")
                prefix = f"{directory}/.dotagents-skill-backup.{skill}"
            else:
                prefix = name + ".dotagents-backup"
            self.summary.append(f"  백업  ~/{prefix}.<시각>")
            if name in self.managed and self.managed[name][1] != "-":
                self.summary.append(f"  이전 백업 보관  {self.managed[name][1]}")
        else:
            self.excluded.add(name)
            if choice == "merge":
                self.personal.add(name, "markdown", data, merged, expected=current)
            else:
                self.summary.append(f"기존 항목 유지  ~/{name}")

    def update_document(self, name, source):
        if not enabled(name, self.choices["hosts"]):
            self.personal.release(name)
            return
        if not self.custom and name not in self.excluded:
            raise InstallError(f"병합된 지침을 변경하려면 make configure를 사용하세요. ~/{name}")
        self.excluded.add(name)
        path = self.root / name
        current = stamp(path)
        try:
            data = regular(path)
            if not has_markdown(data):
                raise MergeError("missing block")
            merged = merge_markdown(data, source.read_bytes())
        except (OSError, MergeError, InstallError):
            if not self.interactive:
                raise InstallError(f"병합 영역이 변경되었습니다. make configure에서 확인하세요. ~/{name}")
            choose(f"병합 영역이 변경되었습니다. ~/{name}", [
                ("keep", "현재 사용자 파일 보존 후 자동 갱신 해제"),
            ])
            old = self.personal.files.pop(name)
            self.summary.append(f"개인 파일 유지  ~/{name}  ·  이전 백업 ~/{name}{old['backup']}")
            return
        if self.custom:
            action = choose(f"병합된 지침  ~/{name}", [
                ("refresh", "병합 유지"), ("keep", "관리 영역 제거 후 개인 지침만 사용"),
            ], default=1)
            if action == "keep":
                self.personal.release(name)
                return
        if data != merged:
            self.personal.add(name, "markdown", data, merged, expected=current)

    def hook(self, name, source):
        host = name.split("/")[0][1:]
        path = self.root / name
        if host not in self.choices["hooks"]:
            if name in self.personal.files:
                self.personal.release(name)
            return
        if path.parent.is_symlink() or path.is_symlink() or (path.exists() and not path.is_file()):
            raise InstallError(f"호스트 설정은 일반 파일이어야 합니다. {path}")
        current = stamp(path)
        if not current:
            self.personal.files.pop(name, None)
            self.personal.add(name, "seed", b"", source.read_bytes())
            return
        if self.mode == "preview":
            try:
                if hook_present(regular(path), source.read_bytes()):
                    return
            except (OSError, InstallError, MergeError):
                pass
            self.summary.append(f"훅 등록 검토 필요  ~/{name}  ·  터미널에서 make install 실행")
            return
        if not self.interactive:
            return
        data = regular(path)
        try:
            if hook_present(data, source.read_bytes()):
                return
            merged = render("hook", data, source)
        except MergeError:
            merged = None
        if merged is None:
            show("형식이 맞지 않거나 중복된 훅이 있습니다. 기존 파일을 검토하세요.")
            options = [("keep", "기존 설정 유지, 이 기기에서 해당 훅 등록 제외")]
            details = "자동으로 수정하지 않습니다. 파일을 확인하고 make configure에서 다시 선택할 수 있습니다."
        else:
            options = [
                ("hook", "기존 설정에 커밋 검사 훅만 병합 (권장)"),
                ("keep", "기존 설정 유지, 이 기기에서 해당 훅 등록 제외"),
                ("replace", "백업 후 파일 전체를 최소 훅 설정으로 교체"),
            ]
            details = ("병합은 hooks.PreToolUse에 다음 검사 명령 한 건을 추가합니다.\n"
                       '  "$HOME"/.agents/hooks/commit-message/pre-tool-use.sh\n'
                       f"  설정 예시  {source}\n전체 교체 시 다른 모든 설정은 백업에만 남습니다.")
        action = choose(f"커밋 검사 훅 확인  ~/{name}", options, details=details)
        if name in self.personal.files:
            previous = self.personal.files.pop(name)
            if previous["backup"]:
                self.summary.append(f"이전 백업 보관  ~/{name}{previous['backup']}")
        if action == "keep":
            self.choices["hooks"].remove(host)
            self.summary.append(f"기존 설정 유지  ~/{name}")
        else:
            self.personal.add(name, action, data, merged if action == "hook" else source.read_bytes(),
                              expected=current)

    def review(self):
        for name, (source, backup) in self.managed.items():
            if name not in self.links or name in self.excluded:
                path = self.root / name
                if not path.is_symlink() or os.readlink(path) != source:
                    action = "변경되었거나 없는 항목 유지"
                elif backup != "-" and not os.path.lexists(backup):
                    action = f"관리 연결 해제 (백업 없음  {backup})"
                else:
                    action = "관리 연결 해제" if backup == "-" else f"연결 해제 후 복원  {backup} →"
                self.summary.append(f"{action}  ~/{name}")
        labels = {"hook": "훅 병합", "replace": "전체 설정 교체", "markdown": "지침 병합",
                  "seed": "훅 생성", "restore": "원본 복원", "remove-hook": "등록한 훅 제거",
                  "remove-markdown": "공통 지침 제거"}
        for name, edit in self.personal.edits.items():
            label = labels[edit["action"]]
            self.summary.append(f"{label}  ~/{name}")
            if edit["backup"]:
                self.summary.append(f"  백업  ~/{name}{edit['backup']}")
        if self.interactive or self.mode == "preview":
            show("\n적용 계획")
            show("  에이전트  " + ", ".join(HOSTS[h] for h in self.choices["hosts"]))
            for title, directory in (("Claude", ".claude"), ("공용", ".agents")):
                if enabled(f"{directory}/skills/", self.choices["hosts"]):
                    count = sum(f"{directory}/skills/{skill}" not in self.excluded for skill in self.skills)
                    show(f"  {title} 스킬  {count}개 / 전체 {len(self.skills)}개")
            show("  훅 등록  " + (", ".join(HOSTS[h] for h in self.choices["hooks"]) or "없음"))
            if self.new_links:
                hint = "  ·  d로 경로 확인" if self.interactive else ""
                show(f"  새 연결  {len(self.new_links)}개{hint}")
            for line in self.summary:
                show("  " + line)
            if self.extras:
                show("  별도 확인  " + ", ".join(EXTRAS[k] for k in sorted(self.extras)))
            if not self.new_links and not self.summary and self.choices == self.previous:
                show("  기본 설치가 최신 상태입니다.")
        if self.interactive and (self.new_links or self.summary or self.custom or self.first):
            details = "\n".join(f"  ~/{name} → {self.links[name]}" for name in self.new_links)
            return choose("적용 전 확인", [(True, "적용"), (False, "처음부터 다시 선택")],
                          details=details)
        return True

    def plan(self):
        self.select()
        for name, source in self.links.items():
            self.link(name, source)
        for name, source in self.settings.items():
            self.hook(name, source)
        if not self.review():
            return None
        if self.interactive:
            for name, signature in self.replace.items():
                if stamp(self.root / name) != signature:
                    raise InstallError(f"선택 후 대상이 변경되었습니다. ~/{name}")
        self.choices["excluded"] = sorted(self.excluded)
        return dict(replace=self.replace, choices=self.choices,
                    edits=self.personal.edits, extras=sorted(self.extras))
