# 전역 MCP 서버 관리

[문서 목록](README.md) · [레지스트리와 잠금](../agents/registry/README.md) · [외부 연동](../agents/integrations/README.md)

`tooling/scripts/mcp-servers.sh`는 [mcp.toml](../agents/registry/mcp.toml)에 선언한 MCP 서버를 Claude Code의 사용자 범위에 맞춘다. 사용자 범위의 서버는 모든 프로젝트에서 켜지는 전역 서버다. 기본 전역·프로젝트 설치와 별개이며 **`--apply`를 붙일 때만 변경**한다. 저장소 루트에서 실행하고 Bash와 **Python 3.11 이상**을 준비한다. 서버를 추가·교체·제거할 때는 `claude` CLI도 필요하다.

한 프로젝트에만 필요한 서버는 여기에 선언하지 않고 그 프로젝트의 `.mcp.json`에 둔다. 이 명령은 프로젝트 파일을 만들거나 읽지 않는다. 같은 이름의 서버가 프로젝트와 사용자 범위에 함께 있으면 Claude Code는 프로젝트 쪽 정의 전체를 사용한다. [범위와 우선순위](https://code.claude.com/docs/en/mcp#scope-hierarchy-and-precedence)

## 선언

```toml
[[servers]]
id = "example-server"
hosts = ["claude"]
source = "https://github.com/example/example-server"
license = "MIT"
command = "npx"
args = ["-y", "example-server@1.2.3"]
env = ["EXAMPLE_API_KEY"]
```

| 필드 | 내용 |
|---|---|
| `id` | 호스트에 등록할 서버 이름. 소문자 영문·숫자와 단일 구분 하이픈 |
| `hosts` | 적용할 호스트. 현재 `claude`만 지원 |
| `source`, `license` | 검토한 출처의 HTTPS 주소와 라이선스. 명령이 내려받거나 검증하지는 않음 |
| `command`, `args` | 서버를 실행하는 명령과 인자. `args`는 생략 가능 |
| `env` | 서버에 넘길 환경 변수의 이름 목록. 생략 가능 |

표에 없는 키, 중복 ID, 지원하지 않는 호스트, 이름 형식이 아닌 `env` 항목이 있으면 선언을 읽는 `list`, `sync`와 적용한 기기의 `status`가 변경 전에 실패한다. 실행 버전은 `command`와 `args`가 정한다. `@latest`처럼 버전을 고정하지 않은 선언은 서버 패키지가 바뀌어도 이 저장소에서 차이로 드러나지 않는다.

```bash
./tooling/scripts/mcp-servers.sh list
```

`list`는 선언한 ID, 호스트, 실행 명령, 환경 변수 이름, 출처를 출력한다. 호스트의 실제 상태는 읽지 않는다.

## 미리보기와 적용

```bash
./tooling/scripts/mcp-servers.sh sync --host claude
./tooling/scripts/mcp-servers.sh sync --host claude --apply
```

`sync`는 선언, 적용 기록, 호스트 설정을 비교해 서버별 계획을 출력한다. `--apply`가 없으면 호스트 CLI를 호출하지 않고 설정과 기록도 바꾸지 않는다. `--dry-run`도 같은 미리보기다.

| 계획 | 뜻 | 적용할 때 하는 일 |
|---|---|---|
| `add` | 선언했지만 호스트에 없음 | `claude mcp add-json -s user`로 추가 |
| `update` | 적용한 뒤 선언이 바뀜 | 제거한 다음 새 정의로 추가 |
| `record` | 선언과 같은 정의의 서버가 이미 있음 | 호스트 설정은 그대로 두고 적용 기록에 올려 관리 대상으로 삼음 |
| `remove` | 선언에서 빠졌고 적용한 그대로 남아 있음 | `claude mcp remove -s user`로 제거 |
| `release` | 선언에서 빠졌고 적용한 뒤 사용자가 바꿈 | 서버는 그대로 두고 적용 기록에서만 내려놓음 |
| `forget` | 선언에서 빠졌고 호스트에도 없음 | 적용 기록만 정리 |
| `exclude` | 이 기기에서 제외하기로 함 | 적용 기록에 선택을 남김. 호스트는 그대로 |
| `include` | 제외를 되돌림 | 적용 기록에서 선택을 지움. 그 서버는 같은 실행에서 다른 선언과 같은 규칙으로 처리 |
| `ok` | 선언, 기록, 호스트가 일치 | 변경 없음 |

이미 제외해 둔 서버는 계획이 아니라 `excluded:` 줄로 표시한다. 변경은 새로 시작하는 Claude Code 세션부터 보인다. 실행 중인 세션은 시작할 때 읽은 서버를 계속 사용한다.

## 기기별 제외

```bash
./tooling/scripts/mcp-servers.sh sync --host claude --exclude playwright
./tooling/scripts/mcp-servers.sh sync --host claude --exclude playwright --apply
```

선언한 서버 가운데 이 기기에 맞추지 않을 서버를 `--exclude <ID>`로 고른다. 같은 이름으로 직접 넣어 둔 서버를 유지할 때, 선언한 서버의 일부만 받을 때 쓴다. `sync`에서만 받고 여러 번 지정할 수 있다.

- 제외한 서버는 추가·교체·기록·제거하지 않는다. 호스트에 같은 이름의 서버가 있으면 정의가 같든 다르든 그대로 둔다.
- 이 명령이 적용했던 서버를 제외하면 호스트에 남기고 적용 기록에서만 내려놓는다(`release`). 호스트에서도 지우려면 `claude mcp remove -s user <ID>`를 직접 실행한다.
- 선택은 `--apply`에서 적용 기록에 남고, 이후의 `sync`·`status`·`make doctor`가 옵션 없이도 따른다. 선언에서 빠진 ID의 선택도 기록에 남아, 같은 ID가 다시 선언되면 계속 제외된다.
- `--include <ID>`로 되돌린다. 그 뒤에는 다른 선언과 같은 규칙을 따르므로, 정의가 다른 서버가 남아 있으면 다시 충돌한다.
- 선언하지 않은 ID의 `--exclude`, 제외하지 않은 ID의 `--include`, 같은 ID의 동시 지정은 변경 전에 거부한다.

기존 서버를 버리고 선언한 서버로 바꾸려면 직접 지운 뒤 적용한다. 이 명령은 적용 기록에 없는 서버를 지우지 않는다. 그 정의에 들어 있을 수 있는 값을 백업하지 않고는 되돌릴 수 없기 때문이다.

```bash
claude mcp remove -s user playwright
./tooling/scripts/mcp-servers.sh sync --host claude --apply
```

설치와 MCP를 포함한 구성요소별 선택은 [기존 전역 설정이 있을 때](install.md#기존-전역-설정이-있을-때)에 정리되어 있다.

## 소유권과 충돌

적용 기록은 `${XDG_STATE_HOME:-$HOME/.local/state}/dotagents/mcp-servers.json`이다. 적용한 서버의 이름과 정의, 이 기기에서 제외한 서버의 ID, 대상 설정 파일의 경로를 담는다. 이 명령은 기록에 있고 호스트의 정의가 기록과 같은 서버만 고치거나 지운다.

- 선언하지도 기록하지도 않은 서버는 건드리지 않고 `note:`로 이름만 알린다.
- `record`로 기록한 서버는 그때부터 이 명령이 추가한 서버와 똑같이 다룬다. 이후 선언에서 빼거나 `remove`를 실행하면 호스트에서 제거된다. 직접 넣어 둔 서버를 계속 따로 관리하려면 적용 전에 그 서버를 [제외](#기기별-제외)하거나 선언과 다른 이름을 쓴다.
- 충돌은 선언한 이름에서만 생긴다. 이름이 같은데 정의가 다르고 기록이 없는 서버, 적용한 뒤 사용자가 바꾼 서버가 `conflict:`로 표시된다. 충돌이 하나라도 있으면 `sync`는 미리보기와 적용 모두 아무것도 바꾸지 않고 종료 코드 1로 끝난다. 기기의 서버를 유지하려면 `--exclude <ID>`로 [제외](#기기별-제외)하고, 선언한 서버로 바꾸려면 `claude mcp remove -s user <ID>`로 지운 뒤 다시 실행한다. 모든 기기에 해당하는 변경이면 선언을 고친다.
- 정의는 `command`, `args`, `env`의 이름으로 비교한다. 호스트 항목에 그 밖의 필드가 있거나 `env`에 `${NAME}` 참조가 아닌 값이 있으면 같은 서버로 보지 않는다. 그 값은 출력하지 않는다.

## 환경 변수

선언에는 변수의 이름만 적는다. 적용하면 호스트 설정에 `"NAME": "${NAME}"` 참조로 기록되고, Claude Code가 서버를 시작할 때 자신의 환경에서 값을 채운다. 값은 저장소, 적용 기록, 명령 출력 어디에도 남지 않는다.

Claude Code를 시작하는 셸에서 그 변수를 내보내야 한다. 변수가 없으면 Claude Code는 `claude mcp list`와 `/mcp`에 경고를 표시하고 서버에는 `${NAME}` 문자열을 그대로 넘긴다. [환경 변수 확장](https://code.claude.com/docs/en/mcp#environment-variable-expansion-in-mcp-json)

## 설정 파일 선택

대상 파일은 Claude Code CLI와 같은 규칙으로 고르고 계획 첫 줄의 `config:`로 알린다.

| 환경 | 대상 |
|---|---|
| 기본 | 홈의 `.claude.json` |
| `CLAUDE_CONFIG_DIR` 설정 | 그 디렉터리의 `.claude.json` |
| 설정 디렉터리(`CLAUDE_CONFIG_DIR` 또는 `~/.claude`)에 예전 형식의 `.config.json`이 있음 | 그 `.config.json` |

적용 기록에는 그때 선택한 파일의 실제 경로가 저장된다. `CLAUDE_CONFIG_DIR`를 바꾸거나 기존 경로에 다른 프로필로 가는 심볼릭 링크를 두면, 기록된 경로와 새 대상 경로를 알리고 중단한다. 홈에 다른 설정 파일이 함께 있으면 `note:`로 알린다. 다른 파일을 읽는 세션은 여기서 적용한 서버를 받지 않으므로, Claude Code를 시작하는 셸마다 `CLAUDE_CONFIG_DIR`가 같은지 확인한다. `CLAUDE_CODE_CUSTOM_OAUTH_URL`이 설정된 환경은 지원하지 않는다. CLI가 설정 파일 이름을 달리할 수 있는데 그 동작을 확인하지 못했으므로, `sync`와 적용한 기기의 `status`·`remove`가 변경 전에 중단한다.

## 점검

```bash
./tooling/scripts/mcp-servers.sh status --host claude
make doctor
```

`status`는 읽기 전용이다. 이 기기에 적용한 적이 없으면 `skip:` 한 줄과 종료 코드 0으로 끝난다. 적용한 뒤에는 일치하는 서버를 `ok:`, 선언과 달라 적용이 필요한 서버를 `pending:`, 충돌을 `conflict:`로 알리고 차이가 있으면 종료 코드 1이다. 제외한 서버는 `excluded:`로 알리며 차이로 보지 않는다.

`make doctor`도 같은 점검을 실행한다. 전역 설치가 있으면 설치 원본의 선언을, MCP만 적용한 기기에서는 현재 체크아웃의 선언을 사용한다. `DOTAGENTS_MCP_FILE`로 선언을 직접 지정할 수 있다. 다른 체크아웃의 선언에서 차이를 발견하면 미리보기 명령에 해당 경로를 표시한다. Python 3.11 이상이 필요하며 이전 버전에서는 이 점검을 건너뛴다.

서버가 실제로 시작되고 연결되는지는 확인하지 않으므로 `claude mcp list`나 세션의 `/mcp`로 따로 확인한다.

## 제거

```bash
./tooling/scripts/mcp-servers.sh remove --host claude
./tooling/scripts/mcp-servers.sh remove --host claude --apply
```

`remove`는 적용 기록을 기준으로 하므로 선언 파일이 없어도 동작한다. 적용한 그대로인 서버는 호스트에서 제거하고, 사용자가 바꾼 서버는 호스트에 남긴 채 기록에서만 내려놓는다. 제외 선택도 함께 끝나며 계획에 `include`로 표시된다. 제외했던 서버는 호스트에 그대로 남는다. 끝나면 적용 기록 파일이 남지 않는다. 전역 설치의 [제거](install.md#제거)는 MCP 서버를 건드리지 않는다.

## 실패 처리

- 선언 형식 오류, 손상된 적용 기록, 읽을 수 없는 호스트 설정, 충돌은 변경 전에 중단한다.
- 충돌로 중단된 실행은 함께 지정한 제외 선택도 기록하지 않는다. `sync --apply`는 호스트 명령을 실행하기 전에 제외 선택을 기록하고 해당 서버의 소유권을 내려놓는다. `remove --apply`는 모든 호스트 작업을 마쳤을 때 제외 선택을 지운다. 어느 쪽이 실패해도 다음 실행에서 제외한 서버를 보존한다.
- 적용은 서버 하나씩 진행하고 추가를 먼저 실행한다. 서버마다 직전에 호스트 설정을 다시 읽어, 계획을 세운 뒤 누군가 그 서버를 바꿨으면 건드리지 않고 중단한다. 호스트 설정 파일은 잠그지 않으므로 다시 읽은 직후의 변경까지 막지는 못한다.
- CLI로 추가하거나 제거하기 직전에 대상 파일 경로를 다시 확인한다. 실행 중 예전 형식의 `.config.json`이 생기거나 설정 디렉터리의 심볼릭 링크가 바뀌어 다른 파일이 선택되면 다음 CLI 호출 전에 중단한다.
- 호스트 명령이 실패하면 그 자리에서 멈춘다. 이미 끝난 서버는 기록되어 있고, 다시 실행하면 남은 서버만 진행한다. 교체 도중 추가가 실패한 서버는 기록에 남아 `pending:`으로 보고되며 다음 적용에서 추가된다.
- 호스트 CLI의 출력은 설정 내용을 인용할 수 있어 보여 주지 않는다. 대신 실패한 명령을 그대로 출력하므로 직접 실행해 원인을 확인한다. 120초 안에 끝나지 않는 호스트 명령은 종료시키고 실패로 처리한다.
- 호스트 명령이 성공했는데 대상 설정 파일에 변화가 없으면 기록하지 않고 중단한다. CLI가 다른 설정 파일에 썼다는 뜻이므로 `CLAUDE_CONFIG_DIR`를 확인한다. 호스트가 서버를 선언과 다른 형태로 저장한 경우에도 기록하지 않고 중단하며, 그 서버는 다음 실행에서 충돌로 표시된다.
- 종료 요청(SIGTERM, SIGHUP)은 호스트 명령 밖에서는 바로 처리한다. 서버 하나를 적용하는 중이면 그 서버의 호스트 명령과 기록을 마친 뒤 처리하고 다음 서버로 넘어가지 않는다. Ctrl-C는 호스트 CLI에도 전달되므로 그 서버의 반영 여부를 다음 미리보기로 확인한다.
- 같은 상태 디렉터리의 동시 실행은 `.mcp-servers.lock`으로 거부한다. 강제 종료로 잠금이 남았으면 실행 중인 명령이 없는지 확인한 뒤 지운다.

## 범위와 검증

Claude Code 사용자 범위의 로컬 프로세스(stdio) 서버만 다룬다. HTTP·SSE 서버와 인증 헤더, 플러그인이 제공하는 서버, 프로젝트 범위는 대상이 아니다. Codex의 MCP는 사용자 소유 `~/.codex/config.toml`에 둔다. [Codex 설정](../agents/adapters/codex/README.md)

공식 문서는 사용자 범위 서버가 `~/.claude.json`에 저장된다고만 설명하며, 파일 안에서의 위치와 예전 형식 파일의 우선 규칙은 관찰한 동작이다. 그래서 파일은 비교와 확인에만 읽고 변경은 호스트 CLI에 맡기며, 변경할 때마다 다시 읽어 결과를 확인한다. 이 근거와 버린 대안은 [ADR 0006](decisions/0006-global-mcp-servers.md)에 있다.

`tooling/tests/mcp_servers_test.sh`는 임시 홈과 `claude` 대역으로 다음을 검사하며 `make check`에 포함된다. 네트워크와 실제 CLI는 사용하지 않는다.

- 선언 형식 검사, 미리보기와 진단의 무변경, 적용과 재실행
- 같은 정의의 기존 서버 기록, 관리하지 않는 서버와 사용자 변경 보존, 충돌 시 전체 중단
- 선언 변경에 따른 교체, 선언에서 빠진 서버의 제거·내려놓기·기록 정리, 환경 변수 참조와 값 비노출
- 기기별 제외로 충돌 해소, 선택의 기록과 재실행, 적용했던 서버 내려놓기, 되돌리기, 잘못된 지정 거부, 호스트 실패 뒤 선택 유지
- 호스트 명령 실패 뒤 재개, 실행 도중 바뀐 서버 보존, 호스트 출력 비노출, 종료 요청과 시간 초과
- 설정 파일 선택과 `CLAUDE_CONFIG_DIR` 불일치, 다른 파일이나 다른 형태로 저장된 경우의 중단, 잠금 경합

대역은 Claude Code 2.1.336에서 관찰한 동작을 따른다. 같은 이름의 추가와 없는 이름의 제거는 실패하고, 전달한 JSON은 그대로 저장되며, 예전 형식의 `.config.json`이 있으면 그 파일에 쓴다. 검증할 때는 `DOTAGENTS_HOME`으로 격리된 홈을, `DOTAGENTS_MCP_FILE`로 다른 선언 파일을, `CLAUDE_BIN`으로 다른 CLI를 지정할 수 있다.
