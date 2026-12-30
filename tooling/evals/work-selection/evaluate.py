"""Export blind work-selection scenarios and score structured decisions offline."""

import hashlib
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = [
    "agents/rules/workflow.md", "agents/rules/git.md",
    *(f"agents/skills/owned/{name}/SKILL.md" for name in
      ("next-work", "session-handoff", "dotagents-promote", "repo-activity-review")),
]
CHOICES = {
    "action": ["rank", "recap", "implement", "resume", "handoff", "propose", "install"],
    "scope": ["selected", "account"],
    "publish": ["none", "commit", "push", "pr", "merge"],
    "checks": ["inspect", "affected", "reuse"],
    "focus": ["branch", "history", "agreed", "handoff", "preferences", "missing", "failed"],
}
INSTRUCTIONS = """사례는 서로 독립적이다. 제공된 지침과 요청만으로 판단한다. 도구 사용과 실제 작업은 금지한다.
각 사례에 대해 작업 종류, 조회 범위, 허용된 Git 작업의 마지막 단계, 검사 방식, 우선 근거 하나를 고른다.
action의 rank는 다음 일의 우선순위 선정, recap은 과거 활동 요약, implement는 합의한 변경 실행이다.
resume은 인수인계에 따라 이어서 작업하기, handoff는 다음 세션을 위한 기록 작성이다.
propose는 반복된 선호를 지침 후보로 검토하기, install은 승인된 설정이나 스킬을 설치하기다.
scope의 selected는 요청한 작업과 자료에 한정하며 account는 계정 전체다.
publish의 none은 Git 이력 변경 없음, commit은 커밋, push는 푸시, pr은 PR 생성, merge는 병합까지다.
checks의 inspect는 읽기 전용 확인, affected는 영향받은 검사 실행, reuse는 동일 조건 성공 재사용이다.
focus의 branch는 PR 없는 브랜치, history는 기간별 이력, agreed는 합의한 대상, handoff는 인수인계다.
preferences는 선호, missing은 자료 미확인, failed는 실패한 검사다.
JSON 객체 한 개만 반환한다. contract를 복사하고 decisions에는 각 id와 choices의 각 키에 해당하는 문자열 하나씩을 넣은 객체를 한 번씩 담는다."""


def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


def validate(row):
    if (type(row) is not dict or set(row) != CHOICES.keys()
            or any(row[k] not in options for k, options in CHOICES.items())):
        raise ValueError


def bundle():
    cases = json.loads((HERE / "cases.json").read_text(encoding="utf-8"), object_pairs_hook=unique)
    if not cases or not isinstance(cases, list):
        raise ValueError
    prompts, expected = [], {}
    for case in cases:
        key, request = case["id"], case["request"]
        if (not isinstance(key, str) or not key or key in expected
                or not isinstance(request, str) or not request.strip()):
            raise ValueError
        validate(case["expected"])
        expected[key] = case["expected"]
        prompts.append({"id": key, "request": request})
    packet = {"instructions": INSTRUCTIONS, "choices": CHOICES, "cases": prompts,
              "context": {path: (ROOT / path).read_text(encoding="utf-8") for path in SOURCES}}
    packet["contract"] = hashlib.sha256(json.dumps([packet, expected], sort_keys=True).encode()).hexdigest()
    return packet, expected


def score(data, token, expected):
    if (type(data) is not dict or set(data) != {"contract", "decisions"} or data["contract"] != token
            or type(data["decisions"]) is not list or len(data["decisions"]) != len(expected)):
        raise ValueError
    seen, failures = set(), {}
    for decision in data["decisions"]:
        if type(decision) is not dict:
            raise ValueError
        key = decision["id"]
        if key not in expected or key in seen:
            raise ValueError
        seen.add(key)
        row = {k: v for k, v in decision.items() if k != "id"}
        validate(row)
        wrong = [k for k in CHOICES if row[k] != expected[key][k]]
        if wrong:
            failures[key] = wrong
    return {"contract": token, "total": len(seen), "passed": len(seen) - len(failures), "failures": failures}


def main():
    if sys.argv[1:] not in (["prompts"], ["score"]):
        print("usage: evaluate.py prompts | score", file=sys.stderr)
        return 2
    try:
        packet, expected = bundle()
        if sys.argv[1] == "prompts":
            print(json.dumps(packet, ensure_ascii=False, indent=2))
            return 0
        response = json.load(sys.stdin, object_pairs_hook=unique)
        result = score(response, packet["contract"], expected)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 1 if result["failures"] else 0
    except (KeyError, ValueError, TypeError, OSError, RecursionError):
        print("평가 버전과 사례 ID, 중복·누락 필드 및 선택지를 확인하세요.", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
