# 프로젝트 로컬 준비와 점검

[문서 목록](README.md) · [전역 설치](install.md)

`tooling/scripts/project.sh`는 선택한 프로젝트의 로컬 지침·컨텍스트·검증 근거를 살피고, 없을 때 유지 중인 템플릿으로 시작할 수 있게 한다. 전역 dotagents 설치와 독립적으로 동작한다. Bash와 기본 파일 도구를 사용한다. `package.json`을 점검하거나 `--json`을 사용할 때는 `jq`가 필요하다.

## 프로젝트에 적용하는 기본 방식

전역 설치로 공통 규칙·스킬을 사용하고, 프로젝트에는 고유한 `AGENTS.md`와 전용 스킬을 둔다. 프로젝트마다 전역 설치기를 다시 실행할 필요는 없다. 실제 빌드·검증 명령, 도메인 규칙과 프로젝트 고유 관례를 기록하고 공통 규칙은 복사하지 않는다. Claude·Gemini의 진입 파일이 필요하면 프로젝트의 기존 참조 방식을 따른다.

프로젝트 전용 스킬은 프로젝트가 소유한 `.agents/skills/` 등에 둔다. `.agents`가 공유 원본을 가리키는 링크라면 그 안을 편집하지 않는다. 여러 프로젝트에서 재사용할 관례는 별도 요청으로 [dotagents-promote](../agents/skills/owned/dotagents-promote/SKILL.md)를 통해 반영한다.

## 읽기 전용 점검

dotagents 저장소에서 기존 프로젝트 디렉터리를 명시한다.

```bash
./tooling/scripts/project.sh inspect /path/to/project
./tooling/scripts/project.sh doctor /path/to/project
```

두 명령은 같은 근거를 출력한다. `inspect`는 누락이 있어도 종료 코드 0, `doctor`는 아래 근거가 빠지면 1이다. 잘못된 인자·없는 프로젝트 경로·필요한 `jq`의 누락은 두 명령 모두 실패한다.

- 루트의 일반 파일 `AGENTS.md`, `CLAUDE.md`, `GEMINI.md` 중 하나
- `.ai-context`, `docs/context`, `docs/architecture` 중 디렉터리 하나 또는 `--context`로 지정한 문서나 디렉터리
- 지침 파일의 Verification·Validation·검증 제목, 또는 `package.json`에서 비어 있지 않은 명령 문자열이 있는 `build`, `check`, `lint`, `test`, `typecheck` 및 `lint:ci` 같은 하위 이름

`package.json`에서는 해당 스크립트 이름만 출력한다. 명령 본문·임의 메타데이터는 출력하거나 실행하지 않는다. 알려진 lockfile의 존재도 패키지 매니저 근거로 표시하되, 도구나 의존성을 설치하지 않는다.

종료 코드 0은 위 근거의 존재를 뜻한다. 도메인 설명의 완성도, 지침의 최신성, 스크립트의 안전성·성공, 호스트의 실제 지침 로딩은 검사하지 않는다. 다른 컨텍스트 위치나 모듈별 지침을 사용하는 프로젝트는 그 프로젝트의 참조를 직접 확인한다. 루트의 지침·메타데이터 파일과 컨텍스트 경로가 링크이면 대상을 읽지 않는다. `.agents`의 내용도 순회하지 않는다.

### 기존 문서 위치 선택

프로젝트 지침이 별도로 가리키는 문서나 디렉터리는 프로젝트 루트 기준의 상대 경로로 한 곳만 지정한다.

```bash
./tooling/scripts/project.sh doctor /path/to/project --context docs/설계.md
./tooling/scripts/project.sh inspect /path/to/project --context docs/workflows --json
```

`--context`를 사용하면 지정한 일반 Markdown 파일(`.md`) 또는 디렉터리의 존재만 컨텍스트 판정에 사용한다. 기본 위치가 있어도 지정한 경로가 잘못되면 `context`가 누락으로 표시된다. 문서 내용이나 디렉터리 목록은 읽지 않는다. 중간 경로까지 링크를 확인하고 첫 링크에서 멈춘다. 절대 경로, 빈 경로 요소, `.`·`..`, `.git`·`.agents`가 포함된 경로는 받지 않는다. 초기화 위치는 바뀌지 않는다.

### 템플릿에서 아직 바꾸지 않은 항목 찾기

초기화 후에는 실제 프로젝트에서 확인한 내용으로 지침을 바꾼다. 아래 명령은 `generic`·`nextjs` 원본에 있는 대괄호 선택지와 검증 안내 문장을 루트의 일반 지침 파일 세 곳에서 찾는다. 링크나 하위 디렉터리는 따라가지 않는다.

```bash
./tooling/scripts/project.sh doctor /path/to/project --check-placeholders
```

