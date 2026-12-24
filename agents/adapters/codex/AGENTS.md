# Personal defaults for Codex

프로젝트에 더 가까운 `AGENTS.md`와 프로젝트 로컬 지침이 이 개인 기본값보다 우선한다.

공통 규칙 본문은 이 파일 아래에 함께 실려 있으므로 따로 읽지 않아도 적용된다. 원본은 전역 설치 시 `~/.agents/rules/`, 프로젝트 설치 시 `.agents/rules/`에 있고 규칙을 고칠 때는 그 원본을 고친다. 커밋 메시지 기본 규칙은 `rules/git.md`이며 Codex에서는 훅이 같은 규칙을 검사한다.

Codex의 승인·샌드박스·모델 설정은 `config.toml`에서 별도로 관리한다.

## Codex 작업별 모델과 effort

| 작업 또는 역할 | 모델 계열 | effort 또는 실행 모드 |
| --- | --- | --- |
| 조회, 오탈자 수정, 정해진 변환 | Sol | `medium` |
| 범위가 분명한 기능 구현, 테스트 작성, 문서화 | Sol | `high` |
| 복잡한 구현·디버깅, 요구사항 조율, 아키텍처 설계 | Astra | `max` |
| 회귀 분석, 권한 경계·데이터 이행·복구 등 고위험 변경의 최종 검토 | Astra | `max` |
| 독립적으로 나눌 수 있는 대규모 분석·리팩터링·검토 | Astra | `ultra` |
| 최종 결과만 검토하는 장기 작업 | Astra | Persistent |

Sol과 Astra는 계열명이다. `ultra`는 병렬 위임이 허용된 경우에만 쓴다. 데스크톱 앱에서 Persistent가 활성화되면 effort가 고정된다. CLI에서는 `/model`로 실제 모델 ID와 지원 수준을 확인하고 장기 작업에는 `/goal`로 완료 조건을 지정한다.
