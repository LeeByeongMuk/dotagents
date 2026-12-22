# dotagents

Claude Code, Codex, Gemini에서 함께 쓰는 작업 규칙과 스킬을 모았습니다. 한 번 설치하면 프로젝트를 옮겨도 같은 커밋 메시지 규칙을 쓰고, 사용 가이드 작성이나 개발 활동 정리를 스킬에 맡길 수 있습니다.

각 에이전트는 프로젝트 지침을 가장 먼저 따릅니다. 그다음은 도구별 지침, 마지막은 이 저장소의 공통 규칙입니다.

## 빠른 시작

Git, Bash, make, jq, ripgrep과 Python 3.9 이상이 필요합니다. 전역 설치에는 `main` 브랜치를 사용합니다. 설치 후에도 에이전트가 이 저장소의 파일을 읽으므로 계속 보관할 위치에 복제하세요.

```bash
git clone --branch main https://github.com/LeeByeongMuk/dotagents.git
cd dotagents
```

macOS에서 Homebrew를 쓴다면 여기서 `make deps`로 Git, jq, ripgrep, GitHub CLI를 설치할 수 있습니다.

터미널에서 다음 명령을 실행하세요. `make install-dry`로 변경할 경로를 먼저 볼 수도 있습니다.

```bash
make install
```

1. **기본 설치**는 세 에이전트와 기본 스킬, Claude·Codex 커밋 훅을 연결합니다. **사용자 지정**에서는 필요한 도구와 스킬, 훅만 고를 수 있습니다.
2. 기존 전역 지침을 만나면 유지, 백업 후 교체, 병합 중에서 고릅니다. Claude의 `settings.json`이나 Codex의 `hooks.json`에 등록이 빠졌다면 **커밋 검사 훅만 병합**을 선택해 개인 설정을 유지하세요. [항목별 선택과 복원](docs/install.md#기존-전역-설정이-있을-때)
3. 적용 계획을 확인하고 `1`을 누르면 설치하고 진단합니다. `2`는 처음부터 다시 선택하고 `q`는 취소합니다. Codex에서는 `/hooks`로 훅을 검토하고 신뢰해야 실행됩니다.

다음부터 `make install`은 이 기기에 저장한 선택으로 갱신합니다. 선택을 바꾸거나 MCP 서버·외부 스킬을 추가하려면 `make configure`, 상세 진단은 `make doctor`를 실행하세요.

기존 legacy 설치를 사용한다면 기록된 백업을 복원한 뒤 전환하세요. [이행과 제거](docs/designs/install-layouts.md#이행과-제거)

## 사용 안내

- [프로젝트 지침 준비](docs/project-readiness.md) — 프로젝트에서 쓰는 빌드 명령과 팀 규칙을 에이전트에게 알려줍니다.
- [스킬과 요청 예시](agents/skills/owned/README.md) — 기본으로 설치되는 스킬이 어떤 일을 하는지 예시와 함께 살펴봅니다.
- [외부 스킬](docs/external-skills.md), [전역 MCP 서버](docs/mcp-servers.md), [셸·Git 설정 예제](environment/README.md)는 필요할 때 따로 적용할 수 있습니다.

## 수정과 검증

공통 규칙은 `agents/rules/`, 도구별 지침은 `agents/adapters/`에서 수정합니다. 전역 설치에 쓰는 주 체크아웃은 `main`에 두고, 브랜치 작업은 별도 worktree에서 진행하세요.

```bash
make build   # 규칙이나 도구별 지침을 수정하면 실행
make check   # 구조, 생성 파일, 회귀 테스트 확인 (Python 3.11 이상)
```

[문서 목록](docs/README.md) · [유지보수 안내](tooling/README.md) · [MIT License](LICENSE)
