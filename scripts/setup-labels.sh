#!/usr/bin/env bash
# usage: setup-labels.sh <owner/repo>
# issue-runner 라벨 세트를 레포에 생성(존재 시 갱신). 이 라벨이 곧 옵트인 신호.
set -euo pipefail
repo="${1:?usage: setup-labels.sh <owner/repo>}"

# ── 색 팔레트 3단 축 (#256) — 값을 바꾸기 전에 이 원칙을 먼저 읽어라 ──────────────
# 원칙: 사람이 **지금 봐야 하는 것**은 난색 고채도 · 루프가 도는 중이라 **안 봐도 되는 것**은
# 한색 · 분류/메타는 저채도 회색조. 티어별 소속:
#   A 사람 차례 = needs-human · hold:conflict · hold:policy
#   B 루프 진행 = agent-ready · agent:claimed · flow:agent-ready · flow:claimed(#281) · flow:ci
#                · flow:verify · verifying(#275) · flow:ready
#                · verify:반송(#577 — 반송된 이슈의 이슈 축 표식, PR 짝 flow:agent-ready 와 같은 계열)
#                · harvesting · hold:ladder · 테스트(BoDAT #5197 — 배포 뒤 검증 비용, 사람 정지 아님)
#                · deploy-wait(#243 — "사람 정지 아님" 으로
#                재정의된 뒤 A 에서 이리로 옮겼다. 사람이 볼 일이 없다는 점에서 hold:ladder
#                와 같은 처지: 루프(deploy-cycle)가 스스로 집어가는 레인이라 목록을 훑는
#                사람이 "내 차례" 로 읽으면 안 된다)
#   C 분류/메타 = flow:codex · spinoff · reland · epic · dup · loop-dashboard · full-cycle · runner:agy(#727)
#                (+ block-issue.sh 의 blocked-by:*)
# 색은 어떤 스크립트도 읽지 않는 **순수 표시값**이지만, 목록을 훑는 사람이 "지금 내 차례인가"
# 를 색만으로 가르는 축이라 임의로 바꾸면 축이 무너진다 — 옛 팔레트가 정확히 거꾸로였다
# (사람이 봐야 할 유일한 라벨 needs-human 이 가장 조용한 연라벤더, 루프가 알아서 집어가
# 사람이 볼 일 없는 agent-ready 가 가장 시끄러운 핫핑크).
# P0/P1/P2 는 이 축 **밖**이다 — "차례" 가 아니라 "중요도" 라 빨강-노랑 관습을 유지한다.
gh label create "agent-ready"   --repo "$repo" --color 1F6FEB --force \
  --description "에이전트가 집어가도 되는 이슈 (스펙 완결 후 마지막에 부착)"
gh label create "agent:claimed" --repo "$repo" --color 054A91 --force \
  --description "디스패처가 점유 중 — 수동 부착/제거 금지"
# `needs-human` 은 **사람 호출** 축이다(#244) — 기계가 멈춘 정지는 `hold:<사유>` 하나만 붙고,
# 루프가 이 라벨을 붙이는 자리는 `hold:policy` 재심 "사람 몫 유지" 판정(`transition.sh
# policy-kept`) 한 곳뿐이다. 옛 설명(루프의 한계 → 사람 판단)은 기계 정지에도 이 라벨을 겹쳐
# 붙이던 시절의 뜻이라 "루프 손대지 마" 로 읽혔다.
gh label create "needs-human" --repo "$repo" --color D73A49 --force \
  --description "사람이 직접 세운 정지(기계 정지는 hold:*). 루프는 hold:policy 재심이 사람 몫 유지로 끝난 때만 대신 붙인다"
# P 는 **주제(에픽) 단위**로 정하고 leaf 가 상속한다(#259) — leaf 마다 따로 매기지 않는다.
# 정의의 SSOT 는 skills/loop-issues/SKILL.md 체크리스트 6 이고, 여기 설명은 그 요약이다
# (라벨 목록만 보는 사람이 "보통/낮음" 으로 읽고 leaf 마다 임의로 매기던 것이 이 이슈의 원인).
# 축은 **셋**이다 (#686, 사용자 결정 2026-12-06 — #401 의 `P2` 폐지를 바꿨다): `P2` 가 기본이고
# `P1` 은 승격 막힘 수정 전용이다. 같은 칸 안의 순서는 디스패치가 생성순(FIFO)으로 정한다.
gh label create "P0" --repo "$repo" --color B60205 --force --description "장애·핫픽스"
gh label create "P1" --repo "$repo" --color FBCA04 --force \
  --description "승격 막힘 수정 — 판정 실패 수정 이슈·reland (P2 보다 먼저 집힌다)"
gh label create "P2" --repo "$repo" --color C5DEF5 --force \
  --description "기본 — P0·P1 아닌 전부 (에픽 P 상속)"