`gap: AGENTS.md contains unresolved generic starter text`가 나오면 프로젝트 목적, 실제 기술, 작업 경계와 검증 방법을 확인해 필요한 항목을 채우고 나머지는 지운다. 같은 내용이 예시로 남아 있는 경우도 직접 확인한다. 출처를 남긴 `Starter source` 문구와 일반적인 Markdown 링크는 대상이 아니다. 현재 템플릿과 정확히 일치하는 문구만 찾으므로, 다른 버전의 초안이나 직접 쓴 지침의 정확성까지 판정하지 않는다.

`--check-placeholders`를 추가하면 해당 문구가 남았을 때 `doctor`는 1, `inspect`는 0으로 끝난다. 옵션을 생략하면 기존 근거만 확인한다.

검증 제목에는 `## 검증 방법`, `## 검증(CI)`처럼 단어 뒤에 공백이나 구분자를 쓸 수 있다. 붙여 쓴 `검증방법`과 `검증하기`, `검증ㆍ배포`의 가운뎃점, 전각 괄호와 콜론도 인식한다. 코드 울타리 안의 제목과 `VerificationSuite`, `검증대기열`, `검증방법론`, `검증되지 않은 아이디어`는 세지 않는다. 본문에만 있는 명령은 이 검사에서 확인하지 않는다.

### 결과를 자동화 도구에서 읽기

```bash
./tooling/scripts/project.sh inspect /path/to/project --check-placeholders --json
```

`--json`은 표준 출력에 JSON 한 줄을 쓴다. `doctor`에도 같은 형식을 사용할 수 있다. 인자·경로·필수 도구 오류로 JSON이 없으면 점검 실패로 처리한다. 파일 경로 전체, 지침 본문, 명령 본문, 사용자 지정 스크립트의 세부 이름과 임의의 패키지 메타데이터는 JSON에 담지 않는다.

| 버전 1의 키 | 의미 |
| --- | --- |
| `scope`, `commandsExecuted` | 점검 범위는 `project-root`다. 프로젝트 명령은 실행하지 않아 `false`다. |
| `instructions`, `context` | 일반 지침 파일과 알려진 컨텍스트 디렉터리의 상대 이름 |
| `selectedContext` | `--context` 생략 시 `null`, 사용 시 `directory`·`document` 또는 `missing`·`link`·`unsupported` 중 하나. 지정 경로는 기록하지 않는다. |
| `linksSkipped`, `lockfiles` | 링크라서 건너뛴 항목과 확인한 일반 잠금 파일 |
| `package` | `package.json`의 상태. `absent`, `link`, `unsupported`, `invalid`, `valid` 중 하나다. `valid`는 객체와 `scripts` 형식만 확인한 결과다. |
| `verification.headings`, `verification.scriptGroups` | 검증 제목이 있는 파일과 스크립트 분류. `test:unit`과 `test:browser`는 `test` 하나로 요약한다. |
| `placeholders` | 옵션을 생략하면 `null`, 사용하면 템플릿 문구가 남은 지침 파일 목록 |
| `gaps` | 근거가 없는 `instructions`·`context`·`verification`, 잘못된 `package`와 선택 검사에서 확인한 `placeholders`. 빈 목록이면 같은 옵션의 `doctor`가 0으로 끝난다. |

예를 들어 기본 위치가 없어도 `--context docs/설계.md`가 확인되면 `context`는 빈 목록이고 `selectedContext`는 `document`다. 이 경우 `gaps`에는 `context`가 포함되지 않는다. `gaps`가 비어 있어도 빌드와 테스트 결과는 별도 검사에서 확인한다.

## 미리보기와 명시적 초기화

초기화 대상은 이미 존재하는 프로젝트 디렉터리다. 기본 동작은 출력만 하는 미리보기다.

```bash
./tooling/scripts/project.sh init /path/to/project
./tooling/scripts/project.sh init /path/to/project --template nextjs --dry-run
./tooling/scripts/project.sh init /path/to/project --template generic --apply
```

지원하는 템플릿은 `generic`, `nextjs`다. 지정한 유형을 자동 판정하거나 스택·패키지 매니저·의존성을 선택하지 않는다. 적용하면 빠진 파일만 추가한다.

FSD를 채택한 프로젝트는 생성된 `AGENTS.md`에 실제 레이어와 공개 API 규칙을 기록한다. 추가 예시는 dotagents 원본 저장소에서 확인할 수 있다. [Next.js의 FSD 보조 안내](../agents/templates/nextjs/fsd-optional.md)

| 로컬 파일 | 원본과 역할 |
|---|---|
| `AGENTS.md` | [generic](../agents/templates/generic/AGENTS.md) 또는 [Next.js](../agents/templates/nextjs/AGENTS.md) 템플릿과 출처·로컬 검증 안내 |
| `.ai-context/README.md` | [프로젝트 컨텍스트 준비 안내](../agents/templates/context-docs/project-readme.md). 지침의 자리표시자 정리, 검증 근거, 필요한 시점의 도메인 문서 작성 안내 |

