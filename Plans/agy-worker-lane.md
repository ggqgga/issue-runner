# agy 워커 레인 — 이슈러너에 안티그래비티 CLI 를 두 번째 구현 워커로 붙인다

작성 2026-12-29 · 상태: 1~4단계 완료(4단계 PR #728 머지·배포, 확인 테스트 이슈 #730) · 5단계(조금씩 넓히기) 대기

## 왜

지금 이슈러너의 구현 워커는 Claude 서브에이전트 하나뿐이다. 안티그래비티 CLI(`agy`, Google 의 터미널 에이전트)를
두 번째 워커로 붙이면 Claude 사용량을 나누고, 다른 모델(Gemini)로 같은 이슈를 풀어 결과를 비교할 수 있다.

## 확인된 사실 (2026-12-28~29, m2 실측)

- `agy` 1.6.4 가 m2·m4·맥북 `/usr/local/bin/agy` 에 설치되어 있고, 셋 다 keuae01 계정으로 로그인했다.
- 무인 실행: `agy -p "<프롬프트>" --mode auto --output-format json` 이 파일 편집·셸 명령·git 커밋까지 묻지 않고
  끝냈다(임시 저장소에서 97초). 출력은 JSON 한 줄 — `conversation_id`·`status`·`response`·`duration_seconds`·`usage`.
- 고를 수 있는 모델: Gemini Neon·Carbon·Helium·Hydrogen 계열과 Claude Opus 5.5. 출력에 쓰인 모델 이름이 안 나오므로
  `--model` 을 고정해야 한다. 이 레인은 모델 다양성이 목적이므로 Gemini 계열로 고정한다.
- 이슈러너 루프는 m2 의 Claude Code 세션(`loop-settings.json`)에서 돈다.
- 이슈러너는 워커 생존을 `TaskList` 로 확인하고 `TaskOutput` 으로 결과를 받고 `TaskStop` 으로 멈춘다
  (SKILL.md ① Reconcile `working`·`merged`·`rejected`). 시간 초과·진행 증거 판정은 GitHub 상태(커밋·코멘트)로 한다.

## 실행 방식 — 디스패처가 Bash 백그라운드 작업으로 띄운다

워커를 띄우는 방법은 셋이고, 기존 절차와 맞는 것은 하나다.

| 방법 | 판단 |
|---|---|
| Claude 서브에이전트가 안에서 `agy -p` 를 실행 | ✗ 포그라운드 Bash 는 10분에서 끊기고, 서브에이전트는 백그라운드 완료 알림을 못 받는다(워커 템플릿 최우선 규율). |
| `nohup` 으로 떼어 놓고 실행 | ✗ `TaskList`·`TaskStop` 에 안 잡혀 고아 워커 정리·중단 절차가 새로 필요하다. |
| **디스패처가 Bash `run_in_background: true` 로 실행** | ✓ 백그라운드 Bash 도 태스크라 `TaskList`·`TaskOutput`·`TaskStop`·완료 알림이 Agent 워커와 똑같이 동작한다. 10분 제한도 없다. |

태스크 설명을 Agent 워커와 같은 `<repo>#<num> 구현` 으로 두면 ① Reconcile 의 생존 확인 문구를 거의 그대로 쓸 수 있다.

## 단계

### 1. 시험 운행 — 루프를 고치기 전에 손으로 한 건

- 작은 실제 이슈 하나를 골라 `make-worktree.sh` 로 워크트리를 만들고, 2단계 초안 템플릿을 손으로 채워 `agy -p` 를 실행한다.
- 잴 것: 걸린 시간 · 커밋마다 push 했는지 · PR 을 열었는지 · 모든 코멘트 마지막 줄에 `<!-- bodat:worker -->` 가 있는지 ·
  `gh` 가 agy 안에서 동작하는지 · `BLOCKED:` 형식 · 종료 보고 필드 · `<WT_PATH>` 밖을 건드리지 않았는지.
- 같은 머신에서 agy 두 개를 동시에 돌려 본다(agy 는 공유 서버를 쓰고 `MAX_AGENTS` 는 4다). 계정 사용 한도도 이때 본다.
- Gemini 모델 두 개(예: Neon High, Carbon High)를 같은 이슈에 돌려 고정할 모델을 고른다.

### 2. agy 워커 템플릿 — `references/worker-template-agy.md`

(시험 운행에서 바꿈) 복사하지 않고 **덧씌움 규칙**만 둔다 — 디스패처가 덧씌움 블록 뒤에 `worker-template.md` 본문을
그대로 이어 붙인다. 본문을 두 벌로 두면 어긋나기 때문이다. 덧씌움이 Claude Code 전용 부분을 바꿔 읽게 한다.

- 바꾼다: 맨 위 호출 시그니처(Agent → `scripts/agy-worker.sh`) · "백그라운드 실행 금지" 단락의 `TaskList`/`TaskOutput`/
  Bash `timeout` 설명(agy 터미널 도구 기준으로) · 1단계 `Explore` 중첩 · 9-b 사전 리뷰(결정 3).
- 그대로 지킨다: 코멘트 마지막 줄 마커 · `BLOCKED:` 형식 · 커밋마다 push · 로컬 CI · 10단계 PR 생성과 라벨 ·
  11b `transition.sh handoff-verify` · 11c 종료 보고 필드(`사전 리뷰:` 줄 포함) · 금지 목록.

### 3. 실행 스크립트 — `scripts/agy-worker.sh <wt> <prompt-file>`

- `cd <wt> && agy -p "$(cat <prompt-file>)" --mode auto --model <고정 모델> --output-format json --print-timeout <상한>`.
- JSON 결과는 `~/.cache/issue-runner/agy/<repo>-<num>-<시각>.json` 에 남기고, `response`(종료 보고)를 stdout 으로 낸다.
  디스패처는 완료 알림의 출력에서 종료 보고를, JSON 의 `usage` 에서 ④ Report 의 토큰 수를 읽는다.
- `status` 가 `SUCCESS` 가 아니면 종료 코드를 0이 아닌 값으로 내서 ① Reconcile 이 실패로 다룬다.

### 4. SKILL.md 분기

- ③-4-d: 이슈가 agy 레인이면(결정 1) 2단계 템플릿을 채워 3단계 스크립트를 Bash 백그라운드로 실행한다.
- ① Reconcile: "백그라운드 에이전트" 문구에 "또는 백그라운드 Bash(agy 레인)" 를 덧붙인다. 판정 로직은 바꾸지 않는다.
  (구현에서 바꿈, PR #728) 끊긴 실행의 이어 가기는 Reconcile 이 아니라 `agy-worker.sh` 안에서 한다 — 거부 줄이 있거나
  종료 보고가 없으면 같은 대화로 한 번 자동으로 이어 간다. 그래도 `DENIED` 면 Reconcile 은 대체 워커 대신
  `runner-held --reason policy` 로 멈춘다(같은 거부를 다시 밟지 않게).
- 라벨: `setup-labels.sh` 에 `runner:agy` 를 추가한다(결정 1).
- ④ Report: agy 워커 줄에 `[agy]` 를 붙이고 토큰은 JSON `usage.total_tokens` 로 적는다.

### 5. 조금씩 넓히기

- 처음 몇 건은 결정 1 의 방식으로 골라 태우고, verify-runner 반송률·걸린 시간을 Claude 워커와 비교해 넓힐지 정한다.

## 시험 운행 결과 (2026-12-29, BoDAT #10099 → PR #10199)

| 항목 | 결과 |
|---|---|
| 구현·테스트 | `collector_rounds.rb` 끝 경계 시계 여유 + 사전 리뷰 지적 반영(1:1 매칭) · 테스트 추가 · 2 파일 +86/−8 |
| 로컬 CI | `run-local-ci.sh` 두 번 pass(579초·362초). agy 는 CI 를 자기 백그라운드 작업으로 돌리고, 끝날 때까지 기다렸다가 이어 갔다 |
| 사전 리뷰(결정 3) | `agy --mode plan` 리뷰어가 WARN 2·NIT 1 을 냈고 전부 고쳐 PR 본문 `## 사전 리뷰` 에 남겼다 |
| PR | `--label flow:claimed` 로 열었다. 본문 형식(Test plan `[dev]`·`[기계]` 줄 포함)이 템플릿대로였다 |
| **끊김** | PR 직후 `gh pr comment`(머지 판정 🔄)가 무인 모드 권한 거부로 막혀 **실행이 그 자리에서 끝났다. JSON status 는 SUCCESS, 종료 코드 0, stderr 안내도 없었다** — 로그에만 `soft-denying` |
| 이어 가기 | 허용 규칙을 넣고 `--conversation <id>` 로 같은 대화를 이어 실행 → 🔄 코멘트(마커 포함)·`handoff-verify`(PR·이슈 `flow:verify`)·종료 보고까지 마쳤다 |
| 시간·토큰 | 첫 실행 2,038초·275,091 토큰, 이어 가기 뒤 누적 2,416초·290,199 토큰(이어 가기 값은 대화 누적으로 보인다) |
| 동시 실행 | agy 두 개가 같은 서버에서 충돌 없이 돌았다 |

시험 운행으로 고친 것:

- `agy-worker.sh` 가 실행마다 `--settings` 로 허용 규칙(`command(git)`·`command(gh)`·이슈러너 스크립트 경로 정규식 등)을 주고,
  `--log-file` 로그에서 `soft-denying` 을 찾으면 `status=DENIED`·종료 코드 1 로 낸다. 전역 `settings.json` 은 건드리지 않는다.
- 끊긴 워커를 같은 대화로 이어 갈 수 있다 — 4단계에서 스크립트 안의 자동 이어 가기(1회)가 되었고, `AGY_RESUME=<대화 ID>` 는 사람이 손으로 이어 갈 때 쓴다.

## 건님 결정 (2026-12-29 확정: 세 가지 모두 추천안)

1. **어떤 이슈를 agy 로 보낼지**
   1) (추천) 이슈 라벨 `runner:agy` 를 붙인 것만 — 라벨 하나를 `setup-labels.sh` 에 추가한다. 라벨 체계 계획(`label-taxonomy-cleanup`)과 겹치는지 확인이 필요하다.
   2) 레포 단위 설정(`repos.conf`) — 레포 전체가 한꺼번에 바뀐다.
   3) 일정 비율로 자동 배분 — 비교 자료는 빨리 쌓이지만 어떤 이슈가 갈지 고를 수 없다.
2. **agy 워커가 `MAX_AGENTS` 자리를 차지하는지**
   1) (추천) 차지한다 — 상한의 근거가 API 가 아니라 머신 부하이므로 같이 센다.
   2) 따로 센다 — 동시 작업이 늘지만 m2 부하가 커진다.
3. **9-b 사전 리뷰를 agy 레인에서 어떻게 할지**
   1) (추천) agy 워커가 새 대화로 `agy -p` 리뷰어를 한 번 부른다(10분 상한, 실패해도 진행) — 같은 도구라 추가 설정이 없다.
   2) 건너뛰고 `사전 리뷰: 미실행: agy 레인` 으로 적는다 — 가장 단순하지만 verify-runner 반송이 늘 수 있다.
   3) `claude -p` 로 Claude 리뷰어를 부른다 — 다른 눈이지만 Claude 사용량을 다시 쓴다.

## 하지 않는 것

- verify-runner·closeout 은 바꾸지 않는다. agy 가 연 PR 도 지금처럼 verify-runner 가 검증한다.
- root 소유 바이너리의 자동 업데이트 문제는 이 계획 밖이다(막히면 `sudo agy update`).
