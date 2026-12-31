# 직접 만든 스킬

[문서 목록](../../../docs/README.md) · [스킬 추가·제거](../README.md) · [외부 스킬 관리](../../../docs/external-skills.md)

지원 호스트에서 `$스킬명`을 지정하거나 해당 작업을 요청합니다. 각 스킬의 실행 조건과 결과 계약은 연결된 `SKILL.md`가 원본입니다.

| 스킬 | 하는 일 | 요청 예시 |
| --- | --- | --- |
| [product-development-workflow](product-development-workflow/SKILL.md) | 기획은 Plan, 구현은 Brief → Execute → Verify. 기존 PRD·이슈를 재사용 | “이 PRD대로 구현하고 검증해줘” |
| [fsd-refactor](fsd-refactor/SKILL.md) | FSD를 이미 쓰는 프로젝트에서 동작·렌더 결과·URL·API를 보존하며 구조 정리 | “이 슬라이스의 FSD 위반을 검토해줘” |
| [dotagents-promote](dotagents-promote/SKILL.md) | 전역 설치 원본의 별도 worktree에 공통 관례를 반영. 기본은 스테이징 전 상태이며 명시적으로 요청하면 커밋 | “이번에 정한 공통 규칙을 내 dotagents에 반영해줘” |
| [usage-guide](usage-guide/SKILL.md) | 화면과 단계별 설명을 갖춘 최종 사용자용 16:9 PDF와 단일 HTML 제작 | “방금 만든 기능의 사용 가이드를 만들어줘” |
| [repo-activity-review](repo-activity-review/SKILL.md) | 저장소의 실제 변경·검증 근거로 기간별 개발 활동을 대화에 정리 | “이 저장소의 지난주 개발 활동을 정리해줘” |
| [next-work](next-work/SKILL.md) | 열린 PR, PR 없는 브랜치와 로컬 변경을 확인하고 남은 일의 순서 제안 | “어제 작업에서 남은 문제 중 무엇부터 할까?” |
| [session-handoff](session-handoff/SKILL.md) | 결정과 검증 근거를 정리하고 재개 시 바뀐 상태 확인 | “인수인계 보고 검증이 남은 부분부터 이어서 진행해 줘” |
| [delegate-task](delegate-task/SKILL.md) | 허용된 독립 작업을 같은 제공자의 하위 에이전트나 연결된 외부 도구에 맡기고 결과 확인 | “현재 세션을 유지하고 테스트 누락 조사만 Sol에 맡겨서 근거를 확인해 줘” |
| [reproduce-finding](reproduce-finding/SKILL.md) | 지적과 대조 사례의 기대값을 정하고 해당 저장소의 검사로 전후 근거를 대조 | “리뷰 2번의 수정 전후와 대조 사례를 PR에 쓸 수 있게 정리해 줘” |

작은 수정·단일 버그·설명에는 제품 개발 워크플로우를 강제하지 않습니다. 제품 기획만 요청하면 파일이나 구현을 바꾸지 않는 Plan에서 끝납니다. [제품 개발 사용 안내](../../workflows/product-development/WORKFLOW.md)

새 스킬은 [전역 설치](../../../docs/install.md#managed-설치)에서 `make install`로 링크를 갱신합니다. 사용자 지정 설치에서 선택을 바꾸려면 `make configure`를 실행하세요. 전역과 프로젝트에 같은 이름의 스킬이 있으면 호스트가 우선순위를 결정하므로 프로젝트 전용 스킬에는 다른 이름을 사용합니다.
