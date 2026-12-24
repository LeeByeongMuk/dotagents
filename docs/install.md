# 설치와 관리

[문서 목록](README.md) · [프로젝트에 적용하기](project-readiness.md)

명령은 dotagents 저장소 루트에서 실행합니다. 전역 설치는 주 체크아웃의 `main`에서 하며, 설치된 링크가 계속 이 원본을 사용하므로 체크아웃을 유지합니다. Windows는 지원하지 않습니다.

릴리스 태그를 직접 체크아웃하면 Git은 `detached HEAD` 상태가 되어 실제 홈에 전역 설치할 때 중단됩니다. 태그에서 소스를 살펴봤다면 주 체크아웃에서 `git switch main`으로 돌아온 뒤 설치하세요.

## 필요한 도구

| 용도 | 준비할 도구 |
| --- | --- |
| 공통 도구 | Git, Bash, make, jq, ripgrep(`rg`) |
| 대화형 설치 및 그 설치의 갱신·제거·진단 | 위 도구와 Python 3.9 이상 |
| 전체 검사(`make check`·`make test`), 외부 스킬 명령 | 위 도구와 Python 3.11 이상 |
| 외부 소스의 GitHub 경로 검증 (`check-sources.sh`) | Python 3.11 이상, 인증된 GitHub CLI(`gh`) |
| 전역 MCP 서버 적용 (`mcp-servers.sh`) | Python 3.11 이상, Claude Code CLI(`claude`) |
| PR 작업 | 인증된 GitHub CLI(`gh`) |
| 선택 개발 환경 프로필 | 별도 chezmoi. [준비 방법](../environment/README.md) |

macOS Homebrew에서는 `make deps`로 Git·jq·ripgrep·gh를 설치합니다. Python과 chezmoi는 이 명령이 설치하지 않습니다. `make doctor`는 기본 도구와 전역 설치 상태를 점검합니다. Python 3.11 이상이 있으면 전역 MCP 서버도 점검합니다. chezmoi 준비 방법은 [개발 환경 프로필 안내](../environment/README.md)를 따릅니다.

## managed 설치

```bash
make install-dry
make install
make doctor
```

`make install-dry`는 경로와 충돌을 읽기만 합니다. 훅이 빠진 설정은 내용을 노출하지 않고 경로만 표시합니다. `make install`을 터미널에서 실행하면 최초에는 **기본 설치**와 **사용자 지정** 중 하나를 고릅니다. 기본값은 Claude Code, Codex, Gemini CLI와 모든 기본 스킬, Claude·Codex 커밋 훅입니다.

사용자 지정에서는 에이전트, 기본 스킬, 호스트별 훅, 추가 기능 순으로 고릅니다. 번호를 쉼표로 구분해 입력하세요. `Enter`는 표시된 선택 유지, `a`는 전체, `0`은 없음입니다. 에이전트는 한 개 이상 고릅니다. Claude는 `.claude/skills`, Codex와 Gemini는 공용 `.agents/skills`를 사용하므로 공유 경로의 스킬은 두 도구에서 모두 보일 수 있습니다.

