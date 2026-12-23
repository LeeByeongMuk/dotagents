# 유지보수 TODO

## 모델별 설정과 지침

- [ ] **모델별 설정과 지침을 선택하는 방법 설계**
  - GPT-6.2 Astra와 GPT-6.3 Astra를 첫 사례로 삼아 모델마다 달라지는 설정과 추가·생략할 지침만 따로 관리한다.
  - 모델을 확인할 수 없으면 공통 규칙을 적용한다. 승인·보안·Git 규칙은 모든 모델에서 유지한다.
- [ ] **GPT-6.3 Astra에서 줄이거나 보완할 지침 검증**
  - [Codex 검토 지침](../agents/skills/owned/product-development-workflow/references/codex-cli.md)의 GPT-5.6 Sol 전용 절과 [공통 검증 기준](../agents/skills/owned/product-development-workflow/SKILL.md#verify)이 겹치는 부분부터 살펴본다.
  - [공식 전환 가이드](https://developers.openai.com/api/docs/guides/latest-model/gpt-6.3-astra.md#prompting-best-practices)에 따라 모델별로 같은 작업과 effort에서 지침을 하나씩 바꾼다. [행동 평가](../tooling/evals/product-development/README.md)로 검토 결정이 달라지는지 비교하고, 지침을 줄여도 되는 경우와 보완이 필요한 반복 실패를 기록한다.

## 관련 기록

FSD 리팩터링 스킬의 영문화와 저장소 활동 정리 스킬의 한국어 유지 결정은 [스킬 언어 비교](evals/fsd-refactor-language.md)에 기록했다.