# closeout 마감 루프 (#41) — harvesting(점유)·epic(부모 탐지)
gh label create harvesting --repo "$repo" --color 1A7F37 \
  --description "closeout 마감 진행 중 (issue-runner Maintain 제외)" --force
gh label create epic --repo "$repo" --color 8C959F \
  --description "부모 에픽 이슈 (sub-issue 롤업 대상)" --force

# PR 생애주기 표시 라벨(flow:*) — PR 리스트만으로 "기계가 물고 있음 vs 사람이 봐야 함"이
# 갈리게 한다. 워커가 각 단계에서 직접 부착(worker-template 의 flow:* 예외) + 틱 루프가
# PR 스캔 시 마지막 판정 코멘트로 best-effort 보정. 이후 harvesting→needs-human 으로 이어짐.
# PR 미러 앞 두 칸(#281) — 이슈의 `agent-ready`(대기)·`agent:claimed`(issue-runner)에 대응한다. 이름을
# 달리 한 이유: 이슈의 `agent-ready` 는 사다리 내내 남는 **자격** 라벨이라 같은 이름을 PR 의 단계로
# 쓰면 뜻이 갈린다. 반송 전이가 `flow:agent-ready` 를 붙이고 claim(claim-issue.sh)이 `flow:claimed`
# 로 바꾸며, 워커의 첫 `gh pr create --label flow:claimed` 도 이 칸에서 태어난다. 둘 다 B 티어(한색).
# bin/ci 존재 검사가 `gh label create <이름> ` 리터럴로 찾으므로 이름은 따옴표 없이 쓴다.
gh label create flow:agent-ready --repo "$repo" --color C6E6FF \
  --description "반송됨 — 연결 이슈 agent-ready, 워커 재디스패치 대기" --force
gh label create flow:claimed --repo "$repo" --color 9CC9FF \
  --description "워커가 이 PR 위에서 구현·수정 중" --force
gh label create "flow:ci" --repo "$repo" --color ADD8FF \
  --description "워커가 이 PR 의 로컬 CI 를 (재)실행 중" --force
gh label create "flow:verify" --repo "$repo" --color 79C0FF \
  --description "결정적 CI 통과 — verify-runner 검증(E2E·codex) 대기·진행 중" --force
# verify-runner 점유(#275) — 집는 순간 flow:verify 를 이것으로 바꾼다(harvesting 동형, PR+이슈).
# 색은 flow:verify 계열(B 티어 한색) — 루프가 도는 중이라 사람이 볼 일이 없다.
gh label create verifying --repo "$repo" --color 58A6FF \
  --description "verify-runner 검증 진행 중 (E2E·codex) — closeout 제외" --force
gh label create "flow:codex" --repo "$repo" --color D8DEE4 \
  --description "(레거시) 워커 인라인 검증 단계 — verify-runner 도입 후 flow:verify 로 대체" --force
gh label create "flow:ready" --repo "$repo" --color 2DA44E \
  --description "그린라이트(머지 판정 ✅) — closeout 마감 대기" --force

# 반송 표식 — **이슈 축 전용**(#577). 반송 전이(`transition.sh verify-redispatch`)가 이슈에
# 붙이고, 사다리를 다시 오르는 순간 떨어진다(`claim-issue.sh` · 안전망으로 `handoff-verify` ·
# `release-labels.sh`). 없던 시절엔 반송된 이슈와 한 번도 안 집힌 새 이슈가 목록에서
# **완전히 같아 보였다**(둘 다 `agent-ready` 만 남는다). PR 축 짝은 기존 `flow:agent-ready` 다.
# **자격이 아니라 표식이다** — 어느 게이트도 이 라벨을 읽지 않는다(반송 건은 계속 후보로 나온다).
# 색 7A9FE8 은 PR 짝 `flow:agent-ready`(C6E6FF)와 같은 B 티어 한색 계열이되, 이 팔레트의
# 다른 파랑들과 **식별 가능한** 값이다 — 기존 값들(ADD8FF·9CC9FF·79C0FF·58A6FF)은 전부
# 하늘색 쪽이라 한 칸만 옮기면 목록에서 구별이 안 된다(사전 리뷰 NIT: A9D6FF 는 flow:ci
# ADD8FF 와 ΔR=4·ΔG=2). 남색 쪽으로 빼 계열은 유지하고 눈으로는 갈린다.
gh label create "verify:반송" --repo "$repo" --color 7A9FE8 \
  --description "반송됨 — 워커 재디스패치 대기 (짝: PR flow:agent-ready)" --force