충돌이 있으면 경로별로 [처리 방법](#기존-전역-설정이-있을-때)을 고릅니다. `d`가 표시된 곳에서 변경 내용을 확인할 수 있습니다. 적용 전 확인에서 `1`은 실행, `2`는 처음부터 다시 선택, `q`는 취소입니다. 확인 전에 입력이 끊어져도 적용하지 않습니다. 설치 후 자동 진단이 실패하면 기본 설치는 유지됩니다. `make doctor`로 원인을 확인하세요.

다음 `make install`에서는 기기에 저장한 선택을 사용합니다. 변경할 항목이 없으면 질문 없이 진단합니다. **`make configure`**는 터미널에서 선택 화면을 다시 엽니다. 이전에 유지한 경로를 다시 검토할 때는 해당 번호를 고릅니다. `Enter`는 기존 선택을 보존합니다. 기존 managed 설치는 처음 대화형으로 적용할 때 설치 기록을 버전 2로 갱신합니다. 이후에는 Python 3.9 이상과 이 형식을 지원하는 설치기가 필요합니다. legacy 설치는 복원 미리보기가 표시되면 [이행 절차](designs/install-layouts.md#이행과-제거)를 따릅니다.

### 추가 기능

사용자 지정에서 선택한 기능만 기본 설치 후에 따로 미리봅니다. [Claude MCP 서버](mcp-servers.md#기기별-제외)는 서버별 포함 여부를 정합니다. [외부 스킬](external-skills.md)은 호스트 하나와 원하는 스킬, 목적지와 기록 경로를 고릅니다. 기본 디렉터리가 없으면 만들기 전에 물어봅니다.

적용 질문에서 `y`를 입력해야 변경을 시작합니다. 기본 응답은 건너뛰기입니다. 미리보기 이후 서버 명령, 외부 스킬의 고정 버전이나 설치 대상이 바뀌면 적용을 중단합니다. 다시 선택해 새 계획을 검토하세요. 취소하거나 실패해도 기본 설치와 먼저 적용된 항목은 남습니다. 해당 도구의 기록으로 상태를 확인하고 개별 관리하세요. 재설치가 이 작업을 자동 반복하지 않습니다.

별도 프로필을 쓴다면 경로를 확인하세요. 설치기와 `make doctor`의 링크·훅 검사는 홈의 `.claude`, `.codex`, `.gemini`를 사용합니다. [Claude Code의 `CLAUDE_CONFIG_DIR`](https://code.claude.com/docs/en/env-vars)이나 [Codex의 `CODEX_HOME`](https://developers.openai.com/codex/guides/agents-md)을 다른 디렉터리로 지정하면 호스트가 읽는 파일이 다를 수 있습니다. [MCP 명령과 진단](mcp-servers.md#설정-파일-선택)은 `CLAUDE_CONFIG_DIR`를 따릅니다.

### 설치 후 확인

`make doctor`는 실제 설치 원본을 기준으로 지침·설정·스킬·훅의 연결 상태를 검사합니다. [전역 MCP 서버](mcp-servers.md)를 적용한 기기에서는 선언과 실제 서버의 차이도 실패로 보고하며, Python이 3.11보다 낮으면 이 점검만 건너뜁니다. 호스트가 실제로 읽고 실행했는지까지 검사하지는 않습니다. Codex에서는 `/hooks`로 커밋 훅을 검토하고 신뢰해야 실행됩니다. [훅 동작과 예외](../agents/hooks/README.md)

전역 설치 후에는 대상 프로젝트에서 에이전트를 실행합니다. 프로젝트마다 다시 링크를 설치할 필요는 없습니다. 로컬 지침이 필요하면 [프로젝트 준비 안내](project-readiness.md)를 사용합니다.

## 기존 전역 설정이 있을 때

설치 기록에 없는 기존 항목은 같은 원본을 가리키는 링크라도 직접 처리 방법을 고릅니다. 한 경로를 교체해도 다른 충돌의 처리 방식은 바뀌지 않습니다.

| 충돌 대상 | 유지 | 병합 | 백업 후 교체 |
| --- | --- | --- | --- |
| 호스트 지침 `CLAUDE.md`, `AGENTS.md`, `GEMINI.md` | 내 지침만 사용 | 개인 문서 뒤에 갱신 가능한 [관리 영역](#지침을-함께-쓰기) 추가 | 생성된 `dist/` 파일에 연결 |
| 같은 이름의 기본 스킬 | 기존 경로 유지 | 폴더 내용은 합치지 않음 | 스킬 검색 경로 밖에 백업 후 연결 |
| Claude `settings.json`, Codex `hooks.json` | 이 기기에서 해당 훅을 등록·진단 대상에서 제외 | `hooks.PreToolUse`에 빠진 커밋 검사만 추가 | **파일 전체**를 최소 훅 설정으로 교체. 다른 설정은 백업에만 남음 |
| 공통 `~/.agents/rules`, `hooks`, `templates` | 취소 후 기존 경로 정리 | 지원하지 않음 | 필요한 공통 원본에 연결 |

훅 파일이 없으면 최소 설정을 만들고, 이미 같은 등록이 있으면 그대로 둡니다. 손상된 JSON, 중복된 키나 모호한 훅은 유지하거나 취소할 수 있습니다. 수정 대상의 부모 디렉터리나 설정 경로가 심볼릭 링크이면 중단합니다. 훅 선택을 해제해도 사용자가 직접 등록한 명령은 남습니다.

### 자동화와 직접 실행

표준 입력이나 출력이 터미널이 아닌 `make install`과 `./tooling/scripts/install.sh --global`은 질문을 하지 않습니다. 저장한 선택을 적용하고, 승인하지 않은 링크 충돌이 있으면 쓰기 전에 중단합니다. 새 설정 파일만 만들고 기존 JSON은 그대로 둡니다. 누락된 훅을 병합할 때는 터미널에서 `make install`을 실행하세요. `--interactive`와 `--configure`는 `--dry-run`, `--force`, `--include`, `--exclude` 또는 프로젝트 설치와 함께 쓸 수 없습니다.

### 유지할 항목 고르기

```bash
./tooling/scripts/install.sh --dry-run --global
# 충돌 목록에서 유지할 경로를 고른 뒤 같은 옵션으로 다시 미리보기
./tooling/scripts/install.sh --dry-run --global --force \
  --exclude .claude/CLAUDE.md --exclude .claude/skills/usage-guide
./tooling/scripts/install.sh --global --force \
  --exclude .claude/CLAUDE.md --exclude .claude/skills/usage-guide
make doctor
```

- `--exclude`는 홈 기준 상대 경로나 절대 경로를 받고 여러 번 쓸 수 있습니다. 대상은 호스트 지침과 dotagents 스킬의 링크입니다. 스킬은 Claude용(`.claude/skills/<이름>`)과 공유(`.agents/skills/<이름>`) 경로를 따로 지정합니다.
- 이미 설치된 경로를 제외할 때는 `--dry-run`에서 제거할 관리 링크와 복원할 백업 경로를 확인할 수 있습니다. 설치 후 직접 바꾼 파일은 그대로 두며, 이전 백업이 있으면 보관 위치를 표시합니다.
- `--force`는 제외하지 않은 **모든 링크 충돌**을 백업 후 교체합니다. 기존 JSON은 교체하지 않습니다.
- 스킬 백업은 호스트의 스킬 검색 경로 밖에 보관합니다. 재설치할 스킬의 이전 백업을 옮기는 경우 미리보기에 경로가 표시됩니다. [백업 위치와 복원 규칙](designs/install-layouts.md#기록과-진단)
- 선택은 이 기기에 기록되어 이후 재설치에 옵션 없이도 적용됩니다. 미리보기는 기록하지 않습니다. `make doctor`는 제외한 항목을 `excluded:`로 표시하고 실패로 보지 않습니다.
- `--include <경로>`로 되돌립니다. 그 경로에 파일이 있으면 다시 충돌하므로 먼저 검토합니다. 에이전트 선택이나 병합을 변경하려면 `make configure`를 사용합니다.

제외한 지침 파일에는 dotagents의 공통 규칙이 들어가지 않습니다. 스킬과 커밋 훅은 그대로 동작합니다.

### 지침을 함께 쓰기

터미널에서 병합을 선택하면 UTF-8 일반 파일을 백업하고 `<!-- dotagents:begin … -->`과 `<!-- dotagents:end -->` 사이에 공통 지침을 넣습니다. 개인 내용은 표시 바깥에 적으세요. 다음 `make install`에서 관리 영역만 갱신합니다. 영역 안을 직접 고쳤거나 표식이 손상되면 자동으로 덮어쓰지 않습니다. `make configure`에서 확인한 뒤 현재 파일을 보존할 수 있습니다.

호스트의 가져오기 기능을 직접 사용하려면 다음 방법도 있습니다.

| 호스트 | 방법 |
| --- | --- |
| Claude Code, dotagents 지침을 기본으로 | `--force`로 교체한 뒤 백업된 기존 지침에서 유지할 내용을 `~/.claude/rules/` 아래 Markdown 파일로 옮깁니다. 이 디렉터리의 규칙은 모든 프로젝트에서 함께 로드됩니다. |
| Claude Code, 내 지침을 기본으로 | `.claude/CLAUDE.md`를 제외해 유지하고, 그 파일에 `@<체크아웃 절대 경로>/dist/claude/CLAUDE.md` 한 줄을 추가해 생성된 지침을 불러옵니다. 체크아웃을 옮기면 이 줄을 직접 고칩니다. |
| Codex | 전역에서 `AGENTS.override.md`, `AGENTS.md` 순으로 처음 발견한 내용이 있는 파일 하나를 읽습니다. 기존 override 파일이 비어 있지 않으면 설치한 `AGENTS.md`가 적용되지 않습니다. 필요한 내용은 사용자 소유 파일 하나에 직접 합칩니다. |
| Gemini CLI | `--exclude .gemini/GEMINI.md`로 기존 지침을 유지합니다. `dist/gemini/GEMINI.md`를 `~/.gemini/` 아래 빈 이름(예: `dotagents.md`)으로 복사하고, 기존 지침에 `@./dotagents.md`를 한 줄 추가합니다. 원본 갱신 후에는 사본도 갱신합니다. [Gemini CLI import 문법](https://geminicli.com/docs/reference/memport/) |

두 지침이 서로 다른 말을 하면 호스트가 어느 쪽을 따를지 정해져 있지 않으므로 겹치는 내용은 한쪽에서 지웁니다. Claude Code의 Cowork 데스크톱 세션은 심볼릭 링크인 `~/.claude/CLAUDE.md`와 작업 디렉터리 밖을 가리키는 import를 읽지 않습니다. [Claude Code 메모리 문서](https://code.claude.com/docs/en/memory) · [Codex AGENTS.md 안내](https://developers.openai.com/codex/guides/agents-md)

호스트가 실제로 읽은 내용은 해당 세션에서 확인합니다. Gemini CLI에서는 `/memory reload` 후 `/memory show`로 두 지침이 모두 들어갔는지 확인할 수 있습니다. [Gemini CLI 전역 지침과 메모리 명령](https://geminicli.com/docs/cli/gemini-md/)

## 갱신과 원본 이동

| 변경 | 반영 방법 |
| --- | --- |
| 공통 규칙·호스트 지침 어댑터 수정 | `make build`로 생성본 갱신. 병합한 지침은 `make install`로 반영 |
| 기존 스킬·훅 원본 수정 | 라이브 링크에 즉시 반영. 별도 빌드 불필요 |
| 스킬 추가·제거, 설치 경로 변경 | 미리보기 후 재설치 |
| 저장소 위치 이동 | 새 위치의 주 체크아웃에서 재설치 |
| managed 설정 예제 변경 | `make install`로 누락된 등록 확인. 기존 등록의 다른 속성은 직접 검토 |
| 이 기기에서 사용할 항목 변경 | `make configure` 또는 [명시적 옵션](#유지할-항목-고르기) |
| 전역 MCP 서버 선언 수정 | 재설치와 무관. [미리보기 후 적용](mcp-servers.md#미리보기와-적용) |

재설치도 `make install-dry`로 미리 본 뒤 `make install`로 적용합니다. 실제 홈에서 linked worktree나 다른 브랜치를 설치하려 하면 중단하고, dry-run에서는 경고만 표시합니다.

설치기는 연결할 원본 파일·디렉터리를 먼저 확인하고 기존 기록에 있는 관리 링크를 새 원본으로 갱신합니다. 기존 링크가 checkout 안을 가리켜도 기록이 없으면 충돌로 표시하며, `--force`로 교체하면 그 링크를 백업합니다. 설치 목록에서 빠진 항목은 이전 원본을 가리키는 링크만 정리하고 기록된 백업을 복원합니다. 이 정리 과정에서 사용자가 바꾸거나 지운 대상의 기록과 백업 경로는 이후에 복구할 수 있도록 유지합니다. 충돌한 호스트 지침과 스킬은 `--exclude`로 유지할 수 있습니다. 교체할 충돌은 `--force`로 백업합니다. 스킬 추가·제거의 원본 수정 절차는 [스킬 관리](../agents/skills/README.md)를 따릅니다.

## 제거

```bash
./tooling/scripts/uninstall.sh --dry-run --global
./tooling/scripts/uninstall.sh --global
```

프로젝트에 공통 파일을 직접 링크한 경우에는 다음 명령을 사용합니다.

```bash
./tooling/scripts/uninstall.sh --dry-run --project /path/to/project
./tooling/scripts/uninstall.sh --project /path/to/project
```

설치와 제거 모두 `--global`과 `--project`를 함께 지정할 수 없습니다. 제거 미리보기는 삭제할 링크, 복원하거나 보관할 백업, 변경되어 건너뛸 대상을 구분해 보여 줍니다. 기록된 백업이 사라졌다면 적용 전에 원본을 확인하세요.

기록에 있고 현재도 같은 원본을 가리키는 링크만 제거합니다. 백업은 대상 경로가 비어 있을 때 복원합니다. 백업이 대상을 잃은 심볼릭 링크인 경우에도 링크를 복원합니다. 바뀌거나 사라진 대상은 기록과 함께 남겨 확인할 수 있게 합니다. 과거 legacy 설치의 기록만 예외로, 이런 대상을 그대로 두고 행을 내려놓습니다. [이행과 제거](designs/install-layouts.md#이행과-제거) 백업 복원 명령이 실패하면 제거도 실패를 알리고 남은 대상을 기록합니다. 오류 원인을 해결한 뒤 같은 제거 명령을 다시 실행합니다.

제거 중 `Removal interrupted`가 표시되면 같은 제거 명령을 다시 실행합니다. 이미 복원된 파일은 그대로 두고 기록에 남은 항목부터 처리합니다.

`backup restoration pending`이 표시되면 백업 경로와 복원할 위치를 확인합니다. 복원할 위치에 다른 파일이나 링크가 생겼다면 안전한 곳으로 옮긴 뒤 같은 제거 명령을 다시 실행합니다. [복원 대기 기록](designs/install-layouts.md#기록과-진단)

대화형 설치에서 추가한 훅과 지침 영역은 제거합니다. 교체·병합 후 그대로인 파일은 백업에서 복원합니다. 나중에 개인 설정을 바꿨다면 식별되는 추가분만 제거하고 백업을 남깁니다. 전체 교체 후 새 설정을 추가했다면 표시된 백업에서 필요한 이전 설정을 확인하세요. 수정한 관리 영역, 새로 만든 JSON 파일과 공유 디렉터리, 외부 스킬은 남습니다. 직접 등록했거나 예전 설치에서 이미 있던 훅은 필요에 따라 직접 정리합니다. [제거 후 남는 항목](designs/install-layouts.md#이행과-제거)

전역 MCP 서버에는 별도 적용 기록이 있습니다. 함께 지우려면 체크아웃을 지우기 전에 [MCP 서버 제거](mcp-servers.md#제거)를 실행합니다.

## 기록과 문제 확인

- 전역 설치 기록: `${XDG_STATE_HOME:-$HOME/.local/state}/dotagents/install.tsv`
- `install.tsv.meta.tsv`는 같은 위치에 있으며 설치 원본과 대화형 선택, 병합·복원 기록을 담습니다.
- managed 제외 기록: 같은 위치의 `install.tsv.excluded.tsv`. 유지하기로 한 항목이 있을 때만 있습니다.
- 전역 MCP 서버 적용 기록: 같은 위치의 `mcp-servers.json`. 설치 기록과 별개이며 [전역 MCP 서버 안내](mcp-servers.md#소유권과-충돌)가 소유합니다.
- 프로젝트 링크 설치 기록: `<project>/.dotagents-install.tsv`. 대상과 백업을 프로젝트 상대 경로로 기록하므로 디렉터리 이동 후 새 위치에서 갱신하거나 제거할 수 있습니다. 이전 절대 경로 기록도 기존 설치 항목에서 프로젝트 루트를 식별해 현재 위치에 적용합니다.

| 증상 | 확인할 내용 |
| --- | --- |
| 설치 기록 없이 `~/.agents` 링크가 끊어짐 | 링크 목적지와 이전 백업을 확인하고, 설치 전에 공유 경로를 실제 디렉터리로 준비합니다. |
| 링크 원본이 없거나 이동됨 | 체크아웃을 복원하거나 새 위치에서 재설치 |
| `cannot acquire installation lock`이 표시됨 | 같은 설치 기록을 사용하는 다른 설치·제거가 끝난 뒤 다시 미리봅니다. 계속 실패하면 기록 디렉터리의 쓰기 권한과 [남은 잠금 확인 절차](designs/install-layouts.md#기록과-진단)를 확인합니다. |
| 기존 파일·공유 디렉터리와 충돌 | dry-run에서 대상과 소유권 확인 후 [항목별 유지·교체](#기존-전역-설정이-있을-때) 선택 |
| 제거 후 `final removal cleanup pending`이 표시됨 | 같은 홈에서 `./tooling/scripts/uninstall.sh --global`을 다시 실행해 남은 기록을 정리합니다. |
| managed 기록 일부가 없거나 손상됨 | `install.tsv`와 추가 기록, 제외 기록을 대조합니다. 버전 2에서 제외 목록만 누락되면 `install.tsv.meta.tsv`의 `choices` 안에 있는 `excluded` 상대 경로를 확인합니다. `target_root` 기준 절대 경로를 `install.tsv.excluded.tsv`에 한 줄씩 복원한 뒤 미리봅니다. 링크 기록과 겹치는 경로가 있으면 먼저 원본과 백업을 확인합니다. |
| 링크는 정상이지만 훅이 실행되지 않음 | 호스트의 설정 로딩과 Codex 훅 신뢰 상태 확인 |

설치 도중 일반 오류나 HUP·INT·TERM으로 중단되면 바뀐 링크·백업·설치 기록을 복구합니다. 복구에 실패하면 수동 처리에 필요한 경로를 남깁니다. SIGKILL·전원 차단과 제거 도중의 일괄 복구는 보장하지 않습니다. managed 설정 생성과 기록의 상세 실패 정책은 [설치 설계](designs/install-layouts.md)에 있습니다.

## 새 컴퓨터에서 복원

저장소를 사용할 위치에 clone하고 [필요한 도구](#필요한-도구)를 준비합니다. 개인 백업에서 Claude·Codex 설정을 복원할 경우 설치 전에 복원하고 [managed 설치](#managed-설치)의 미리보기, 설치, 진단 순서를 따릅니다.

로그인·인증값은 새 컴퓨터에서 별도로 준비합니다. 유지하기로 한 항목의 선택은 기기마다 기록하므로 새 컴퓨터에서 다시 지정합니다. [외부 스킬](external-skills.md), [전역 MCP 서버](mcp-servers.md), [개발 환경 프로필](../environment/README.md)은 각각 선택해 적용합니다. 전체 검증은 [유지보수 안내](../tooling/README.md#검증)를 따릅니다.
