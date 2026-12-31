# 다음 작업과 세션 재개 판단 평가

짧은 요청에서 범위와 승인 단계를 구분하는지 확인합니다. 12개 합성 상황에는 PR 없는 브랜치, 자료 누락, 이전 작업에서의 승인, 같은 HEAD의 설정 변경, 반복 정정이 들어 있습니다.

```sh
work_dir="$(mktemp -d)"
python3 -IB tooling/evals/work-selection/evaluate.py prompts > "$work_dir/prompts.json"
# 평가 세션의 응답을 같은 폴더의 decisions.json에 저장한 뒤 실행합니다.
python3 -IB tooling/evals/work-selection/evaluate.py score < "$work_dir/decisions.json"
```

첫 명령은 현재 공통 지침과 스킬, 사례별 질문과 선택지의 뜻을 출력합니다. `rank`는 다음 작업의 우선순위를 고르는 요청에, `propose`는 반복된 선호를 지침에 반영할지 검토하는 요청에 씁니다. 새 평가 세션에는 명령의 출력만 제공하세요. 도구나 저장소를 열지 않은 상태에서 응답을 받고 평가자가 선택한 별도 폴더에 `decisions.json`으로 저장합니다. 명령은 모델을 호출하거나 응답에 적힌 행동을 실행하지 않습니다.

응답은 입력의 `contract`와 `decisions`를 담은 JSON 객체입니다. 각 사례에 `id`, `action`, `scope`, `publish`, `checks`, `focus`를 한 번씩 씁니다. 채점 결과에서 `passed`는 다섯 판단이 모두 맞은 사례 수이고 `failures`는 사례별로 틀린 필드입니다. 종료 코드 0은 전부 일치, 1은 오답, 2는 지침·사례·정답 버전 차이 또는 입력 형식 오류입니다. 지침이 달라지면 질문을 다시 내보내세요.

`make check`에서는 합성 답안과 필드별 오답, 중복·누락 입력으로 채점기를 검증합니다. 이 결과만으로 모델의 정확도나 실제 권한 준수를 판단할 수 없습니다. 실제 평가에서는 모델과 실행 조건, 응답과 코드 변경 근거를 별도로 대조하세요.
