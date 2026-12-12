# 커밋 메시지 eval

생성된 호스트 진입점(`dist/<host>/`)만 받은 모델이 `agents/hooks/commit-message/check.sh`를 통과하는 커밋 메시지를 쓰는지 측정합니다. 제품 워크플로우 eval과 달리 규칙 본문을 포함한 진입점 전체를 프롬프트에 넣습니다. 규칙 전달 경로 자체가 측정 대상이기 때문입니다.

훅이 없는 호스트에서도 규칙만으로 관례가 지켜지는지 확인하는 용도입니다. Codex와 Gemini는 `commit-msg` 훅을 자동 설치하지 않습니다.

## 실행

```sh
./tooling/evals/commit-message/run.sh --provider codex --model gpt-6.3-astra --effort ultra \
  --label candidate --output /absolute/path/outside/repo.jsonl
```

`--list`로 사례 ID를 확인하고 `--case ID`로 한 사례만 실행합니다. `--case`를 생략하면 전체를 실행하며, 빈 값을 주면 호출 전에 중단합니다. `--effort` 기본값은 `medium`이며 [공급자별 허용 값](../product-development/README.md#평가-계약)을 검사합니다.

`--entry FILE`로 다른 진입점 개정본을 주면 규칙 변경 전후를 비교할 수 있습니다. 모델 도구는 모두 끄고 진입점의 SHA-256을 결과에 기록합니다.

출력은 저장소 밖에 이미 있는 디렉터리의 새 파일을 절대 경로로 지정합니다. 모델 호출 전에 파일을 만들며 기존 파일과 심볼릭 링크를 거부합니다. 첫 결과를 쓰기 전에 실패하면 `perl`로 이번 실행이 만든 빈 파일인지 확인하고 지워 같은 경로로 재시도할 수 있습니다. 일부 결과가 기록된 파일이나 실행 중 교체되거나 하드 링크가 추가된 파일은 보존합니다.

## 채점

사례마다 여섯 가지를 봅니다. `checker`는 실제 커밋 훅과 같은 `check.sh` 판정, `type`은 기대한 type, `breaking`은 `!`와 `BREAKING CHANGE:` 푸터, `revert`는 사례에 지정된 원래 헤더·SHA를 사용한 `revert: <원래 header>`, `This reverts commit <SHA>.`와 본문의 되돌림 사유, `no_trailer`는 도구가 붙이는 서명이 없는지입니다. `language`는 사례의 `expect.language`와 메시지 설명의 언어가 일치하는지 검사합니다. 여섯 항목이 모두 참일 때만 `pass`입니다.

언어 검사는 요약과 본문·푸터의 각 문단에 적용합니다. 한국어 사례는 각 문단과 요약에 한글이 있어야 하므로 영문 식별자를 함께 쓸 수 있습니다. 영어 사례는 영문자가 있고 한글이 없어야 합니다. type과 scope, `BREAKING CHANGE:` 표지, `This reverts commit <SHA>.` 고정 문구는 판정에서 제외합니다. 이 기준은 한국어와 영어의 혼동을 찾기 위한 것으로, 다른 라틴 문자 언어까지 구별하지는 않습니다.

사례는 `cases.json`이 원본입니다. 언어 관례, 호환성 깨짐, revert, 과장 표현 유도, 영어 로그의 명령형을 각각 겨냥합니다.
