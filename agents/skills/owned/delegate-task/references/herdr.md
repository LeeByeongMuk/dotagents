# Herdr 전용 패널에서 한 작업 맡기기

사용자가 Herdr와 외부 제공자, 작업 디렉터리 접근, 전달할 자료를 허용한 경우에만 실행합니다. 새 패널의 CLI는 자기 계정과 권한으로 파일에 접근할 수 있습니다. 디렉터리 지정이나 읽기 전용 요청만으로 접근이 격리되지는 않습니다. 필요한 범위로 제한할 수 없다면 전송을 보류합니다.

## 준비와 미리보기

Python 3.9 이상과 [Herdr의 에이전트 명령](https://herdr.dev/tui/docs/agent-automation/), 대상 CLI가 필요합니다. 허용된 작업 디렉터리에서 시작하세요. 수정이 있는 독립 작업은 주 세션과 쓰기 범위가 겹치지 않게 분리합니다.

아래 예시의 경로는 Codex 전역 설치 기준입니다. 다른 설치에서는 현재 스킬의 `scripts/herdr_delegate.py` 경로를 사용하세요. 미리보기는 패널을 만들거나 모델에 연결하지 않습니다.

```sh
helper="$HOME/.agents/skills/delegate-task/scripts/herdr_delegate.py"
python3 -IB "$helper" --agent claude --task review --read-only
```

- `quick`은 조회, `standard`는 일반 구현, `complex`는 복잡한 문제, `review`는 고위험 검토용입니다. 실행할 CLI에서 모델과 추론 수준을 지원하는지 확인합니다.
- Claude Code는 작업에 따라 모델 별칭과 effort를 고릅니다. 두 값은 `--model`, `--effort`로 바꿀 수 있습니다.
- 읽기 전용 검토는 승인된 파일만 담은 별도 폴더에서 `--read-only`를 사용합니다. Claude Code의 `--restricted`와 `--safe-mode`를 사용하고 기본 도구는 `Read`, `Glob`, `Grep`으로 제한합니다. 명령 실행과 파일 수정이 필요한 작업에는 사용하지 마세요. 이 옵션은 전송할 자료를 선별하거나 사용자의 승인을 대신하지 않습니다. 지원하지 않는 CLI에서 옵션을 빼고 자동 재시도하지 않습니다.
- Antigravity CLI는 `--agent agy`와 함께 `agy models`에서 확인한 단일 모델 ID를 `--model`로 지정합니다. 여러 역할에 재위임하는 Orchestrator는 제외합니다. 모델이 지정한 effort를 지원하지 않으면 실행을 보류합니다.

## 전송과 확인

허용된 Herdr 세션 안에서 `HERDR_ENV=1`인지 확인합니다. 스크립트는 `HERDR_PANE_ID`에서 현재 작업공간을 확인하며 `HERDR_WORKSPACE_ID`가 있으면 두 값이 일치해야 합니다. 호출한 패널을 확인할 수 없으면 새 패널을 열기 전에 멈춥니다.

아래 명령에서 `--run`은 실제 패널 생성과 유료 모델 호출로 이어질 수 있습니다. 표준 입력으로 인쇄 가능한 한 줄(최대 8,192자)을 전달합니다. Herdr에 넘기는 명령 인자와 터미널 기록에 요청이 보일 수 있으므로 비밀값은 넣지 않습니다.

```sh
printf '%s\n' 'src/parser.py의 빈 입력 처리만 읽고 실패 조건과 해당 줄을 알려 주세요. 파일 수정과 명령 실행은 금지합니다.' |
  python3 -IB "$helper" --agent claude --task review --read-only --run
```

스크립트는 새 패널에 고유한 이름으로 CLI를 시작하고 대상과 준비 상태를 확인한 뒤 한 번만 전송합니다. 최대 120초간 응답 상태를 기다립니다. 출력의 `name` 값을 `name` 변수에 넣어 해당 패널의 결과만 읽습니다.

```sh
herdr agent read "$name" --source recent-unwrapped --lines 120
```

터미널에 표시된 답변과 잘림 여부를 확인합니다. [소켓 API](https://herdr.dev/tui/docs/socket-api/)로 확인할 때는 `result.read.text`를 봅니다. `idle`이나 `done`이어도 백그라운드 작업이 남을 수 있습니다. 요청에 대한 답, 실제 diff와 검증 근거를 대조하고 원문 전체를 전달하지 않습니다. 시간이 초과되거나 승인 창이 뜨면 표준 오류에 표시된 패널과 이름으로 상태를 확인합니다. 폴더 신뢰를 묻는 창은 사용자가 직접 판단합니다. 승인 대행, 자동 재전송, 다른 패널 조작은 하지 않습니다.