# closeout 파생·배포 대기 표식 (#144) — 지금까지 산문으로만 구분하던 두 종류의 이슈를
# 목록에서 바로 가른다. `deploy-wait` 는 **단독으로** 붙는다(#243) — needs-human 과 병행하던
# 것을 멈췄다. 그 라벨을 배포 대기 이슈에서 읽는 소비자가 하나도 없었기 때문이다(디스패치
# 게이트는 agent-ready 를 요구 · hotfix 수집은 제목 정규식). 붙이는 주체는 deploy-cycle 뿐 —
# 승격·배포 실패에(BoDAT #5197), 그래서 loop-status 버킷은 needs-human 이 deploy-wait 보다 앞이다.
# 색은 B 티어(한색)로 옮겼다(#243 2회차) — 옛 색 BF3989 는 난색 고채도라 위 A/B 축 주석과
# 모순이었다(설명은 "사람 정지 아님" 인데 색은 "사람 차례" 티어). 새 색 17A2B8 은 팔레트
# 안에서 아직 안 쓴 청록 계열 — flow:verify(79C0FF)·hold:ladder(B6E3FF) 같은 파랑 계열과도
# 구별돼, 목록에서 "루프가 도는 중" 을 한눈에 다른 파랑들과 헷갈리지 않게 읽을 수 있다.
# `spinoff` 는 **출처** 축이다 — 상태가 아니다. flow:*·hold:* 사이에 놓여 상태처럼 읽히던
# 것을 설명으로 못박는다(플랜 4단계). 읽는 곳은 loop-status 의 `파생` 집계 하나뿐, 게이트 0곳.
gh label create "spinoff" --repo "$repo" --color D0D7DE \
  --description "출처 표시(상태 아님) — closeout 6단계가 부모 PR/이슈에서 갈라 낸 파생 이슈" --force
# `reland` 도 출처 축이다(BoDAT #8624) — deploy-cycle 이 승격 막힘으로 되돌린 PR 을 바뀐 main 위에 다시 얹는
# 재반영 이슈. spinoff 처럼 기계가 발행하자마자 `agent-ready` 로 가고, 워커·검증자는 이 라벨로 「기능 변경 아님」을
# 알아본다(issue-runner 프롬프트 인라인 · verify-runner 판정 기준). 색은 spinoff 와 같은 C 티어 회색조.
gh label create reland --repo "$repo" --color D0D7DE \
  --description "출처 표시(상태 아님) — deploy-cycle 이 승격 막힘으로 되돌린 PR 을 바뀐 main 위에 다시 얹는 재반영 이슈(#8624)" --force
gh label create "deploy-wait" --repo "$repo" --color 17A2B8 \
  --description "closeout 4단계·full-cycle §7 배포 대기 이슈 — deploy-cycle 레인 (사람 정지 아님)" --force
# 배포 뒤 검증 레인(BoDAT #5197) — deploy-cycle ⑤ 가 배포 대기 이슈에 남은 `- [ ]` 를 옮겨 발행하는
# 이슈의 라벨. 사람 정지가 아니라 **밟을 비용**(TEST 워커 런·시간 창·프로덕션 관측)이 남은 것 —
# 사용자가 `e2e-test` 스킬을 부를 때 비운다. 없는 레포에서 `gh issue create --label 테스트` 는
# 이슈를 안 만들고 통째로 실패한다(deploy-wait 와 같은 계열).
gh label create "테스트" --repo "$repo" --color 5319E7 \
  --description "배포 뒤 검증 항목(프로덕션 화면·실장비·시간 창) — deploy-cycle 발행, e2e-test 스킬이 밟는다. needs-human 과 축이 다름" --force
# 레인 소유 표시(플랜 4단계) — 사람 세션 스킬 full-cycle 이 들고 있는 산출물(구현 이슈·PR·
# 배포 대기)에 붙는다. 상태가 아니라 "누구 레인인가" 라 `agent-ready` 와 **배타**다(루프가
# 집지 않는다). 지금까지 여기 없어서 issue-runner·BodaT 엔 손으로 생겨 있었고, 새로 옵트인
# 하는 레포에선 `--add-label full-cycle` 이 편집 전체를 실패시켰다(`transition.sh` 의 "레포에
# 없는 라벨은 remove 도 편집을 실패시킨다" 와 같은 계열). 색 AFB8C1 은 두 레포에 이미 손으로
# 있던 값 그대로(C 티어 회색조 — 분류/메타).
gh label create "full-cycle" --repo "$repo" --color AFB8C1 \
  --description "레인 소유 — 사람 세션 full-cycle 사이클이 들고 있는 산출물(구현 이슈·PR·배포 대기). agent-ready 와 배타" --force
