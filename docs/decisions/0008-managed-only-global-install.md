# ADR 0008: 전역 설치를 managed로 통일

- 날짜: 2026-12-10
- 상태: ACCEPTED. 대화형 선택과 사용자 파일 편집은 [ADR 0009](0009-interactive-install.md)에서 일부 변경했습니다.

## 맥락

- 전역 설치에는 두 방식이 있었다. 기본값이던 legacy는 `~/.agents`를 checkout의 `agents/` 전체에, `~/.claude/settings.json`을 추적 파일 `agents/adapters/claude/settings.json`에 연결했다. `--layout managed`는 항목별 링크와 사용자 소유 설정을 쓰는 선택이었다.
- `make install`은 `install.sh --global --force`를 실행했다. 충돌한 기존 항목을 모두 백업한 뒤 교체했고, 추적 설정에 든 권한 확인 생략 모드와 상태 줄, 플러그인 구성이 설치한 기기에 그대로 적용됐다.
- legacy에서는 호스트나 다른 도구가 공유 스킬 디렉터리와 설정에 쓴 내용이 원본 checkout으로 전달됐고, 기기별 선택도 받을 수 없었다. [ADR 0007](0007-existing-global-config.md)은 항목별 소유권 분리를 managed에 맡기고 legacy의 항목별 제외를 버렸다.
- 2026-12-10에 사용자가 legacy 설정을 더 이상 쓰지 않기로 했다.
- 2026-12-14의 병합 전 검토에서, 사용자가 바꾸거나 지운 대상이 하나라도 있는 legacy 설치는 전환할 수 없음을 확인했다. 제거기는 그런 행을 기록에 남기고 설치기는 legacy 기록이 있으면 중단하기 때문이다. 벗어나려면 기록 파일을 직접 고쳐야 했다.

## 결정

1. 전역 설치 방식은 managed 하나다. `install.sh --global`과 `make install`이 이 방식으로 설치하고 `--layout legacy`는 거부한다.
2. `make install`과 `make install-dry`는 `--force`를 붙이지 않는다. 충돌한 경로를 유지할지(`--exclude`) 교체할지(`--force`)는 사용자가 명령에 밝힌다.
3. 추적 설정 `agents/adapters/claude/settings.json`을 삭제한다. Claude 설정은 기기의 사용자 소유 파일이고 저장소에는 예시만 둔다.
4. 과거 legacy 설치의 기록은 제거와 백업 복원에만 쓴다. 이 기록이 있으면 설치를 중단하고 doctor가 알린다. 전환은 사용자가 제거와 설치를 차례로 실행하는 절차다.
5. legacy 기록을 제거할 때 사용자가 바꾸거나 지운 대상은 건드리지 않고 기록에서 내려놓는다. 남은 백업은 옮기지 않고 경로를 출력한다. managed와 프로젝트 기록은 그런 대상을 기록에 남기는 동작을 유지한다.
6. 프로젝트 링크 설치는 바꾸지 않는다.

## 버린 대안

- legacy를 유지하고 항목별 제외를 추가: 사용자가 쓰지 않기로 한 방식이다. 남기면 설치·제거·진단과 테스트가 두 방식의 분기를 계속 가져야 한다.
- 설치기가 legacy를 managed로 자동 전환: `.agents` 전체 링크와 설정 링크를 풀고 백업을 복원하는 일이 들어간다. 설치기는 링크인 공유 부모와 설정을 사용자의 검토 없이 바꾸지 않는다.
- legacy 제거에서도 바뀐 대상의 행을 남김: 그 기록을 다시 읽는 설치기가 없어 남은 행을 정리할 명령이 없다. managed에서는 재설치의 `--exclude`나 `--force`가 그 역할을 한다.

## 결과

- 호환성을 깨는 변경이다. legacy 기기는 제거한 뒤 다시 설치해야 하며 그 전까지 설치와 doctor가 실패한다. 절차와 삭제한 설정의 복구 방법은 [설치 레이아웃 설계](../designs/install-layouts.md#이행과-제거)가 소유한다.
- 저장소를 갱신한 legacy 기기의 `~/.claude/settings.json`은 제거를 마칠 때까지 대상이 없는 링크다.
- 권한 모드, 상태 줄, 플러그인 같은 Claude 설정은 저장소로 공유하지 않는다. 기기마다 사용자가 관리하고 필수 훅 등록만 doctor가 검사한다.
- legacy 제거가 내려놓은 대상의 백업은 기록 없이 남는다. 경로는 제거 미리보기와 제거 출력에 나온다.
- `dotagents-promote`는 managed 기록이 있는 설치에서만 원본을 확인한다.
