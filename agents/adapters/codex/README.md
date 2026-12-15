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

## 설치 진단

`make doctor`는 dotagents의 기본 도구와 설치 상태를 읽기 전용으로 검사합니다. 사용자 소유 `hooks.json`의 필수 훅 등록을 확인합니다. 등록이 빠졌으면 doctor가 안내하는 예제를 수동 통합합니다. [레이아웃별 설정 계약](../../../docs/designs/install-layouts.md#사용자-설정과-hook-등록)

파일 검사가 통과해도 Codex의 실제 로딩·실행과 훅 신뢰 상태는 별도로 `/hooks`에서 확인합니다. dotagents의 `make doctor`와 Codex 자체 진단 명령은 별개입니다.

## 로컬 승인 규칙

CLI에서 저장한 명령 허용은 `~/.codex/rules/default.rules`에 쌓입니다. 종료된 작업의 고정 PID나 특정 커밋 메시지처럼 다시 쓰지 않을 항목은 백업 후 정리하고 Codex를 다시 시작합니다. 프로젝트 전용 허용 규칙은 신뢰한 프로젝트의 `.codex/rules/`에서 관리할 수 있습니다. [공식 명령 규칙 안내](https://learn.chatgpt.com/docs/agent-configuration/rules#create-a-rules-file)
