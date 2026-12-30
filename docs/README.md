# 문서 목록

[dotagents 소개와 빠른 시작](../README.md)

## 사용 안내

| 목적 | 문서 |
| --- | --- |
| 전역 설치·갱신·제거·복원 | [설치 안내](install.md) |
| 기존 전역 지침·스킬·MCP 서버의 유지·교체 선택 | [기존 전역 설정이 있을 때](install.md#기존-전역-설정이-있을-때) |
| 프로젝트 점검과 로컬 지침 초기화 | [프로젝트 준비](project-readiness.md) |
| 환경과 작업에 맞는 스킬 선택 | [용도별 선택 목록](../agents/skills/README.md#용도별-선택-목록) |
| 직접 만든 스킬 선택과 요청 예시 | [스킬 목록](../agents/skills/owned/README.md) |
| 제품 기획과 구현 진행 | [제품 개발 워크플로우](../agents/workflows/product-development/WORKFLOW.md) |
| 커밋 메시지 검사 | [훅 안내](../agents/hooks/README.md) |
| 외부 스킬 설치·갱신·제거 | [외부 스킬 관리](external-skills.md) |
| 전역 MCP 서버 적용·점검·제거 | [전역 MCP 서버 관리](mcp-servers.md) |
| 셸·Git 설정 조각 적용 | [개발 환경 프로필](../environment/README.md) |
| Codex·Claude Code·Gemini의 모델 선택과 장기 작업 위임 | [작업별 모델과 effort](../agents/README.md#작업별-모델과-effort) |
| 하위 에이전트, MCP, Herdr로 독립 작업 위임 | [주 세션을 유지하고 작업 나누기](../agents/README.md#주-세션을-유지하고-작업-나누기) |
| Codex 모델·권한·프로필 설정 | [Codex 설정](../agents/adapters/codex/README.md) |
| Claude Code 설정 예제와 새 모델에 이어지는 기본값 | [Claude Code 설정](../agents/adapters/claude/README.md) |

## 유지보수

- [남은 유지보수 작업](TODO.md)
- [저장소 구조와 새 자산의 위치](../agents/README.md#새-자산의-위치-정하기)
- [관리 명령과 변경 검증](../tooling/README.md)
- [스킬 추가·제거 절차](../agents/skills/README.md)
- [레지스트리와 소스 잠금](../agents/registry/README.md)
- [외부 연동 범위](../agents/integrations/README.md)
- [프로젝트 컨텍스트 문서 템플릿](../agents/templates/context-docs/README.md)

## 설계와 결정

- [전역 설치 레이아웃과 소유권](designs/install-layouts.md): 전역 설치 경로, 사용자 설정과 이전 설치에서의 전환
- [제품 개발 워크플로우 설계](designs/product-development-workflow.md)
- [선택 환경 프로필 설계와 배포 비교](designs/environment-profile.md)
- [설계 결정 목록](decisions/README.md)

## 평가

[다음 작업과 세션 재개 판단 평가](../tooling/evals/work-selection/README.md)에서 합성 사례를 내보내고 구조화된 응답을 채점할 수 있습니다.

평가 결과는 문서에 적힌 시점과 조건의 관찰입니다. 재실행 방법은 각 [평가 도구 안내](../tooling/README.md#평가)에 있습니다.

- [FSD 리팩터링 스킬 언어 비교](evals/fsd-refactor-language.md)
- [커밋 규칙 압축 평가](evals/commit-message-rule-compression.md)
- [제품 워크플로우 모델 행동 평가](evals/product-development-workflow-model-behavior.md)
- [제품 워크플로우 Model Fit 평가](evals/product-development-workflow-model-fit.md)
- [프로젝트·환경 인터페이스 의사결정 평가](evals/renewal-interface-decisions.md)

사용법은 해당 안내 문서, 실행 계약은 스킬과 코드, 설계 근거는 `designs/`·`decisions/`가 소유합니다. 다른 문서에서는 원본으로 링크합니다.
