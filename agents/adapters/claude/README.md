# Claude Code 설정

[문서 목록](../../../docs/README.md) · [설치 안내](../../../docs/install.md)

공통 지침과 커밋 훅은 전역 설치기가 연결합니다. effort, 권한, 플러그인 같은 나머지 설정은 사용자의 `~/.claude/settings.json`에서 관리합니다. [설정 소유권과 등록 계약](../../../docs/designs/install-layouts.md#사용자-설정과-hook-등록) 커밋 훅의 동작은 [훅 안내](../../hooks/README.md)가 원본입니다.

## 설정 예제 적용

[settings.example.json](settings.example.json)에서 필요한 항목만 `~/.claude/settings.json`으로 옮기고 기존 값은 그대로 둡니다. 설치기는 이 예제를 적용하지 않습니다. 설정 파일이 없을 때 설치기가 복사하는 파일은 훅 등록만 담은 [hooks.example.json](hooks.example.json)입니다.

## 새 모델에도 이어지는 effort와 압축 창

`/effort`와 `/autocompact`로 저장한 값은 `modelSettings`에 모델 ID별로 남습니다. 새로 나온 모델에는 항목이 없으므로 그 모델의 기본값으로 시작합니다. 예제처럼 `opus`와 `fable` 별칭을 키로 쓰면 별칭이 현재 가리키는 모델에 값이 적용되고, 별칭이 새 모델로 옮겨 가면 값도 따라갑니다. [공식 설정 참조](https://code.claude.com/docs/en/settings-reference#modelsettings)

- 별칭은 현재 가리키는 모델 하나에만 적용됩니다. 이전 모델도 계속 쓴다면 `claude-opus-5-5` 같은 모델 ID 항목을 함께 둡니다.
- 모델 ID 항목은 별칭 항목보다 우선합니다. `/effort`로 저장하면 사용 중인 모델의 ID 항목만 바뀌므로, 다음 모델은 다시 별칭의 값으로 시작합니다.
- 사용자 설정의 최상위 `effortLevel`은 Opus 5.5, Sonnet 5.5, Haiku 5.5, Fable 5.2와 그 이후 모델에서 무시됩니다. 환경 변수 `CLAUDE_CODE_EFFORT_LEVEL`은 모든 모델에 적용되지만, 설정하면 세션에서 `/effort`로 수준을 바꿀 수 없습니다. [적용 순서](https://code.claude.com/docs/en/model-config#adjust-effort-level)
- `xhigh`와 1M 압축 창은 사용량을 늘릴 수 있습니다. 같은 effort 이름도 모델마다 기준이 다르므로 작업에 맞게 조정합니다.

모델별 압축 창은 Claude Code 2.1.288 이상에서 지원합니다. 새 세션에서 `/effort status`와 `/autocompact`를 실행하면 적용된 값을 확인할 수 있습니다.