기존 `AGENTS.md`, `CLAUDE.md`, 문서, 설정과 링크는 바꾸거나 병합하지 않는다. 재실행해도 이미 있는 파일은 보존한다. `.agents`·호스트 진입점·설정 링크와 설치 기록을 만들지 않는다. 소스 체크아웃을 삭제하거나 전역 링크가 없어도 생성된 로컬 파일을 읽을 수 있다. 단, 점검 CLI를 다시 쓰려면 dotagents 체크아웃이 필요하다.

생성된 지침은 실제 관례나 도메인 사실이 확인됐다는 의미가 아니다. 기존 유지 템플릿을 시작점으로만 제공하고 출처를 남긴다. 새 프로젝트 관례는 사용자의 최신 실사용 저장소에서 관련 지침·패키지 메타데이터를 확인한 뒤 출처를 기록한다. 프로젝트가 다른 컨텍스트 위치를 쓰면 그 원본을 유지하고 새 안내를 조정하거나 삭제한다. 도메인 개요·인터페이스 계약·연동 문서는 확인한 내용이 필요해질 때 작성한다.

빈 프로젝트의 출력 예시는 다음과 같다. 적용 전후 어느 명령도 프로젝트의 스크립트를 실행하지 않는다.

```text
$ project.sh doctor /path/to/project
gap: no regular project-local instruction file
gap: no context directory at .ai-context, docs/context, or docs/architecture; inspect project-specific references manually
gap: no verification heading or recognized package script. Record project checks under "## Verification" or "## 검증 방법".
# exit 1

$ project.sh init /path/to/project --apply
create: AGENTS.md (source: agents/templates/generic/AGENTS.md)
create: .ai-context/README.md (source: agents/templates/context-docs/project-readme.md)
applied: local starters added; review placeholders and run actual project checks

$ project.sh doctor /path/to/project
local: AGENTS.md
context location: .ai-context (content and completeness not validated)
verification: guidance or script names found; no commands executed and no passing checks established
# exit 0: 템플릿에 검증 제목이 생겼다는 근거이며 검사 성공을 뜻하지 않는다.
```

## 공통 파일을 직접 링크하는 선택 방식

로컬 파일을 만드는 `project.sh init`과 달리, `install.sh --project`는 공통 원본을 직접 연결한다. 고유 규칙이 필요한 프로젝트에는 위 기본 방식을 사용한다.

```bash
./tooling/scripts/install.sh --dry-run --project /path/to/project
./tooling/scripts/install.sh --project /path/to/project
```

이 방식은 `.agents`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`와 owned 스킬의 `.claude/skills/<name>` 링크를 만든다. Codex·Gemini는 공통 `.agents/skills`를 사용하며 managed 옵션은 받지 않는다. 기존 파일과 충돌하면 중단하고, 선택적 `--force`는 백업 후 링크로 교체한다. 고유 지침을 생성하거나 병합하지 않는다.

설치된 지침은 공통 `dist/`를 가리키므로 직접 편집하면 공유 생성물이 바뀐다. 기존 링크 설치를 로컬 파일 방식으로 전환하려면 [제거 안내](install.md#제거)로 대상과 백업을 확인하고 제거한 뒤 초기화한다.

## 초기화의 경로 보호와 실패 처리

초기화는 선택 경로와 그 상위에 심볼릭 링크가 있으면 거부한다. 운영체제의 `/tmp` 같은 별칭도 해당하므로 물리 경로를 선택한다. `.ai-context`가 링크이거나 디렉터리가 아닌 경우에도 파일 추가 전에 실패한다. 기존 `AGENTS.md` 자체가 링크인 경우에는 그 항목을 보존하고 대상에 쓰지 않는다. 홈·파일시스템 루트·dotagents 원본과 그 상위 디렉터리, 원본의 하위 디렉터리, 알려진 도구 설정 디렉터리는 대상으로 받지 않는다. Git을 사용할 수 있으면 공통 Git 디렉터리를 비교하여 같은 저장소의 주 체크아웃과 다른 linked worktree 및 그 하위 경로도 거부한다.

모든 원본과 충돌을 먼저 확인하고, 프로젝트 안의 임시 디렉터리에 파일을 준비한 뒤 덮어쓰기 없는 하드 링크로 추가한다. 명령 실패나 INT·TERM 시 이번 실행에서 추가한 파일을 되돌리고 임시 파일을 정리한다. SIGKILL·전원 차단이나 적용 중 프로젝트 디렉터리를 다른 프로세스가 이동·교체하는 경우의 복구는 보장하지 않는다. 그런 경우 `.dotagents-project.*`와 새 파일을 직접 확인한다. 검토한 경로를 다른 프로세스가 동시에 교체하지 않는 로컬 작업용 도구다.

## 검증

```bash
./tooling/tests/project_test.sh
make check
git diff --check
```

회귀 검사는 전역 설치가 없는 임시 홈과 임시 프로젝트에서 미리보기·점검의 무변경, 두 템플릿 초기화, 기존 파일·링크 보존, 링크 경로·보호 경로 차단, 잘못된 템플릿과 충돌의 무변경 실패, 재실행, 두 번째 파일 추가 실패 시 복구, 스크립트 이름만 보고하고 실행하지 않는 동작을 확인한다.
