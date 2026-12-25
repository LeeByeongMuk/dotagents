# Codex 설정

[문서 목록](../../../docs/README.md) · [설치 안내](../../../docs/install.md)

공통 지침과 커밋 훅은 전역 설치기가 연결합니다. 모델, 권한, MCP와 앱이 관리하는 설정은 사용자의 `~/.codex/config.toml`에 남겨두며 설치기가 덮어쓰지 않습니다. 커밋 훅의 동작과 신뢰 절차는 [훅 안내](../../hooks/README.md)가 원본입니다.

## 설정 예제 적용

[config.example.toml](config.example.toml)은 여러 작업을 나눠 진행하는 코드 검토와 구현에 맞춰 GPT-6.3 Astra와 `ultra`를 사용합니다. Ultra는 하위 에이전트를 활용하며 사용량이 늘 수 있습니다. 계정과 클라이언트마다 선택지가 다르므로 CLI의 `/model`에서 모델과 추론 수준을 확인하세요. [공식 모델 안내](https://learn.chatgpt.com/docs/models?surface=cli)

1. `~/.codex/config.toml`에서 첫 번째 표 헤더(`[...]`) 앞의 `model`과 `model_reasoning_effort` 값을 예제에 맞게 바꿉니다. 키가 없으면 그 위치에 추가합니다. `CODEX_HOME`을 지정했다면 그 디렉터리의 파일을 사용합니다.
2. 기존 권한, 서비스 티어, MCP와 앱 설정은 그대로 둡니다. 예제의 `service_tier`, `approval_policy`, `sandbox_mode`는 각각 별도 선택입니다. 인증값과 기기별 설정은 예제에 넣지 않습니다.
3. 새 CLI 세션에서 `/model`로 적용 결과를 확인합니다. 프로젝트의 `.codex/config.toml`이나 명령행 옵션이 사용자 설정을 재정의할 수 있습니다. 계획 모드는 `plan_mode_reasoning_effort`를 지정하지 않으면 자체 기본값을 사용합니다. [공식 설정 참조](https://learn.chatgpt.com/docs/config-file/config-reference)

## 간단한 작업용 CLI 프로필

기본 설정을 유지하면서 추론 수준만 바꾸려면 [quick.config.example.toml](quick.config.example.toml)을 `~/.codex/quick.config.toml`로 복사하고 다음처럼 실행합니다. 같은 이름의 파일이 이미 있으면 기존 내용을 먼저 확인합니다.

```sh
codex --profile quick
```

이 프로필은 모델과 권한을 상속하고 추론 수준만 `medium`으로 바꿉니다. Codex CLI 0.134.0 이상은 별도 `<이름>.config.toml` 파일을 읽으며, 기존 `config.toml` 안의 `[profiles.quick]`와 `profile = "quick"` 선택자는 지원하지 않습니다. 사용자 지정 `CODEX_HOME`을 쓰면 그 디렉터리에 프로필 파일을 둡니다. [공식 프로필 안내](https://learn.chatgpt.com/docs/config-file/config-advanced#profiles)

## 모델별로 새 세션 시작하기

[모델별 설정](models.toml)에서 모델 ID에 맞는 추론 수준과 첫 요청에 덧붙일 안내를 고를 수 있습니다. Python 3.11 이상이 필요합니다. 저장소 루트에서 다음 명령을 실행하면 Codex를 시작하지 않고 적용할 값을 JSON으로 보여 줍니다.

```sh
python3 tooling/scripts/codex-model.py --model gpt-6.3-astra
```

`--run`을 붙이면 현재 디렉터리에서 Codex CLI를 시작합니다. 다른 프로젝트에서 작업할 때는 그 디렉터리로 이동한 뒤 스크립트의 절대 경로를 사용하세요.

```sh
python3 tooling/scripts/codex-model.py --model gpt-6.3-astra --run --prompt "현재 변경에서 호환성이 깨질 수 있는 부분을 검토해 주세요."
```

| 설정 | 적용 범위 |
| --- | --- |
| `--model` | ID가 정확히 일치하는 항목만 사용합니다. 미등록 ID는 그대로 Codex에 넘기고, 생략하면 Codex의 모델 선택을 따릅니다. 두 경우 모두 모델별 설정을 덧붙이지 않습니다. |
| `effort` | 해당 세션에서 요청할 추론 수준입니다. 키를 지우면 기존 설정을 따릅니다. 실제 지원 여부는 CLI에서 확인하세요. |
| `guidance` | 첫 요청 앞에 붙이는 안내입니다. 내용이 있으면 실행할 때 `--prompt`가 필요합니다. 빈 문자열로 두거나 키를 지우면 생략합니다. |

모델 ID는 영문·숫자로 시작하고 `_`, `.`, `-`를 포함할 수 있습니다. `provider/model`이나 `name:tag`처럼 `/`와 `:`로 구분한 각 부분에도 같은 규칙을 적용합니다. 요청이 `--help`처럼 옵션과 같은 단어 하나라면 `--prompt=--help`로 전달하세요.

미리보기와 실행에서는 선택한 모델의 추론 수준만 검사합니다. 설정 파일 전체를 점검하려면 아래 명령을 단독으로 실행하세요. Codex를 호출하지 않고 검사한 항목 수만 출력합니다. 잘못된 값이 있으면 해당 모델과 허용값을 알려 줍니다.

```sh
python3 tooling/scripts/codex-model.py --check
```

런처는 [저장소에서 사용하는 모델별 허용값](../../../tooling/scripts/codex-model.py)을 정확한 ID로 대조합니다. 예를 들어 Astra 6.2와 6.3에서 `low`, `medium`, `high`, `xhigh`, `max`, `ultra`를 선택할 수 있고 두 모델 중 6.3에서만 `persistent`를 요청할 수 있습니다. 목록에 없는 모델은 추론 수준의 이름만 검사하므로 사용 중인 CLI의 `codex debug models`로 실제 지원 범위를 확인하세요.

두 Astra 모델은 [검토 지침 비교](../../../docs/evals/product-development-workflow-model-behavior.md#2026-12-23-astra-검토-지침-비교)와 같은 `high`로 시작합니다. 특정 모델에만 필요한 안내가 확인되면 해당 항목의 `guidance`만 수정하세요. 미리보기는 요청 본문을 출력하지 않습니다. 설정과 명령행에는 비밀 정보를 넣지 마세요.

이 설정은 스크립트로 시작한 세션에만 적용됩니다. 일반 `codex` 실행이나 대화 중 모델 전환에는 자동 적용되지 않습니다. 홈 설정과 공통 지침 파일을 수정하지 않으며 기존 승인·샌드박스 설정을 유지합니다.

## 설치 진단

`make doctor`는 dotagents의 기본 도구와 설치 상태를 읽기 전용으로 검사합니다. 선택한 훅이 `hooks.json`에 없으면 터미널에서 `make install`을 실행해 병합할 수 있습니다. [설정 소유권과 등록 계약](../../../docs/designs/install-layouts.md#사용자-설정과-hook-등록)

파일 검사가 통과해도 Codex의 실제 로딩·실행과 훅 신뢰 상태는 별도로 `/hooks`에서 확인합니다. dotagents의 `make doctor`와 Codex 자체 진단 명령은 별개입니다.

## 로컬 승인 규칙

CLI에서 저장한 명령 허용은 `~/.codex/rules/default.rules`에 쌓입니다. 종료된 작업의 고정 PID나 특정 커밋 메시지처럼 다시 쓰지 않을 항목은 백업 후 정리하고 Codex를 다시 시작합니다. 프로젝트 전용 허용 규칙은 신뢰한 프로젝트의 `.codex/rules/`에서 관리할 수 있습니다. [공식 명령 규칙 안내](https://learn.chatgpt.com/docs/agent-configuration/rules#create-a-rules-file)
