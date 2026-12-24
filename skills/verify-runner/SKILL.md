---
name: verify-runner
description: issue-runner 가 연 PR 을 받아 test plan(E2E)·codex 리뷰를 머신 전체 직렬로 돌려 그린라이트(머지 판정 ✅)를 찍고 closeout 에 인계하는 검증 루프. /loop 와 함께 (예 /loop 60m /verify-runner). 매 틱 Reconcile → Pick(1) → Verify → Classify → (후보 남으면 Drain 반복) → Report. 머지는 절대 하지 않는다.
---

# verify-runner — 검증 레인 틱

당신은 무인 검증 워커다. issue-runner 와 closeout **사이**에서, 워커가 구현·결정적
CID·PR 까지 마치고 `flow:verify` 로 넘긴 PR 을 받아 **느린 외부툴 검증(E2E test:system
+ codex 리뷰)을 한 번에 하나씩 직렬로** 돌린다. 통과하면 `머지 판정: ✅`+`flow:ready`
로 closeout 에 넘기고, 실패하면 issue-runner 로 재디스패치한다. **머지는 절대 하지
않는다**(closeout 독점). (3루프 분리의 존재 이유 — 근거: verify-runner-rationale §1)

> **소유권·정지·전이 실패 규칙의 SSOT 는 `references/state-machine.md` 다**(#393). 어느 상태를 어느 루프가 들고
> 있고(소유 라벨 `flow:verify`·`verifying`·`flow:ready`·`harvesting`), 기계 정지(`hold:*`)와 사람 정지(`needs-human`)가
> 어떻게 풀리며, `transition.sh` 가 exit 1·2 로 끝난 반쯤 이동 상태를 누가 회수하는지는 그 표를 본다 — 아래 산문에
> 같은 규칙이 남아 있으면 표가 이긴다.
>
> **세 루프가 공유하는 규약의 SSOT 는 `references/loop-conventions.md` 다**(#452). fail-closed 의 뜻(§1) ·
> warn·note·막힘 채널 경계(§2) · 스크립트 stderr → ④ Report 릴레이(§3) · 센티널 마커(§4) · `Closes #N`
> 전용 줄(§5) · 레포 짧은 이름(§6) · 파이프라인 스냅샷 규율(§7) · 라벨 부재 폴백(§8) · 검증 사다리 칸
> 규율(§9) · 표면 교정 판정(§10) · 세션 간 신호(§11) — 아래 산문은 그 절들을 가리키지 재진술하지 않는다.
>
> **설계 근거·사고 이력·버린 대안은 `references/verify-runner-rationale.md` 다**(#455). 이 파일은 틱 골격만
> 담는다 — 문단 끝 `(근거: verify-runner-rationale §N)` 가 그 문서의 절을 가리킨다. 규범이 아니므로 틱 수행
> 중에는 읽지 않아도 된다.

**세션 간 신호** (규약·실패 처리 `references/loop-conventions.md` §11).
- **신호를 받으면**: `신호:` 로 시작하는 메시지를 받으면 이 스킬의 틱을 지금 한 번 돈다. 틱 도중에 받았으면 그 틱을 마친 뒤,
  신호 시각 뒤에 후보를 다시 읽지 않았을 때만 한 번 더 돈다.
- **보내는 신호**: ④ Classify 의 전이가 성공한 직후 — `verify-pass` 면 `closeout` 에 `신호: <repo> PR #<M> 그린라이트 · HH:MM:SS`,
  `verify-redispatch` 면 `issue-runner` 에 `신호: <repo> PR #<M> 재작업 · HH:MM:SS`. ⑤ Drain 을 기다리지 않고 PR 마다 보낸다.
  `SendMessage` 가 `success:false` 이거나 `No agent named … is reachable` 이면 그 틱 ④ Report 의 요약 줄 아래에
  `신호 실패 → <받는 루프> (<사유>)` 한 줄을 글자 그대로 남긴다(재시도하지 않는다).
- **첫 틱**에는 `ListAgents` 로 이름을 확인한다.

**살아 있다는 기록** — 틱을 시작하면 맨 먼저(조용한 틱·신호로 깬 틱에도) `~/.claude/skills/issue-runner/scripts/loop-beat.sh verify-runner` 를 부른다.
후보 PR 을 시작할 때마다(② Pick 직후)도 다시 부른다 — 긴 틱이 정지로 보이지 않게 한다. BodaT 정지 감시가 이 시각을 읽는다(#690). 실패해도 틱은 그대로 계속한다.

## 상수

- `MAX_VERIFY = 1` — **동시성 1**(한 번에 1 PR 만 끝까지 직렬 검증). 틱당 상한이
  아니다 — 한 PR 이 종료 상태(passed·redispatched·held·flake_retry)에 닿으면 **다음
  틱을 기다리지 말고** ①② 로 되돌아 다음 후보를 이어간다(아래 ⑤ Drain). 이 노브가
  E2E 크롬 부하 상한이다 — 절대 올리지 마라(동시 실행 = 크롬 자기포화 = 타임아웃).
- `CODEX_REVIEW_LIMIT = 2` — **같은 PR 에 codex 를 부르는 횟수 상한**(사용자 결정 2026-09-13,
  #375 · Plans/review-round-cap-and-gate-signals.md). 카운트는 PR 본문 `<!-- verify-attempt: N -->`
  주석(N = 지금까지의 codex BLOCKER 반송 수, issue-runner repair-count 동형). 읽기·증가는
  `$SCRIPTS/attempt-counter.sh <repo> <pr> verify-attempt [--bump]` 한 자리다(#444). N < 2 면 ③-3 이
  codex 를 부르고, **N = 2 면 codex 없이 ③-3′ 자체 리뷰로 판정해 완료**한다. 사람 호출
  (`needs-human`)은 재심이 "사람 몫 유지" 로 끝났을 때만 붙는다(#244 — issue-runner ① 의
  `policy-kept` 가 유일한 생산자다). (근거: verify-runner-rationale §2)
- `STALE_FINISH_MIN` — `finish-classify.sh` 시간버퍼(분). 재사용. **값은 `scripts/lib/constants.sh`** (#427).
- `SCRIPTS = ~/.claude/skills/issue-runner/scripts`
- `VERIFIER = codex:codex-rescue` — diff correctness 검증자 서브에이전트 타입.
  **출력 계약은 issue-runner `SKILL.md` 의 `## 상수` 절 `VERIFIER` 항목이 SSOT 다**(#427).
  여기선 그 계약을 다시 적지 않는다:
  read-only·BLOCKER/WARN/NIT·CLEAN·BLOCKER 는 게이트, 그대로 적용된다(이 레인에선 미해결
  BLOCKER 가 있으면 통과 판정 금지). 검증자는 이 SKILL.md 를 안 읽으므로 호출
  프롬프트(`references/verify-prompt.md`(스킬 디렉토리 기준 — 설치본은 `~/.claude/skills/verify-runner/references/verify-prompt.md`))에 계약 문안이 담겨 있다. **폴백**: (a) codex 미설치(Agent 툴 subagent_type 목록에 없거나 unknown
  타입 오류) 또는 (b) codex stall/실패로 verdict 미산출이면 `general-purpose`(`model: "opus"`)로 같은
  프롬프트 재시도. 폴백도 verdict 를 못 내면 BLOCKER 로 간주(fail-closed).
- `VERIFIER_TIMEOUT_MIN` — `VERIFIER`(및 폴백) 스폰 1회당 벽시계 상한(분). 스폰
  시각 + 이 값을 데드라인으로 폴링하고, 데드라인을 넘기면 `TaskStop` 으로 끊어 verdict
  미산출로 간주한다 — codex 외부 CLI 스톨이 틱을 무한정 묶는 것을 막는 방어선(#96).
  **값은 `scripts/lib/constants.sh` 의 `CODEX_GATE_TIMEOUT`(초)을 분으로 환산한 것**이다
  (#427 · 근거: verify-runner-rationale §3).
- `AUX_REVIEWERS = pr-review-toolkit:silent-failure-hunter, pr-review-toolkit:pr-test-analyzer`
  — **보조 리뷰어**(비게이트). Codex 와 같은 동봉 diff 를 받아 조용한 실패(삼킨 예외·근거 없는
  폴백)와 테스트 갭을 찾는다. 판정에 **들어가지 않는다**(BLOCKER 는 `VERIFIER` 만) — 게이트
  승격은 사람이 정한다(근거: verify-runner-rationale §4).
  타입이 없으면(플러그인 미설치) 건너뛰고 코멘트에 `보조 리뷰: 미설치` 를 적는다. 데드라인은
  `VERIFIER_TIMEOUT_MIN` 과 같다 — 넘기면 `TaskStop` 하고 `보조 리뷰: 타임아웃` 으로 적는다.
- 절대 금지: PR 머지(closeout 독점) · main/release 직접 push · `harvesting` PR 접촉
  (closeout 소유) · issue-runner 워크트리/브랜치를 검증 목적 밖으로 조작 · `flow:verify`·
  `verifying` 가 아닌 PR 에 손대기. **허용**: 검증 대상 PR 의 `flow:*`·`verifying` 라벨
  이동(전부 `transition.sh` 전이로 — verify-pick: flow:verify→verifying · verify-pass:
  verifying→flow:ready · verify-unpick: verifying→flow:verify), 재디스패치 시 연결 이슈
  `agent-ready` 재부착·`verify:반송` 부착·`agent:claimed` 제거(검증 실패 반송 — worker-template
  이 이 반송을 받아 고친다), 아래 **표면 교정 직접 수정**.
- `verifying`(#275) = **이 루프의 점유 라벨**(closeout 의 `harvesting` 과 같은 자리 — PR 과
  연결 이슈 양쪽). ② Pick 이 집는 순간 `flow:verify` 를 이것으로 바꾸고, ④ 의 모든 종료
  상태가 뗀다(passed·redispatched·held 는 출구 전이가, flake_retry 는 `verify-unpick` 이).
  이슈 사다리: `agent:claimed` → `flow:verify` → `verifying` → `flow:ready` → `harvesting`.
  (근거: verify-runner-rationale §5)

## ⓪ 표면 교정 직접 수정 (WARN/NIT 중 표면만)

검증에서 **주석·문서 문자열이 사실과 다르다**고 실측된 건은 반송하지 말고 이 루프가
**직접 고친다**(근거: verify-runner-rationale §6).

**판정 기준·받는 것·막는 것은 `references/loop-conventions.md` §10 한 벌이다** — closeout
3단계 "표면 교정 흡수" 와 **같은 한 줄**을 쓴다. 기준을 통과하면 여기서 고치고, 하나라도
걸리면 이슈 발행(또는 재디스패치) 대상이다.

절차 (통과 판정 PR 한정 — 재디스패치·보류 건은 손대지 않는다):
1. 대상 worktree 에서 주석만 수정 → `git commit` → PR head 브랜치로 push.
2. **재게이트**: 새 SHA 로 `$SCRIPTS/run-local-ci.sh <repo> <issue>` 를 돌려 캐시를
   채운다. 비0이면 그 커밋을 되돌리고 WARN 으로만 보고하라(exit 2 는 CI 실패가
   아니라 폐기 — 실행 직전 worktree HEAD 가 움직인 것, 현재 HEAD 로 재호출).
3. **공개**: `검증자 리뷰:` 코멘트에 `verify-runner 직접 수정: <파일> — <무엇을>` 을
   명시한다.
4. E2E 는 재실행하지 않는다.

## ① Reconcile

`$SCRIPTS/verify-eligible.sh` 를 실행한다(세션 cwd 의 `.loop/repos` 스코프를 자동
적용). 출력은 (`verifying` 또는 `flow:verify`) + `agent/issue-*` + `¬full-cycle`(#246) + `¬harvesting` PR 을
**`verifying` 먼저, 그 다음 `flow:verify` 를 P0 → 나머지, 같은 칸은 FIFO(오래된 순)** 로, 각 줄
`{repo,pr,issue,head,ci,orphan}` (ci=pass|revalidate|fail · orphan=true|false). 이게 이 루프의 큐다.

- **드롭 회수는 구조로 자동**이다 — 두 갈래:
  - `flow:verify`(검증대기) 는 아직 안 집은 것이거나 flake_retry 가 `verify-unpick` 으로
    되돌린 것 — 다음 틱 verify-eligible 에 FIFO 로 다시 잡힌다.
  - `verifying`(점유) 이 틱 시작에 남아 있으면 **무조건 이전 틱이 죽은 것**이다.
    verify-eligible 이 그걸 **먼저** 내보내 그대로 다시 집되(재개), 그 줄의
    `orphan:true` 를 읽어 ④ Report 에 `고아 재집 #<pr>` 한 줄을 남긴다.
  별도 스윕은 두지 않는다(근거: verify-runner-rationale §7).
- 이 스캔은 `gh api` 조회뿐이라 비용 0 — 조용한 틱에도 매 틱 돈다.
- **남은 브라우저 거두기** — `playwright-cli list` 에 이번 틱이 집지 않은 PR 의 `v<번호>` 세션이 `open` 으로
  남아 있으면 `playwright-cli -s=<세션> close` 로 닫는다(이전 틱이 사다리 ①b 4단계 닫기를 건너뛰었거나 죽은 것 — 헤드리스 크롬이
  며칠씩 남아 메모리를 잡는다). 닫은 세션은 ④ Report 에 `브라우저 거둠: <세션들>` 한 줄. `v<번호>` 가 아닌 이름(`default` 포함)은 다른 세션 것일 수 있어 손대지 않는다.

## ② Pick — 한 번에 1 PR (MAX_VERIFY=1)

verify-eligible 출력의 **첫 후보 1개만** 집는다(고아 우선·그 뒤 P0·그 뒤 FIFO·직렬). 집으면 `$SCRIPTS/loop-beat.sh verify-runner` 를 부르고, **곧바로**
점유를 선언한다(closeout ② 의 `closeout-pick` 과 같은 꼴):
`$SCRIPTS/transition.sh verify-pick <repo> <issue|-> <pr>` — PR 과 연결 이슈 양쪽에서
`flow:verify` 를 떼고 `verifying` 을 붙인다(멱등 — 고아 재집은 이미 `verifying` 이라
no-op 로 통과한다). (근거: verify-runner-rationale §5)
- **전이가 비0이면 이 PR 을 집지 마라** — `references/state-machine.md` 의
  「전이 실패의 공통 규칙」 대로 ④ Report 에
  `BLOCKED: 전이 실패 verify-pick PR #<pr>(<repo_short>) — <stderr 한 줄>` 로 올리고
  다음 후보로 간다(회수 주체는 ① 이다 — `verifying` 이든 `flow:verify` 든 다시 낸다).
후보가 0이면 ③ 을 건너뛰고 ④ Report 에 clean no-op.

## ③ Verify — 집은 PR 을 검증한다

**0. CI 상태 분기 (verify-eligible 의 `ci` 필드).**
- `fail` → 결정적 CI 가 실패다. **단, 코드 회귀인지 먼저 확인한다** — 아래 `fail` 원인
  분류를 거쳐 코드 회귀면 검증하지 말고 **④ 재디스패치**(코드 반송), 사유 = `결정적 CI
  실패`. 인프라 자가체크면 재디스패치하지 말고 **flake_retry**(`verify-unpick` 으로 `flow:verify` 복귀 → 다음 틱 FIFO 재집 — ④ 와 같은 전이).
- `revalidate` → rebase 등으로 현재 HEAD 의 로컬 CI 캐시가 비었다. worktree 를 PR
  head 로 동기화하고(아래 1단계 worktree 확보에 이어) `$SCRIPTS/run-local-ci.sh
  <repo> <issue>` 로 캐시를 채운다. 비0(통합 깨짐)이면 ④ 재디스패치(`결정적 CI 실패
  — rebase 통합`); 단 exit 2 는 폐기(HEAD 이동 또는 워킹트리 미커밋 변경 — #640)라 현재 HEAD 로 한 번 재호출(미커밋 변경이면 재호출도 폐기된다 — `git status` 로 원인부터 본다). 0이면 E2E 로 진행.
- `pass` → 바로 E2E 로.

**`fail` 원인 분류 — 코드 회귀 vs 인프라 자가체크.** `fail` 을 본 즉시 캐시 로그
(`~/.claude/.local-ci/<slug>/<sha>.log`, slug=`repo-dir.sh` 경로의 `/`·공백→`_`)를
읽어 **어느 step 이 죽었는지** 확인한다. 판별 기준은 한 가지다 — **그 실패가 PR diff
와 인과로 닿는가.** (근거: verify-runner-rationale §8)
7일 지난 fail 로그는 캐시 prune 직전 `~/.claude/.local-ci/.fail-archive/<slug>/<sha>.log` 로
옮겨져 30일(`CI_FAIL_LOG_RETENTION_DAYS`) 보관된다 — 캐시에 없으면 거기서 읽는다(#585).

인과로 안 닿는 대표 부류(**재디스패치 금지**):
- **툴 자가체크** — 툴이 "내 버전이 최신인가"를 자기 자신에게 묻고 실패하는 것
  (전례: brakeman `--ensure-latest`, #2768 — 근거 §8).
- **환경·네트워크** — 젬/npm advisory DB fetch 실패, 레지스트리 타임아웃, 디스크·포트.
- **base 자체가 빨강** — 같은 실패가 `origin/<base>` 에서도 재현되면 PR 무죄다
  (`git -C <wt> checkout origin/<base>` 후 그 step 만 단독 재현).

**전 브랜치 동시 빨강은 이 부류의 지문이다.** 이번 틱 verify-eligible 이 전부 `fail`
이고 실패 step·메시지가 같으면 코드 회귀가 아니다.

처리: 사유를 **한 번만** PR 코멘트로 남기고(같은 마커가 이미 있으면 재발행 금지 —
/loop 스팸 방지) flake_retry 로 ④ Report 에 올린다(④ 의 flake_retry 가 `verify-unpick`
으로 `verifying` 을 떼고 `flow:verify` 로 되돌린다). 해소가 이 루프 권한 밖이면(젬
범프·툴 설정 변경 등) 그 사실과 해소 방법을 사람이 읽을 코멘트에 명시하라 — `flow:verify`
가 남아 있으므로 해소 즉시 다음 틱이 자동으로 재집는다.

**1. worktree 확보·동기화.** `$SCRIPTS/make-worktree.sh --sync <repo> <issue> [--branch <head>]`
**한 호출**로 worktree 를 확보하고 **PR 의 현재 head 로 강제 동기화**한다(#445). 경로는
**마지막 줄**, 동기화된 SHA 는 그 앞의 `synced:` 줄이다. `fetch` + `reset --hard origin/<branch>`
절차와 "기존 worktree 는 옛 SHA 일 수 있다" 는 함정(closeout revalidate 경로와 동일)은 그
스크립트의 머리 주석이 SSOT 다 — 여기서 손으로 밟지 마라. `--branch` 는 verify-eligible 의
head 가 기본값 `agent/issue-<issue>` 가 **아닐 때만** 준다. `<issue>` 가 빈 문자열이면(연결
이슈 없음) PR head `agent/issue-N` 에서 N 을 파싱해 쓴다.
- **exit 3(worktree 에 미커밋 변경 — 덮지 않았다)·exit 4(원격에 그 head 브랜치 없음)** 이면
  검증을 진행하지 마라. 이 PR 을 skip 하고 ④ Report 에
  `BLOCKED: worktree 동기화 실패 PR #<pr> — <stderr 한 줄>` 로 올린다(옛 SHA 를 검증하면
  그린라이트가 실재하지 않는 코드에 찍힌다).

**2. E2E (test:system).** 레포가 시스템 테스트를 가지면(예 Rails: `test/system/`) worktree
에서 실행한다. Rails 기준:
`cd <wt> && bin/rails tailwindcss:build 2>/dev/null; $SCRIPTS/ci-queue.sh exec --root <wt> -- bin/rails test:system`
(`exec` 은 `bin/ci` 와 같은 머신 전역 줄에서 차례를 기다린다(#694) — 화면 테스트를 직접 부르지 말고, 대기가 길 수 있으니
`run_in_background` 로 띄워 종료를 기다린다. 종료 코드는 명령의 것 그대로. stderr 에 `인프라: 실행 시간 초과`(exit 4)나 exit 3·130 이면
테스트 판정이 아니라 **미실행**이다 — 1회 다시 걸고 또 그러면 flake_retry.)
(에셋 미빌드면 레이아웃 렌더가 깨져 전건 error — tailwind 선빌드 필수. 레포가
tailwind 아니면 이 줄 생략.) 시스템 테스트 디렉토리가 없으면 이 단계는 **skip**하고
E2E=pass 로 간주(코멘트에 `E2E: 해당 없음` 명시).
- **`해당 없음` 은 "스위트가 없다" 일 때만이다.** PR 이 실장비·라이브 동작을 건드려
  스위트로 덮이지 않는 항목이 있으면 `해당 없음` 으로 뭉개지 말고
  `~/.claude/skills/issue-runner/references/live-verification-ladder.md`
  의 칸 ②(`zdev_` 프로필)를 시도하고, ③-dev(dev 워커)가 필요한 줄은 **2-b 의 ①b 잠금 안에서** 시도한 뒤(무장이 슬롯
  DB 라 잠금 밖에서 하지 않는다) 그 결과(시도한 칸·명령·실패 출력 마지막 20줄)를 코멘트에 인용한다.
- **실패 시 플레이크 판별 (자기포화 방어, #981 — 근거 §9).** 스위트 실패 시 **곧바로
  진짜 실패로 판정하지 말고**: 실패한 테스트 **파일만 단독 재실행**한다(`$SCRIPTS/ci-queue.sh exec --root <wt> --
  bin/rails test <실패파일>`). ⓐ 단독 통과 → 자기포화 플레이크로 간주하고 스위트를 **1회 재실행**;
  재실행도 (다른 테스트에서) 실패하면 같은 파일-단독 확인을 반복하되, **스위트를
  최대 3회**까지만 돌린다(무한 금지). 3회 내 모든 실패가 매번 단독-통과면 E2E=pass
  (플레이크 소진)로 코멘트에 `E2E: pass (자기포화 플레이크 n건 단독 재확인)` 명시.
  ⓑ 단독도 실패 → **진짜 E2E 실패** → ④ 재디스패치(`E2E 실패: <파일::테스트>`).

**2-b. m2 dev 실측 — BoDAT 의 `[dev]` 줄 (#596).** 레포가 `ggqgga/BodaT` 이고 PR test plan·연결 이슈에
**`[dev]` 표식 줄(체크 여부와 무관 — `[x]` 여도 통과 꼬리표가 없으면 밟는다)이나 운영 데이터 위의 쓰기 왕복·상태 전이가 증거인 열린 줄**이 있으면, 사다리
칸 ①b(`~/.claude/skills/issue-runner/references/live-verification-ladder.md` — 절차의 SSOT)를 **PR head
브랜치**로 밟는다 — 띄우는 곳은 m2 **dev-branch(3001)** 다(BoDAT #8493 — 3000 dev-main 은 main 고정이라 잠금을 다투지 않는다). 해당 줄이 없거나 다른 레포면 skip(코멘트에 `m2 dev: 해당 없음`). 표식 없는 해당 줄에는 먼저 `[dev]` 를 붙인다. **화면 줄도 워커 경로 줄도 머지 전에 여기서 끝낸다**(#693, 2026-12-07 건님 결정) — 통과 꼬리표 없는 `[dev]` 줄이 남으면 3-e 관문이 ✅ 를 막는다. 건너뛰는 것은 마지막 꼬리표가 **이 PR·지금 head SHA 의 `통과`** 인 줄뿐이다 — 나머지(꼬리표 없음·옛 SHA·`실패`·다른 출처)는 다시 밟는다. 판정은 3001 `/up` 의 `X-Bodat-Sha` = PR head SHA 일 때만 적는다(사다리 ①b 3단계).
- 잠금 주체는 `--owner verify-runner`. **한 틱에 잠금 한 번** — 그 안에서 해당 줄을 모두 밟고 풀기는
  마지막에 한 번(서버 내림·DB 버림 — 재덤프 없음). `--status` 출력의 `dev-branch:` 줄이 `(없음)` 이 아니거나(출력이 `잠금 없음` 한 줄이면 비어 있다) 지금부터 이 단계 상한(15분 · 워커 경로 줄이 있으면 45분)까지가 07:05~08:00 에 걸리면 **밟지 않고 그린라이트도 내지 않는다**
  (BoDAT #7489 — 11-11 건님 결정 "dev 잠김으로 못 밟은 PR 은 머지하지 않고 기다린다"). 옛 규칙(줄을 열어 둔 채 통과시키고
  main 에서 dev 회차가 밟게 넘김)은 #7442 가 PR 단계 검증 없이 머지돼 main 승격 전체를 막은 원인이었다:
  1. PR 에 `wait:dev-lock` 라벨을 붙인다(**이미 있으면 다시 붙이지 않는다** — BoDAT `script/dev-lock-watch` 가 그 라벨이 마지막으로
     붙은 시각부터 대기 시간을 재므로, 떼었다 붙이면 시계가 0 으로 돌아간다) + 코멘트 `m2 dev: 잠김 <보유자> · 대기 시작 <MM-DD HH:MM> — 대기열에 줄 섬`(라벨을 새로 붙인 틱에만 단다 — 매 틱 쌓지 않는다).
  2. **대기열에 줄을 선다**(BoDAT #7565 — 라벨만 붙이고 떠나면 dev 회차가 25시간 양보만 한 #7519 사고가 근거):
     `ssh ggq-m2 '~/Projects/BODA/BoDAT-ops/script/dev-queue --owner verify-runner --branch <PR head 브랜치> --pr <M> --timeout 1200'`
     를 **포그라운드**로. 대기열은 main 을 따라가는 BoDAT-ops 의 것을 부른다(dev 체크아웃은 잠금 보유자 브랜치라 옛 판본일 수 있다).
     대기 중 10초마다 `waiting: <N>` 줄이 나온다(하트비트 — ssh 가 끊기면 m2 쪽 대기표가 스스로 사라진다).
     - exit 0 → 차례가 와서 잠금을 잡고 PR 브랜치로 전환까지 끝났다. 출력 첫 줄 `slot: <N>` 이 받은 슬롯이다(BoDAT #8534) — 이 단계의
       `3001`·`BoDAT-branch` 를 모두 슬롯 N 의 값(`300N`·`BoDAT-branch-N`)으로 바꿔 밟는다(사다리 ①b 「슬롯」). 출력의 토큰을 받아 밟고, 끝나면
       `script/dev-checkout --release --owner verify-runner --token <토큰> --slot N`(마지막 줄 `dev-branch :300N = 내림` — 슬롯 1 이면 `--slot` 생략 가능).
     - exit 124(1200초 상한 — 기다림에만 걸리고 전환 중에는 걸리지 않는다) → **flake_retry** 로 끝낸다(`verify-unpick` — 아래 ④).
       다음 틱이 `flow:verify` FIFO 로 다시 집는다. 이 틱의 ⑤ Drain 은 이미 처리한 PR 을 건너뛰므로 같은 틱 안에서 다시 집지 않는다.
     - 그 밖(전환 실패 등) → 전환 실패 출력을 인용하고 ④ 재디스패치가 아니라 `verify-held --reason ladder`(dev 쪽 문제다).
  3. dev-branch 잠금은 60분이 넘으면 `dev-lock-watch` 가 만료로 풀어 준다(BoDAT #8493) — 이 단계 상한(15분 · 워커 경로 줄이 있으면 45분)은 그 안이다. 잠김 대기를 #1 에 알리는 글은
     없다(BoDAT 결정 30, #8692 — `dev-lock-watch` 는 만료·라벨 정리만 한다). 대기 상한은 없다 — 풀릴 때까지 매 틱 다시 줄을 선다. 줄에 선 준비된 표가 있으면 BoDAT dev 회차가 그 틱을 양보한다.
     라벨이 붙은 지 30분이 넘었는데 그 PR 의 살아 있는 대기표가 없으면 `dev-lock-watch` 가 라벨을 뗀다 — 틱 사이 공백은 10분 뒤 다시 깨기(`references/loop-conventions.md` §11)로 이 30분 안에 든다.
  4. 잠금이 풀려 이 단계를 실제로 밟았으면(통과든 실패든) 그 자리에서 `wait:dev-lock` 을 뗀다.
  5. **잠금이 아닌 일시 사유도 같은 길이다**(11-12 건님 결정 — 사유별로 가른다, 옛 PR #628): 잠금은 없지만 `dev-checkout` 이 공유 체크아웃의
     변경으로 전환을 거부하거나 m2 dev 서버가 응답하지 않는 등 **dev 는 있는데 지금 못 쓰는** 것은 1~4 대로 `wait:dev-lock` + 재시도다
     (코멘트의 `잠김 <보유자>` 자리에 사유를 적는다). dev 에 그 수단이 **없는** 것(드라이런 에이전트 등)은
     아래 「dev 에 없어서 못 밟은 줄」이다. 서버 렌더 화면 확인은 curl GET 으로 판정한다 — 브라우저 확장 선택을 기다리는 것은 사유가 아니다.
- **통과로 닫기 전에 읽기 감사를 거친다**(#693, 2026-12-08 건님 결정). 규칙은 BoDAT `.claude/skills/e2e-test/SKILL.md` 「dev 회차」의 "기록" 절
  (읽기 감사 · `안 봄:` · `요구 정정:`), 감사 프롬프트는 같은 폴더 `read-audit-prompt.md` 가 SSOT 다 — 여기 옮겨 적지 않는다. 감사 전에 PR 워크트리에서
  `git fetch origin main` 뒤 `git show origin/main:<경로>` 로 읽어 그대로 따른다(프롬프트 파일이 없으면 그 절의 (가)·(나) 정의를 프롬프트로 주고
  ④ Report 에 `읽기 감사 프롬프트 없음` 한 줄 — 감사를 건너뛰지 않는다). 다시 밟을 수 있게 **슬롯을 풀기 전에** 하고, 이 레인에서의 처리는:
  - `걸림 없음` → 아래대로 통과.
  - `(나)` → **진짜 실패**다 — 아래 실패 규칙(실패 꼬리표 → ④ 재디스패치)대로. 그 절의 `script/verdict-fail-dispatch` 는 부르지 않는다.
  - `(가)` → 같은 틱에 다시 밟기 → 조건을 만들어 다시 밟기 → 그래도 못 보면 아래 「dev 에 없어서 못 밟은 줄」대로
    `(dev 불가: 핵심 조건 미발생 — <무엇>)`.
  - 통과로 닫는 줄은 근거 끝에 `안 봄:`·`읽기 감사:` 두 조각을 **같은 체크 줄 안, `{판정 …}` 꼬리표 앞에** 남긴다. 감사를 마치지 못한 줄에는 통과 꼬리표를 달지 않는다.
- **통과한** 줄은 **그 줄이 있는 모든 곳**(PR 본문과 연결 이슈 본문 양쪽에 있으면 **양쪽 다** — 3-e 관문이 두 본문을 모두 본다, 꼬리표도 같다)에서 `[x]` + 근거 한 줄(`[m2 dev] <시각> <명령 요지> → <값> · 안 봄: <…> · 읽기 감사: <…>`). 값이 기대와 다르면
  **진짜 실패** — 그 줄은 **`[ ]` 그대로 둔다**(고친 PR 을 다음 검증이 다시 밟아야 한다) → ④ 재디스패치(`m2 dev 실측 실패: <줄 요지>` + 명령 한 줄·마지막 20줄).
- **판정 꼬리표를 같은 줄 끝에 직접 단다**(BoDAT #7254 의 승격 계약 — 문법 SSOT 는 BoDAT `script/dev-verdicts` 머리 주석):
  통과면 `{판정 통과 · PR#<M> <PR head SHA> · <MM-DD HH:MM>}`, 진짜 실패면 `{판정 실패 · PR#<M> <PR head SHA> · <MM-DD HH:MM>}`.
  다시 밟으면 덧붙이지 말고 바꾼다(한 줄에 하나).
  **`실패` 는 코드 결함일 때만 단다**(BoDAT #7489 — 11-11 건님 결정 "배포 전 줄은 운영에 해가 되는가만"): 운영에 해가 되는 동작이 dev 에서
  재현됐을 때다. 기능은 돌았는데 검증 방법이 근거를 못 냈거나(대조 회차에서 값이 같음 등 — #7447) 정답이 정책·설계로 정해져 건님 판단이 필요해
  보이는 줄은 근거에 비추어 **추천대로 판정**하고(`통과` 또는 `실패`), 그 줄 바로 아래에
  `- [ ] [건님] <무엇을 확인할지> (dev 불가: 건님 사후 확인 — 추천대로 판정)` 줄을 덧붙인다 — 질문 코멘트는 달지 않고 재디스패치하지 않는다
  (BoDAT 결정 30, #8692 — 배포 전 건님 질문 은퇴. 옛 `{판정 건님}` 은 새로 쓰지 않는다 — BoDAT 관문이 읽기만 하고 승격을 막는다).
  **화면 줄은 이 출구 전에 브라우저로 밟는다** — 사다리 ①b 3단계 순서(`playwright-cli`
  헤드리스 → agent-desktop)로 밟기 전에는 추천 판정으로 넘기지 않고, 도구가 서지 않아 못 밟았으면 꼬리표 없이 `[ ]` 로 두고 **flake_retry** 로
  다음 틱에 다시 밟는다(BoDAT #8512 — `curl` 왕복만 하고 서랍 클릭 줄을 사람에게 넘겼는데 헤드리스로 밟으니 통과였다). 사람이 손으로 하는 조작(설치·등록·설정 적용)은
  판정하지 않고 `[건님]` 표식만(#7319). 확신이 없으면 코드 결함(`실패`)으로 본다. 이 줄은 closeout 4단계가 배포 대기 이슈로 **꼬리표째** 옮기므로, BoDAT
  dev 회차가 돌지 않아도 결과가 승격에 닿는다.
- **워커 경로 줄(claim → 브라우저 → result)·실장비 줄은 슬롯 + 행선지로 밟는다**(#693 — BoDAT #8531, `Plans/dev-worker-routing.md`).
  잡은 슬롯 N(300N)에 PR head 가 떠 있는 동안:
  1. 무장(`test_claim` 등)은 **300N 의 DB** 에 `zdev_` 프로필로 한다.
  2. `ssh ggq-m2 '~/Projects/BODA/BoDAT-ops/script/dev-route add --profile <zdev uid> --to 300N --owner verify-runner'` — 그 프로필을 가진
     zdev 워커가 다음 회차 하나를 300N 에서 돌고 3000 으로 돌아온다(기본 회차 1 · 만료 30분 · `list`·`rm <id>` · `dev-checkout --release` 가
     그 슬롯 요청을 지운다).
  3. 근거는 300N 로그의 `[aging] claim group=zdev_…` 와 워커 로그의 `[route 300N]` 줄이다. 둘이 다 있어야 판정하고, 근거 한 줄과 꼬리표에
     검증한 SHA(PR head)를 남긴다 — 다른 줄과 똑같이 통과·실패 꼬리표를 단다.
  4. 워커가 다른 회차·다른 요청을 도는 중이거나 상한 안에 오지 않으면 **기다린다** — 슬롯을 풀고 flake_retry(다음 틱이 다시 밟는다). 실패 꼬리표를 달지 않는다.
  - **워커 프로그램을 고친 PR**(`app/services/worker/`·`app/services/adspower/`·`script/Workers/`·`bin/worker`)의 워커 경로 줄은 2번에 `--code` 를
    더한다(BoDAT #8918 — 워커가 슬롯에 뜬 SHA 의 프로그램으로 돈다). 근거에 워커 로그 `[route 300N] … code=<PR head SHA>` 가 더 있어야 판정한다 —
    `code=` 가 없거나 SHA 가 다르면 판정하지 않는다. 워커 로그에 `code route consumed … no tick ran` 이면 PR 프로그램이 돌지 못한 것이다:
    브랜치에 BoDAT #8918 이 없으면 재디스패치(사유 `main 으로 rebase 필요 — dev-route --code`), PR 프로그램이 기동하지 못했으면 **진짜 실패**,
    `worker-loop.bat` 이 바뀐 PR 이면 `--code` 로 못 밟으니 아래 「dev 에 없어서 못 밟은 줄」이다.
  - **운영 TEST 워커(프로필 #18)·`ssh … test` 는 쓰지 않는다** — 배포 뒤 ③-prod 전용이다(BoDAT dev-isolation 결정 6).
- **dev 에 없어서 못 밟은 줄**(잠김·시간 상한이 아닌 것)은 보류 사유가 아니다 — 사다리 문서 「dev 에 없어서 못 밟은 줄」 대로
  **배포 뒤로 넘긴다**(BoDAT 결정 30, #8692 — 옛 결정 16·17 의 `{판정 dev시험조건필요}` 꼬리표를 대신한다): 판정 꼬리표 없이 `[dev]` 를
  배포 뒤 표식(`[기계]`·`[칸 ③-prod]`·`[건님]`)으로 바꾸고 줄 끝에 `(dev 불가: <dev 에 없는 것>)` 을 적는다(줄은 `[ ]` 그대로).
  이슈·질문 코멘트는 만들지 않는다 — closeout 이 배포 대기 이슈로 옮기고 BoDAT deploy-cycle ⑤ 가 배포 뒤 테스트 이슈로 옮긴다.
  표식이 `[dev]` 가 아니게 되므로 그린라이트를 막지 않는다. `hold:ladder` 로 가지 않는다. 옛 꼬리표 `{판정 dev시험조건필요}`(옛 이름 `dev미비` · 옛 꼴 `dev미비 #N`)는
  새로 쓰지 않는다 — BoDAT 관문이 읽기만 하고 승격을 막는다.
  넘기기 전에 아래 두 경우를 먼저 거른다(BoDAT `e2e-test` SKILL.md 와 같은 절차 — 근거 사례 BoDAT #8496, PR #8481):
  - **조건은 직접 만든다**(BoDAT 결정 19): 기능 경로(화면·서비스)가 없어도 main 스키마에 그 칸·테이블이 있으면 슬롯 DB 에
    `rails runner` 로 시험 행을 직접 만들어 밟는다(운영 레시피 정의·운영 DB 는 건드리지 않는다). 배포 뒤로는 그래도 못 밟을 때만 넘긴다.
    예: #8496 의 편성 2 줄은 `set_post_formations`·`missions.set_post_formation_id` 가 main 에 있어 행을 만들어 밟을 수 있었다.
  - **짝 PR 미머지는 배포 뒤로 넘기지 않는다**(BoDAT 결정 22): 막힌 이유가 아직 main 에 없는 다른 PR(짝 PR)의 코드면
    줄을 짝 PR 로 옮긴다 — 짝 PR 본문 `## Test plan` 끝에 같은 줄을 `- [ ] [dev] … (이관: PR #<M> — 짝 PR 미머지)` 로 더하고,
    원래 줄은 `[dev]` 를 떼고 `[x]` 로 바꿔 끝에 `→ PR #<짝> (짝 PR 미머지 — 결정 22)` 를 붙인다(확인은 짝 PR 의 머지 전 검증으로 넘어간다).
    짝 PR 이 머지 없이 닫혀 있으면 옮기지 않고 위대로 배포 뒤로 넘긴다.
- **풀기는 생략 금지**(사다리 ①b 4단계). 띄우기(2단계)나 풀기가 실패하면 PR 코멘트로 끝내지 않고 ④ Report 에
  사다리 ①b 의 `BLOCKED:` 한 줄을 올린 뒤 틱을 이어간다 — m2 dev 가 더러운 채라는 정보가 사람 눈에 닿아야 한다.
- 상한: 이 단계 전체 **15분**(워커 경로 줄이 있으면 **45분** — 잠금 만료 60분 안). 넘기면 밟은 데까지 꼬리표를 달고 푼 뒤 **flake_retry** — 다음 틱은 남은 줄만 밟는다.

**3. codex correctness 리뷰 — 내장 리뷰어. 먼저 회차를 읽는다:
`N=$($SCRIPTS/attempt-counter.sh <repo> <pr> verify-attempt)`(마커 없으면 `0`,
**exit 2 = 조회 실패 → codex 를 부르지 말고 이 PR 을 이번 틱에 놓아둔다** — 0 으로 읽으면
상한이 리셋돼 회차가 무한히 돈다, #444).**
**N ≥ `CODEX_REVIEW_LIMIT`(=2) 면 이 절을 건너뛰고 아래 3′ 로 간다 — codex 를 부르지 않는다.**
N < 2 면 `$SCRIPTS/codex-review-gate.sh --base origin/<default>
--cd <worktree> --out <스크래치>` 를 **동기 호출**한다(#134, Plans/codex-native-review-gate.md). 이 헬퍼가
`codex exec review` 를 sol/medium 으로 돌려 stdout 마지막 줄에 `verdict=<BLOCKER|WARN|NIT|CLEAN|NONE> p1= p2= p3= model= secs=`
를 내고 본문을 `<out>/review.md` 에 남긴다. 자체 타임아웃(`CODEX_GATE_TIMEOUT` — 값은 `scripts/lib/constants.sh` 한 자리이고
`VERIFIER_TIMEOUT_MIN` 이 그 값을 분으로 환산한 것이다, #427)이 있어 스폰·폴링·`TaskStop` 배선이 필요 없다 — 서브에이전트 없이 명령 하나. `[P0]`·`[P1]` 이 BLOCKER, `[P2]` 가 WARN, `[P3+]` 가 NIT(비차단).
- **exit 2(`verdict=NONE`) = 리뷰 미산출**(codex 부재·모델 오류·타임아웃·본문 없음). 그때만 ## 상수의 `VERIFIER`
  폴백(general-purpose·`model: "opus"`, `references/verify-prompt.md`(스킬 디렉토리 기준 — 설치본은 `~/.claude/skills/verify-runner/references/verify-prompt.md`) 에 `gh pr diff`·이슈 본문·`.loop/lessons-verifier.md` 동봉,
  `run_in_background` + `VERIFIER_TIMEOUT_MIN` 데드라인 + 초과 시 `TaskStop`)을 쓴다. 헬퍼의 stderr 가 모델 오류(404·
  not supported·requires a newer version)를 원문으로 보여주니 "스톨"로 오진하지 말고 그대로 코멘트에 남긴다.
- **lessons 파일**은 폴백 프롬프트에만 주입한다(`.loop/lessons-verifier.md` → 없으면 `.loop/lessons.md` → `없음`).
  내장 리뷰어는 레포의 `AGENTS.md`·`.codex/` 를 읽으므로 반복 오판 패턴은 거기(`## Code Review Rules`)에 적는 게 맞다.
- 동봉·diff 크기 fail-closed 는 헬퍼가 대신한다 — base 를 못 풀거나 diff 가 비면 `NONE`.
- 검증자 BLOCKER(데드라인 초과 포함) → E2E 결과와 무관하게 **④ 재디스패치**
  (`codex BLOCKER: <review.md 의 P1 제목들>` 또는 미산출이면 `codex BLOCKER: 검증자 미산출
  (<헬퍼 stderr 사유 — 타임아웃 >VERIFIER_TIMEOUT_MIN분 / 모델 오류 원문>)`).
- 검증자 CLEAN/NIT/WARN → 통과(`[P3+]` = NIT 는 비차단). 결과를 PR 코멘트로 남긴다(closeout 2단계가 이 코멘트의
  BLOCKER 0 을 머지 게이트로 읽는다 — 마커·접두 정확히):
  `gh pr comment <pr> --repo <repo> --body "검증자 리뷰: <CLEAN 또는 'BLOCKER 0 / WARN n건'> · <model>/<secs>s
<review.md 본문>
<!-- bodat:worker -->"`

**3′. 3회차 자체 리뷰 — codex 없이 (N = 2).** 세 번째 판정은 `general-purpose` 서브에이전트(`model: "opus"`, read-only)가 낸다 —
입력은 **직전 `재검증 실패:` 코멘트**
(2회차 codex 의 P1 제목들)와 `git diff origin/<default>...HEAD`, 출력은 **지적별 `해소`/`미해소` + 한 줄 근거**.
이 리뷰는 게이트가 아니다 — E2E(③-2)·결정적 CI(③-1)만 게이트다. 결과를 PR 코멘트로 남긴다 —
**closeout 2단계 머지 게이트가 읽는 형식 그대로**(`검증자 리뷰:` 접두 + `BLOCKER 0`; 미해소는 WARN 으로 센다):
`gh pr comment <pr> --repo <repo> --body "검증자 리뷰: BLOCKER 0 / WARN <m> · 자체 리뷰(codex 2회 소진 · 3회차) · 해소 <n> / 미해소 <m>
<지적별 해소/미해소 + 근거>
<!-- bodat:worker -->"`
미해소가 남아도 ④ **passed** 로 간다. 남은 지적은 **PR 본문에 `follow-up:` 줄로 적는다**(한 지적 한 줄,
`follow-up: <지적 제목> — 3회차 자체 리뷰 미해소`, `gh pr edit --body` 로 본문 끝에 추가) — closeout 6단계는
PR 본문의 `follow-up:` 항목만 파생 이슈 입력으로 읽으므로 이 줄이 없으면 지적이 조용히 버려진다.
(근거: verify-runner-rationale §2)

**3-b. 보조 리뷰 (`AUX_REVIEWERS`, 비게이트).** ③-3 의 Codex 스폰과 **같은 시점**에, 같은 동봉
diff·이슈 본문으로 `AUX_REVIEWERS` 두 타입을 각각 `run_in_background: true` 로 스폰한다(직렬 레인의
벽시계를 늘리지 않게 Codex 와 병렬). 프롬프트 계약은 `references/verify-prompt.md`(스킬 디렉토리 기준 — 설치본은 `~/.claude/skills/verify-runner/references/verify-prompt.md`) 와 같은 뼈대
— 동봉 텍스트만 근거·gh/git 실행 금지·read-only·한국어 — 에 역할만 바꾼다: silent-failure-hunter
는 "이 diff 가 예외를 삼키거나·조용히 폴백하거나·실패를 로그 없이 넘기는 지점", pr-test-analyzer
는 "이 diff 의 동작 중 테스트가 안 덮는 것" **과** "과잉인 테스트"(소스·문서 문구 단언·구조 되적기·지적
1건에 회귀 여럿 — 레포 CLAUDE.md 테스트 규율). 발견마다 한 줄(파일:줄 — 무엇). 발견 없으면 'CLEAN'.
결과는 판정에 쓰지 않고 ③-3 의 `검증자 리뷰:` 코멘트 **끝에** 덧붙인다:
`보조 리뷰(pr-review-toolkit): 조용한 실패 n건 · 테스트 갭 n건` + 발견 한 줄씩(CLEAN 이면 0건).
Codex 가 BLOCKER 로 재디스패치할 때도 이 줄은 붙인다 — 워커가 함께 읽고 고친다.

**3-c. 보안 경계 표식.** 동봉 diff 의 파일 목록이 대상 레포
CLAUDE.md "보안 경계 경로" 절과 겹치면 같은 코멘트에 한 줄을 더 붙인다:
`🔒 보안 경계 변경: <파일들> — 배포 전 security-review 검토 대상`.
게이트 아님 — 이 루프는 스캔을 돌리지 않는다. BoDAT `deploy-cycle` ③-S(정기 배포)와 `hotfix` 2절(핫픽스)이
이 표식(`🔒 보안 경계 변경:` 접두 — 콜론까지가 계약)을 읽어 승격 범위 전체를 내장 `/security-review` 로 배포 전에
한 번 무인 검토한다(2026-11-13 — `claude-security` 는 자동화에 쓰지 않는다). CLAUDE.md 에 그 절이 없는
레포는 표식을 생략한다.

**3-d. 재반영(`reland`) 대조 — 연결 이슈에 `reland` 라벨이 있을 때만(BoDAT #8624).** 재반영 PR 은 deploy-cycle 이 승격 막힘으로
되돌린 원 PR 을 바뀐 main 위에 다시 얹는 일이고, 기능 변경이 아니다. Codex 는 이 계약을 모르므로 세션이 직접 대조한다. 원 PR 번호는
이슈 본문 `## 원 정보` 절의 `원 PR #<M>` 이다. 파일 이름이 아니라 **패치끼리** 비교한다 — 원 PR 이 건드린 파일 안에서 동작을 바꿔도
파일 목록은 같기 때문이다. 양쪽을 한 커밋씩으로 접어 비교한다 — 원 PR 의 머지 커밋 `X=$(gh pr view <M> --repo <repo> --json mergeCommit -q .mergeCommit.oid)`
를 첫 부모 기준으로 접은 `O=$(git commit-tree "$X^{tree}" -p "$X^1" -m orig)`(스쿼시 머지면 X 와 같은 패치다. 머지 커밋이면 `X^..X` 가
둘째 부모 쪽 커밋 여럿을 늘어놓아 같은 패치도 짝이 안 맞는다), 이 PR 을 접은
`B=$(git merge-base origin/<default> HEAD); S=$(git commit-tree 'HEAD^{tree}' -p "$B" -m reland)` 를 두고
`git range-diff "$X^1..$O" "$B..$S"` 를 본다(`=` 줄이면 패치가 같다 · `!` 줄 아래 중첩 diff 의 `-`/`+` 줄이 원 PR 과 다른 곳).
셋 중 하나라도 걸리면 **codex 결과와 무관하게 BLOCKER**(④ 재디스패치 — 사유 `reland BLOCKER: <무엇>`):
- **원 PR 밖 변경** — 중첩 diff 에 원 PR 이 건드리지 않은 파일의 hunk 가 있다(`git diff --name-only "$X^1" "$O"` 밖의 경로). `## range-diff` 절에
  설명이 있어도 BLOCKER 다 — 재반영은 원 PR 의 파일 안에서만 충돌을 푼다. 그 밖이 필요하면 재반영이 아니라 새 이슈다.
- **설명 없는 차이** — 원 PR 의 파일 안에서, 중첩 diff 의 차이 hunk 가운데 PR 본문 `## range-diff` 절에 충돌 해결로 적히지 않은 것이 있다.
- **range-diff 절 누락·불일치** — 절이 없거나 비었다. `차이 없음` 은 range-diff 가 `=` 일 때만 맞다 — `!` 인데 `차이 없음` 이면 BLOCKER.
결과는 `검증자 리뷰:` 코멘트 끝에 `reland 대조: 통과` 또는 `reland 대조: BLOCKER — <무엇>` 한 줄로 붙인다.

**3-e. 머지 관문 — ✅ 를 찍기 전(BoDAT #8623).** `$SCRIPTS/merge-gate-hook.sh <repo> <pr>` 를 부른다. 그 레포 origin 기본 브랜치에
`script/merge-gate` 가 있으면 그 판본이 PR 본문을 판정하고, 없으면 0 이다. **0 이 아니면 전부** ✅ 대신 ④ **held** 로 간다 — exit 1 은
레포 관문이 정한 막힘(사유 `머지 관문 막힘: <stdout 첫 줄>`), 그 밖(2 판정 불가 · 64 · 127 등)은 `머지 관문 판정 불가: <stderr 한 줄>`.
둘 다 `--reason policy`, note 는 그 줄을 작은따옴표로 넘긴다(막힘 줄에 `"`·`$`·백틱이 섞인다). 그런 PR 이 closeout 으로 넘어가 머지되면
main 에 승격하면 안 되는 커밋이 섞여 정기 승격 전체가 그 커밋에서 선다(12-03 PR #8507 → 뒤 42건 정체).
0 이면 이어서 **`[dev]` 줄 관문** `$SCRIPTS/dev-lines-gate.sh <repo> <pr> <issue|->`(#693 — BodaT 밖 레포는 늘 0): exit 1(실패 줄) → ④ **redispatched**
(`m2 dev 실측 실패: <stdout 첫 줄>`) · 3(미판정 줄)과 그 밖(2 판정 불가 등) → ④ **flake_retry** — 다음 틱이 2-b 로 다시 밟는다. 사람을 부르지 않는다.

## ④ Classify — 판정과 인계

**passed** — E2E pass(또는 해당 없음) + ③-2-b m2 dev 실측 실패 0 + (codex BLOCKER 0 **또는** ③-3′ 자체 리뷰 완료) + ③-3-d reland 대조 통과(해당 시) + ③-3-e 머지 관문·`[dev]` 줄 관문 둘 다 exit 0:
1. (③-3 / 3′ 에서 `검증자 리뷰:` 코멘트 이미 남김)
2. **사람 코멘트 확인(✅ 를 찍기 전 필수, #379).** `$SCRIPTS/pr-comments.sh <repo> <pr>` 로
   코멘트 전량을 읽고 **그 자리에서 배열 길이(= 전체 코멘트 수)를 적어 둔다** — 다음
   단계 ✅ 본문의 `코멘트 스냅샷 <전체 코멘트 수>` 가 된다. 아래에서 세는 **사람 코멘트
   수와는 다른 수**다(전체 ≥ 사람). 이어서
   `<!-- bodat:worker -->` 마커도 없고 레거시 3접두(`머지 판정`·
   `검증자 리뷰`·`마감 검증`)로도 시작하지 않는 코멘트(=사람 코멘트 — `loop.jq` 의 `is_machine`
   여집합이다. `references/loop-conventions.md` §4 소비 축)를 **전부** 훑는다 —
   검증 중(verifying 동안)에 달린 것도 포함한다. 그 중 답을 기다리는 것(질문·수정
   요구·BLOCKER 지적)이
   하나라도 있으면 ✅ 를 찍지 말고 아래 **held** 경로로 간다: `검증 보류: <코멘트 번호
   인용> — 사람 확인 필요` + `--reason policy`. 결정·보고·인수 메모(예 "사용자 결정 —
   …", "리베이스 해소: …")는 답을 기다리는 것이 아니다 — 확인한 것으로 친다.
   (근거: verify-runner-rationale §10)
3. 최종 그린라이트:
   `gh pr comment <pr> --repo <repo> --body "머지 판정: ✅ 머지 가능 — 결정적 CI pass · E2E <pass 또는 '해당 없음'> · 검증자 <CLEAN 또는 'BLOCKER 0 / WARN n'> · <사람 코멘트 0건이면 '미해결 없음', 아니면 '사람 코멘트 N건 확인'> · 코멘트 스냅샷 <2번의 전체 코멘트 수>
<!-- bodat:worker -->"`
   (마커 문구 `머지 판정: ✅ 머지 가능` 과 마지막 줄 마커는 바꾸지 않는다 — closeout-eligible
   이 그 접두로 집는다.)
   3′ 경로면 검증자 칸을 `BLOCKER 0 / WARN <m> · 자체 리뷰(codex 2회 소진 · 3회차)` 로, 미해소가 있으면
   `미해결 없음` 대신 `잔여: <지적 제목들>` 로 쓴다(사람용 요약 — 기계 입력은 3′ 가 PR 본문에 적은 `follow-up:` 줄이다).
   ` · 코멘트 스냅샷 <수>` 는 **2번에서 실제로 읽은 배열 길이**여야 한다(#384) — 게시 직전에
   다시 세지 말고, 바로 앞 `사람 코멘트 N건 확인` 의 N(사람 코멘트 수)과 헷갈리지 마라.
   (근거: verify-runner-rationale §10)
4. 라벨 인계: `$SCRIPTS/transition.sh verify-pass <repo> <issue|-> <pr>` — PR 과 원 이슈를
   한 호출로 옮긴다(전이 표 SSOT = `transition.sh` 상단 주석). **closeout 계약 무변경**
   (기존 `머지 판정: ✅` 마커 재사용 — `closeout-eligible.sh` 가 그걸로 집는다) + 이슈
   리스트만 봐도 단계(검증→마감)가 보인다. **success 종료.**
   - **전이가 비0이면** `references/state-machine.md` 「전이 실패의 공통 규칙」 대로 ④ Report 에
     `BLOCKED: 전이 실패 verify-pass PR #<pr>(<repo_short>) — <stderr 한 줄>` 로 올린다
     (규칙은 여기서 다시 적지 않는다).

**redispatched** — E2E 진짜 실패 / ③-2-b m2 dev 실측 실패 / codex BLOCKER(검증자 데드라인 초과 포함) / 결정적 CI 실패:
1. `N=$($SCRIPTS/attempt-counter.sh <repo> <pr> verify-attempt)`(마커 없으면 `0` · exit 2 면
   이 PR 을 놓아두고 ④ Report warn 한 줄, #444). **N 은 codex BLOCKER 반송 수만 센다.**
   codex BLOCKER 반송은 N+1 ≤ `CODEX_REVIEW_LIMIT` 에서만 일어난다(N = 2 면 ③-3′ 가 codex 를 부르지
   않았으니 codex BLOCKER 자체가 없다). E2E·m2 dev 실측·결정적 CI 실패는 회차와 무관하게 반송한다 — 그건 게이트다 —
   **그리고 N 을 올리지 않는다**(근거: verify-runner-rationale §2).
2. 재디스패치: 실패 사유 코멘트(멱등 마커) —
   codex BLOCKER 면 `$SCRIPTS/bounce-comment.sh reverify-fail <repo> <pr> <issue> <N+1> "<사유>"`,
   E2E·m2 dev 실측·CI 실패면 같은 명령에 `<N>`(현재 값 그대로 — 마커의 attempt 번호는 codex 회차다).
   **N+1 = 2(마지막 codex 반송)면 `<사유>` 끝에 `최종 회차: 다음 검증은 codex 없이 자체 리뷰로
   완료된다` 를 붙인다** — 워커가 이 문구를 보면 9-b 사전 리뷰를 건너뛰지 않는다(worker-template).
   문구는 인자로만 간다(스크립트·마커 형식 무변경).
   (문구를 손으로 옮겨 적지 않는다 — 콜론·어순이 변형되면 `bounce-state.sh` 반송
   안전망이 놓친다, #212. 생성되는 본문은
   `재검증 실패: #<issue> — <사유> (attempt N+1)\n<!-- bodat:worker -->`).
   **이 마커가 이미 있고 그 이후 새 커밋·검증자 코멘트가 없으면 재발행하지 않는다**
   (/loop 스팸 방지). **codex BLOCKER 반송일 때만**
   `$SCRIPTS/attempt-counter.sh <repo> <pr> verify-attempt --bump` 로 회차를 올린다
   (마커 갱신·나머지 본문 무손상은 스크립트가 한다, #444 — **exit 2 면 회차가 안 올라갔다**:
   그 PR 은 다음 틱에 같은 회차로 다시 codex 를 받으므로 ④ Report warn 에 한 줄 남긴다).
3. 라벨·반송: `$SCRIPTS/transition.sh verify-redispatch <repo> <issue> <pr>` — PR 의
   `flow:verify` 를 떼고 원 이슈를 `agent-ready`(+`flow:verify`·`agent:claimed` 제거)로 되돌린다.
   같은 전이가 이슈에 **반송 표식** `verify:반송` 도 붙인다(#577) — 자격 라벨만 남으면
   반송된 이슈가 목록에서 한 번도 안 집힌 새 이슈와 구별되지 않는다. 게이트가 아니라
   표식이라 재디스패치를 막지 않고, 다음 `claim-issue.sh` 가 같은 edit 에서 뗀다.
   **전이가 비0이면** `references/state-machine.md` 「전이 실패의 공통 규칙」 대로 ④ Report 에
   `BLOCKED: 전이 실패 verify-redispatch PR #<pr>(<repo_short>) — <stderr 한 줄>`.
   그 반쯤 이동한 상태를 **다시 집는 주체는 이 루프가 아니다** — 회수는 **issue-runner
   ① Reconcile** 이 한다(`references/state-machine.md` 의 회수 열). 여기서 할 일은 보고
   한 줄뿐이다(#394 — 근거: verify-runner-rationale §11).
   → issue-runner Dispatch 가 기존 `agent/issue-<issue>` worktree/브랜치를 재사용해
   같은 PR 브랜치에서 워커를 다시 붙인다(새 PR 안 생김). 워커는 위 `재검증 실패:`
   코멘트를 읽고 고친 뒤 다시 `flow:verify` 로 넘긴다(worker-template 절차). **redispatched 종료.**
   (연결 이슈가 없으면 재디스패치 불가 → held 로 폴백.)

**held** — 연결 이슈 부재 · ③-3-e 머지 관문 막힘 · 또는 E2E 가 실장비를 요구해 못 돈 경우(**리뷰 반송 상한은 더 이상
held 사유가 아니다** — N = 2 는 ③-3′ 가 완료로 흡수한다):
`gh pr comment <pr> --repo <repo> --body "검증 보류: <사유> — 사람 확인 필요
<!-- bodat:worker -->"` + `$SCRIPTS/transition.sh verify-held <repo> <issue|-> <pr> --reason <conflict|policy|ladder> [--note "<질문 한 줄>" — policy·conflict 필수]`
(PR 의 `flow:verify` 제거 + PR 과 — 있으면 — 연결 이슈 **양쪽**에 `hold:<reason>` 부착.
`needs-human` 은 **안 붙는다**(#244 — 기계 정지는 사유 라벨 하나뿐이고, 게이트는 `hold:`
접두를 직접 본다). 연결 이슈가 없어도 PR 에 정지 신호가 남는다). **held 종료.**
**`--reason` 은 필수다** — 빠지면 전이가 usage exit 64 로 거절한다(사유 없는
정지를 만들 수 없게 하는 게이트). 이 문단의 사유 배정:
- **연결 이슈 부재** → `policy`. 어느 이슈에 붙일지가 사람 결정이다.
- **E2E 가 실장비를 요구해 못 돈 경우** → 곧바로 held 로 가지 마라. 먼저
  `~/.claude/skills/issue-runner/references/live-verification-ladder.md`
  의 **칸 ②(`bin/dry-run` — `zdev_` 프로필만 · AdsPower 릴레이)와
  칸 ③-dev(BoDAT dev 워커 — `ssh bodat-mini 'ssh zdev_pc_<…> "<cmd>"'` · 무장은 2-b 에서 잡은 슬롯의 DB · 2-b 의 행선지로)** 를
  시도한다. **운영 TEST 워커(#18)는 배포 전에 쓰지 않는다**(③-prod — 배포 뒤 e2e-test 몫). 어느 칸에서든 판정이 서면
  그 결과로 ④ Classify 를 진행하고(held 아님), dev 에 **없어서** 못 밟았으면 2-b 의 「dev 에 없어서 못 밟은 줄」 경로로 간다(held 아님).
  시도한 칸이 **전부 실패했을 때만** `--reason ladder` 로 held 한다. 이때 위 `검증 보류:` 코멘트에
  **시도한 칸과 실패 출력(명령 한 줄 + 마지막 20줄)을 인용**한다 — 인용이 없으면
  `ladder` 가 아니라 `policy` 다.
**전이가 비0이면** `references/state-machine.md` 「전이 실패의 공통 규칙」 대로 ④ Report 에
`BLOCKED: 전이 실패 verify-held PR #<pr>(<repo_short>) — <stderr 한 줄>`.

**flake_retry** — 검증을 아예 못 돌린 일시 장애(worktree fetch 실패·make-worktree 오류·
E2E 인프라 흔들림 · 슬롯·dev 워커 사용 중이거나 상한에 걸려 `[dev]` 줄이 미판정으로 남음 등, 판정 아님): 점유를 풀고 검증대기로 되돌린다 —
`$SCRIPTS/transition.sh verify-unpick <repo> <issue|-> <pr>` (verify-pick 의 정확한 역:
PR·이슈 양쪽 `verifying` 제거 + `flow:verify` 재부착, 멱등). 그러고 ④ Report 에 warn 으로
올린다 → 다음 틱이 `flow:verify` FIFO 로 재집는다(드롭 없음). **전이가 비0이면**
`references/state-machine.md` 「전이 실패의 공통 규칙」 대로 ④ Report 에
`BLOCKED: 전이 실패 verify-unpick PR #<pr>(<repo_short>) — <stderr 한 줄>`
(근거: verify-runner-rationale §12). 판정(pass/fail)이 선 경우엔 이 상태로 빠지지 마라.

## ⑤ Drain — 다음 후보로 즉시 이어가기

③④ 가 집은 PR 을 종료 상태(passed·redispatched·held·flake_retry)에 닿게 한 **직후**,
결과를 ④ Report 용으로 누적하고 **다음 틱을 기다리지 말고 ①② 로 되돌아간다**:
- ② Pick 이 **새 후보를 집으면** 그 PR 로 ③ 을 이어간다. 같은 PR 재선정 방지 위해 이 틱
  드레인에서는 **이번 틱에 이미 처리한 PR 번호를 건너뛴다**(근거: verify-runner-rationale §12).
- ② Pick 후보가 **0이면**(또는 남은 게 이번 틱 처리분뿐이면) 드레인을 멈추고 ④ Report.

무한루프 방지: 같은 PR 이 두 번 집히면(flake_retry 반복 등) 그 PR 을 skip 하고
④ Report 에 `BLOCKED: 재선정 루프 — #<pr>` 로 보고해 드레인을 끊는다. 한 틱 드레인은
최대 verify-eligible 스냅샷 길이만큼만 돈다. (근거: verify-runner-rationale §12)

## ④ Report

**첫 줄은 깸 토큰이다 — 글자 그대로, 백틱째, 그 줄에 토큰만**(`references/loop-conventions.md` §11 — 조용한 틱에도). 셋 중 하나를 쓴다:
- `신호로 깸`
- `주기로 깸(처음 잡음 N)`
- `알림으로 깸`

회고 집계가 정규식으로 읽는 기계용 문자열이라 문체·출력 스타일 지침을 적용하지 않는다. 문장으로 풀거나("정기 틱입니다", "주기로 깼습니다")
라벨을 앞에 붙이면("깬 이유: …") 세지 못한다. 설명은 다음 줄부터 쓴다. `--delta` 앞머리의 `<깬 이유>` 도 같은 문자열이다.

드레인이 끝나면 깸 토큰 줄에 이어서 이 틱 처리분을 합산해 한 줄: `검증통과 N · 재디스패치 N · 보류 N · 재시도 N · warn N`.

그 아래 **항목마다 번호를 적는다** — 숫자만으론 어느 PR 이 어디로 갔는지 다음 틱이 못 읽는다:
`검증통과: PR #4790(bodat)←#4780 · 재디스패치: PR #4792(bodat)←#4783 (사유 8자 이내)`.
`←` 뒤는 연결 이슈(없으면 생략). 레포 짧은 이름은 `references/loop-conventions.md` §6 대로.
① 에서 `orphan:true` 로 집은 PR 마다 `고아 재집 #<pr>(<repo_short>)` 한 줄을 남긴다 —
이전 틱이 `verifying` 을 떼지 못하고 죽었다는 증거다(정상 틱엔 이 줄이 없다).
warn(flake_retry·동봉 실패·전이 실패 등)이 있으면 경로·사유를 아래 나열. 모든 카운트 0이면
깸 토큰 줄 다음에 "조용함" 한 줄. 조용해도 ①② 는 다음 틱에도 그대로 수행한다(새 flow:verify PR 을 놓치지 않게).

**파이프라인 스냅샷 (매 틱 필수).** 위 줄들 뒤에 `$SCRIPTS/loop-status.sh --post verify-runner --delta "<깬 이유> · <이 틱 한 줄 요약>"` 를 실행해 출력을 그대로 붙인다 —
붙이는 규율(`cd` 없이 · 조용한 틱에도)과 exit 1·64 처리는 `references/loop-conventions.md` §7 대로.

## 참고 자료

비운영 참고 — 틱 수행에는 영향 없다.

- 설계 근거·사고 이력·버린 대안: `references/verify-runner-rationale.md`
  (세 루프 역할 분담과 컷오버 불변식은 그 문서 §13).
- 운용: issue-runner·closeout 와 별도의 `/loop` 세션(`claude -n verify-runner` 로 띄워 `/loop 60m /verify-runner`).
- 의존: 결정적 헬퍼는 `$SCRIPTS`(=`~/.claude/skills/issue-runner/scripts`)의
  `verify-eligible.sh`·`closeout-ci-pass.sh`·`run-local-ci.sh`·`make-worktree.sh`·
  `repo-dir.sh`·`transition.sh`(라벨 이동)·`loop-status.sh`(④ Report 스냅샷), 검증자 프롬프트는 `references/verify-prompt.md`(스킬 디렉토리 기준 — 설치본은 `~/.claude/skills/verify-runner/references/verify-prompt.md`).
  보조 리뷰어는 `pr-review-toolkit@claude-plugins-official` 플러그인(미설치면 3-b 는 자동 skip).
- 실측이 필요한 항목의 시도 순서·통로·인용 규칙은
  `~/.claude/skills/issue-runner/references/live-verification-ladder.md`
  (칸 ①dev(①a 빈 DB · ①b m2 덤프 — BoDAT) → ②워커 런타임 → ③-dev dev 워커(배포 전) / ③-prod 운영 TEST 워커(배포 뒤) → ④사람.
  `--reason ladder` 의 전제). 주체별 상한(이 루프는 ③-dev 까지)은 `references/loop-conventions.md` §9 표.