# 구현 워커 고르기(#727, Plans/agy-worker-lane.md) — `agent-ready` 와 **함께** 붙는다(배타 아님). 있으면 ③ Dispatch
# 가 Claude 서브에이전트 대신 `scripts/agy-worker.sh`(안티그래비티 CLI)로 구현 워커를 띄운다. C 티어 회색조(분류/메타).
gh label create "runner:agy" --repo "$repo" --color D0D7DE \
  --description "구현 워커를 안티그래비티 CLI(agy)로 띄운다 — agent-ready 와 함께 붙인다" --force
# 루프 현황 고정 이슈(#163) — loop-status.sh --post 가 이 라벨로 찾아 본문을 덮어쓴다(레포당 1개).
gh label create "loop-dashboard" --repo "$repo" --color 656D76 --force \
  --description "루프 현황 고정 이슈 — 세 루프가 매 틱 본문을 덮어쓴다(직접 편집 금지)"

# 기계 정지 사유 (#147) — `needs-human` 은 사유 없는 쓰레기통이었다. 전이(verify-held·
# closeout-blocked·runner-held)가 `hold:<사유>` **만** 붙여(#244 — `needs-human` 을 겹치지
# 않는다) 목록 조회 한 번에 분류가 보이게 한다(코멘트 마커가 아니라 라벨 — 상태 = 라벨의 존재).
# `hold:dup`·`hold:hardware` 는 일부러 만들지 않는다 — dup 은 closeout-dup 이 닫고
# hardware 는 사다리를 오른다(#147). 라벨 부재로 금지를 강제한다.
# 설명 접두는 셋 다 "기계 정지 —" 다(#364 — 옛 "사람 대기 사유 —" 는 #244 이전 축). 누가 푸는지는
# 접두가 아니라 뒷말이 말한다: ladder·conflict 는 스윕이 자동 재개(conflict 는 CONFLICT_RESUME_LIMIT 회 —
# #345; `full-cycle` 로 사람이 인수했으면 재개 없음), policy 는 재심 1회 뒤 사람.
# 설명은 **100자 이하**(GitHub 라벨 description 상한 — 넘으면 `--force` 여도 validation 실패,
# `set -e` 라 뒤의 라벨·레포 설정이 전부 멈춘다. bin/ci 가 전 라벨을 센다, #346 반송).
gh label create "hold:conflict" --repo "$repo" --color D93F0B \
  --description "기계 정지 — rebase/semantic 충돌. 창 뒤 스윕이 CONFLICT_RESUME_LIMIT 회 재개(full-cycle 땐 제외), 넘으면 hold:policy" --force
# `hold:policy` 는 재심 1회를 **루프가** 답한다(#155 — 디스패처 ① 재심, resume-sweep ③ 이
# 이벤트를 낸다). 사람 몫이 되는 것은 그 재심이 "유지" 로 끝나 `needs-human` 이 겹쳐 붙은
# 뒤뿐이다 — 설명이 "사람 대기" 로만 적혀 있으면 재심 전 정지까지 사람 몫으로 읽힌다.
gh label create "hold:policy" --repo "$repo" --color E4A11B \
  --description "기계 정지 — 스펙·정책 결정 필요. 재심 1회는 루프가 답한다(#155), 유지 판정 뒤에만 사람 몫" --force
# `hold:ladder` 만 B 티어(한색·조용한 쪽)인 이유: 이건 루프가 창이 지나면 **스스로 푸는**
# 정지(재개 스윕 대상)라 사람이 볼 일이 없다. `hold:conflict` 도 1회는 스윕이 되돌리지만(#345)
# 그 창이 곧 사람이 `full-cycle` 로 인수할 시간이라 눈에 띄어야 하고, `hold:policy` 는 재심(#155)
# 뒤 사람 차례가 되는 경로라 둘 다 A 티어(난색 고채도)다.
# 창 상수명은 resume-sweep.sh 의 실제 정의(RESUME_AFTER_MIN, 기본 120분)를 그대로 쓴다 — bin/ci 가 대조한다.
gh label create "hold:ladder" --repo "$repo" --color B6E3FF \
  --description "기계 정지 — 검증 사다리 ①~③ 전부 실패(출력 인용 필수), 창(RESUME_AFTER_MIN) 뒤 재개 스윕이 자동 재개(사람 개입 불요)" --force

# closeout-dup(#147) — 이슈가 요구한 수정이 이미 main 에 있어 머지 없이 닫은 PR.
# loop-status 의 `실패` 줄이 이 라벨로 "중복 종료" 를 가른다(코멘트 마커 대신 라벨).
gh label create "dup" --repo "$repo" --color CFD3D7 \
  --description "closeout-dup 으로 머지 없이 닫힌 PR(중복/이미 반영)" --force

# 머지된 head 브랜치 자동 삭제 — reconcile 이 로컬만 정리하므로 원격은 GitHub 가 맡는다
gh repo edit "$repo" --delete-branch-on-merge

echo "labels ready: $repo"
