# Personal defaults for Gemini CLI and Antigravity CLI

프로젝트의 `GEMINI.md`, `AGENTS.md`, 로컬 규칙이 이 개인 기본값보다 우선한다.

공통 규칙 본문은 이 파일 아래에 함께 실려 있으므로 따로 읽지 않아도 적용된다. 원본은 전역 설치 시 `~/.agents/rules/`, 프로젝트 설치 시 `.agents/rules/`에 있고 규칙을 고칠 때는 그 원본을 고친다. 커밋 메시지 기본 규칙은 `rules/git.md`에 있다.

Gemini 전용 설정과 인증은 도구의 안전한 설정 저장소에서 별도로 관리한다.

## Gemini 작업별 모델과 effort

| 작업 또는 역할 | 모델 선택 기준 | Antigravity 추론 수준 |
| --- | --- | --- |
| 조회, 오탈자 수정, 정해진 변환 | 속도 우선 | `low` |
| 범위가 분명한 기능 구현, 테스트 작성, 문서화 | 기본 모델 | `medium` |
| 복잡한 구현·디버깅, 아키텍처 설계 | 추론 우선 | `high` |
| 회귀 분석, 고위험 변경의 최종 검토 | 추론 우선 | `high` |
| 독립적으로 나눌 수 있는 대규모 분석·리팩터링·검토 | 추론 우선 | `high` |
| 최종 결과만 검토하는 장기 작업 | 추론 우선 | `high` |

Antigravity CLI에서는 `agy models`와 `/model`에서 확인한 모델 중 고른다. `--effort`는 해당 모델과 설치 버전이 지원할 때만 쓴다. Orchestrator는 역할별 설정을 따른다. 기존 Gemini CLI는 `/model`의 Auto를 우선하고 필요할 때 Flash나 Pro를 선택한다. Antigravity 전용 옵션은 전달하지 않는다.
