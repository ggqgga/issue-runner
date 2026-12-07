<div align="center">

<img src="assets/banner.svg" alt="issue-runner — Claude Code 를 위한 이슈→PR 자율 루프" width="100%">

<p>
  <a href="README.md">English</a> &nbsp;·&nbsp; <strong>한국어</strong>
</p>

<p>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-yellow.svg"></a>
  <img alt="Platform: macOS · Linux" src="https://img.shields.io/badge/platform-macOS%20%C2%B7%20Linux-blue.svg">
  <img alt="Runs on Claude Code" src="https://img.shields.io/badge/Claude_Code-%2Floop-8957e5.svg">
  <img alt="Requires gh + jq" src="https://img.shields.io/badge/requires-gh%20%C2%B7%20jq-2ea043.svg">
  <img alt="Deploy: deploy-cycle lane" src="https://img.shields.io/badge/deploy-deploy--cycle_lane-d29922.svg">
</p>

<p><strong>이슈&nbsp;→&nbsp;PR 공장. 루프가 <code>main</code> 을 소유하고, 릴리스는 deploy-cycle 레인 몫.</strong><br>
검증·머지까지 잇는 도크 <code>/closeout</code> 과 짝을 이룬다.<br>
두 루프, 한 레포, 배포 게이트는 deploy-cycle 레인이 돈다.</p>

</div>

---

issue-runner 는 [Claude Code](https://claude.com/claude-code) 를 위한 **루프 엔지니어링 디스패처**다. `/loop` 로 돌리면 매 틱마다 GitHub 계정 전체에서 `agent-ready` 라벨이 붙은 이슈를 훑어, 하나를 집어 격리된 git worktree 에서 구현하고 PR 을 연다 — 그리고 다음으로 넘어간다. 사람은 이슈 큐를 큐레이션하고 PR 을 리뷰한다. 그 사이의 모든 일을 루프가 한다.

> 📊 **실전 기록 —** [실전 가동 케이스 스터디](Docs/2026-06-12-live-run-case-study.md): 비공개 Rails 레포에서 첫 무인 배치를 돌린 실측 수치·타임라인·무엇이 깨졌는지.

## 목차

- [왜 issue-runner 인가](#왜-issue-runner-인가)
- [동작 원리](#동작-원리)
- [빠른 시작](#빠른-시작)
- [루프에 태울 이슈 쓰기](#루프에-태울-이슈-쓰기)
- [루프 삼형제 — 공장·레인·도크](#루프-삼형제--공장레인도크)
- [배포 — main·release 와 배포 게이트](#배포--mainrelease-와-배포-게이트)
- [가드레일](#가드레일)
- [설치](#설치) · [운영](#운영) · [전제 조건](#전제-조건)
- [참고 자료](#참고-자료) · [라이선스](#라이선스)

## 왜 issue-runner 인가

코딩 에이전트는 코드를 짤 수 있다. 병목은 그 *주변* 전부다 — 다음 준비된 이슈를 고르고, 깨끗한 작업공간을 띄우고, PR 을 초록불로 유지하고, 머지 뒤를 정리하고, 폭주한 에이전트가 오후를 통째로 태우지 않게 막는 일.

**issue-runner 는 그 "주변" 을 도는 루프다.** 사람은 두 가지만 한다 — 이슈 큐를 큐레이션하고, PR 을 리뷰·머지한다. 그 사이 디스패처가 무인으로 돈다: claim → 격리 worktree 에서 구현 → PR → 반복.

켜두고 자리를 비워도 되는 두 가지 속성:

- **절대 머지하지 않는다.** 설정이 아니라 하드 불변이다. 머지는 사람 몫으로 남는다 — 옵트인하면 *별도* 루프([`/closeout`](#루프-삼형제--공장레인도크))가 맡는다.
- **모든 가드레일이 최악의 경우를 상한으로 묶는다.** 동시성 제한, PR 당 보수 서킷 브레이커, 이슈당 타임박스, 열린 PR 배압. 자리를 비운 대가는 유한하며, 레포 전체가 아니다. [가드레일](#가드레일) 참조.

상태의 단일 진실 원천은 **GitHub 자체** — 라벨·assignee·PR 상태다. 손상되거나 어긋날 로컬 상태 파일이 없고, 매 틱 현실과 대조하므로 루프를 언제 멈췄다 재개해도 된다.

### 하네스가 아니라 오케스트레이션 레이어

오해 없이 말하면 — issue-runner 는 분명 에이전트를 *오케스트레이션*한다: 워커를 스폰하고 생애주기를 관리하고 가드레일을 쥔다. 그 점에선 하네스적이다. 다만 *일부러* **자체 런타임이 아니다** — 바이너리·데몬·에이전트 엔진을 스스로 들고 있지 않다. Claude Code 의 하네스를 **타는** 얇은 **스킬**(+결정론 bash)이고, 그걸 내 이슈 백로그로 향하게 한다 — 이미 쓰는 에이전트를 교체가 아니라 **조합**한다. 그 선택이 성격 전부를 규정한다:

- **설치하거나 띄울 게 없다.** bash 스크립트 ~15개와 마크다운을 `~/.claude/skills` 에 심링크할 뿐. 런타임도, 컴파일도, 백그라운드 서비스도 없다 — 반나절이면 전체를 읽고 레포에 무슨 짓을 하는지 정확히 감사할 수 있다.
- **상태의 유일 원천은 GitHub.** 백업·손상·동기화할 독자 세션 파일이 없다(작은 `.loop/lessons.md` 캐시 예외). 진실이 라벨·PR 에 있으므로 어떤 중단 뒤에도 깨끗이 재개하고, 순수 `gh` 로 전부 조회된다.
- **작업이 아니라 백로그를 비운다.** 다음 준비된 이슈를 스스로 골라, 옵트인한 모든 레포에 걸쳐 무인으로 워커 함대를 굴린다. 목표는 네가 운전하는 한 문제의 깊이가 아니라, 네가 큐레이션하는 큐의 처리량이다.

자체 런타임으로 한 작업을 깊게 모는 독립 러너가 필요하면 그런 걸 써라. 자리를 비운 사이 `agent-ready` 백로그가 Claude Code 위에서 조용히 리뷰 가능한 PR 로 바뀌길 원하면, 그게 이것이다.

## 동작 원리

단일 디스패처 스킬(`/issue-runner`)을 `/loop` 로 주기 실행한다. 매 **틱**은 네 단계를 순서대로 수행한다:

| 단계 | 하는 일 |
|---|---|
| ① **Reconcile** | claim 된 이슈 전수 점검 — 머지/거부된 PR 정리, 죽은 claim 해제, 교훈(lessons) 기록 |
| ② **Maintain** | 열린 PR 보수 — CI 실패 수리, 리뷰 코멘트 해결, base conflict rebase |
| ③ **Dispatch** | 남는 슬롯만큼 신규 이슈 claim → worktree 생성 → 백그라운드 워커 투입 |
| ④ **Report** | 한 줄 요약 — `정리 N · 보수 N · 신규 N · 대기 N · warn N` |

워커는 PR 을 열기 전에 새 컨텍스트의 **사전 리뷰어** 하나를 중첩 스폰한다(`general-purpose`, 비게이트, fail-open, 1라운드 — `references/worker-template.md` 9-b). 명백한 스펙·correctness 누락을 검증 레인 전에 걸러 verify-runner 반송을 줄인다. 워커는 매 커밋마다 push 하므로 worktree 는 언제 버려져도 되는 상태다. 루프가 버리지 않는 유일한 예외는 dirty/미push worktree — 안전하게 **보존하고 warn** 한다. 그때만 사람이 확인한다.

## 빠른 시작

```bash
# 1. clone 후 Claude Code 스킬 디렉토리에 symlink (위치는 자유)
git clone https://github.com/ggqgga/issue-runner ~/Projects/refs/issue-runner
mkdir -p ~/.claude/skills
ln -s ~/Projects/refs/issue-runner ~/.claude/skills/issue-runner

# 2. 레포를 루프에 옵트인 (라벨 세트 생성 + 머지 브랜치 자동삭제 설정)
~/.claude/skills/issue-runner/scripts/setup-labels.sh <owner/repo>
```

3. **이슈 작성.** 워커는 기획 맥락을 전혀 공유하지 않는다 — **이슈 본문이 유일한 스펙**이다. 구체적·검증가능한 수용 기준(`- [ ]`)과 실행할 검증 명령을 담은 `## Test plan` 을 적는다.

4. **라벨 부착 후 루프 실행.** Claude Code 에서:

   ```bash
   gh issue edit <N> --repo <owner/repo> --add-label agent-ready --add-label P2
   ```
   ```
   /loop 5m /issue-runner
   ```

5분마다 틱이 돈다: 디스패처가 이슈를 claim 하고, 백그라운드 워커가 구현해 PR 을 연다. 사람이 리뷰·머지하면 다음 틱의 Reconcile 이 worktree 를 정리하고 넘어간다.

> **자연어로도 된다.** Claude Code 는 스킬 설명으로 라우팅하므로 "이슈 루프 돌려줘", "이 이슈 루프에 넘겨줘" 같은 말도 같은 곳에 닿는다. 전체 절차는 [설치](#설치)·[운영](#운영) 참조.

## 루프에 태울 이슈 쓰기

전체가 제대로 돌지 마는지를 가르는 급소다. 워커는 네 기획 맥락을 **하나도** 공유하지 않는다 — **이슈 본문이 곧 스펙 전부**다. 모호한 이슈는 모호한 PR 을 만드는 게 아니라, **엉뚱한 문제를 자신 있게 푼** PR 을 만든다. 이 앞문만 제대로 잡으면 이후는 쉽다.

그래서 레포는 그 앞문으로 두 번째 스킬 **[`/loop-issues`](skills/loop-issues/SKILL.md)** 를 함께 담는다 — 무인으로 구현 가능한 이슈만 `agent-ready` 로 통과시키는 게이트다. **세 모드**가 있고, 전부 자연어로 닿는다:

- **이슈 하나 마감** ("이거 루프에 태워줘") — 지금 보는 이슈를 체크리스트에 통과시키고, **통과할 때만** `agent-ready` + 우선순위를 붙인다. 미달이면 잘못된 디스패치 대신 **뭐가 빠졌는지 목록**을 돌려준다.
- **계획에서 생성** ("루프 이슈로 만들어줘" / "이거 루프로 태울 예정이야") — 아직 이슈가 아닌 일이면, 스펙을 **새 이슈**로 써 넣고 — *high* 난이도는 `Blocked by #N` 로 직렬화한 sub-issue 로 분해하거나 **`## Plan`**(번호 task + 각 task가 건드리는 파일 + task별 검증 명령)을 첨부해 — 이어서 마감한다. 이 **계획→이슈** 단계가, 큰 아이디어를 하나의 거대·모호한 티켓이 아니라 루프에 태울 수 있는 일로 바꾸는 지점이다.
- **백로그 트리아지** ("루프로 진행할 수 있는 이슈 분석해줘") — **옵트인된** 레포(라벨 세트가 있는)를 훑어, 이미 `agent-ready`/`agent:claimed`/`needs-human` 붙은 이슈는 건너뛰고, 나머지를 **READY / FIXABLE / UNFIT** 로 분류하며 고칠 수 있는 건 보완안을 제안한다. 승인 전에는 아무것도 재라벨하지 않는다.

세 모드가 공통으로 강제하는 체크리스트, 요약하면: **자기완결 스펙** · **체크박스 수용 기준**("잘 동작" 금지) · 실제 명령이 든 **`## Test plan`** · `Blocked by #N` 라인의 **의존성** · **우선순위** 라벨 · **epic → 분해, leaf 에만 라벨** · **레포 준비**(라벨 세트 + 레포 `CLAUDE.md` 의 빌드/테스트 명령) · 같은 모듈을 건드리는 다른 in-flight 이슈와 **충돌 없음** · 그리고 **난이도** 판단(high 는 분해 또는 `## Plan` 먼저). `agent-ready` 는 이 모든 걸 마친 뒤 **맨 마지막**에 붙인다 — 디스패처는 임의로 붙이지 않는다.

## 루프 삼형제 — 공장·레인·도크

issue-runner 는 **공장**이다 — PR 을 생산하고 절대 머지하지 않는다. 두 *옵트인* 루프가 마감을 잇고, 각각 자기 `/loop` 세션에서 돈다:

| 루프 | 역할 | 머지? |
|---|---|---|
| [`/issue-runner`](SKILL.md) | 이슈 → 구현 → **PR** (생산) | **안 함** (불변) |
| [`/verify-runner`](skills/verify-runner/SKILL.md) | 느린 외부툴 검증 — E2E `test:system` + codex 리뷰, 한 번에 PR 하나 (검증) | 안 함 |
| [`/closeout`](skills/closeout/SKILL.md) | 초록불 PR → 머지 · 문서 reconcile · 배포준비 · 파생발행 (마감) | **독점** |

```mermaid
flowchart LR
  A["agent-ready<br/>이슈"] --> R["issue-runner<br/><i>생산</i>"]
  R -->|PR 오픈| V["verify-runner<br/><i>검증</i>"]
  V -->|"판정 ✅"| C["closeout<br/><i>마감</i>"]
  C -->|main 머지| G["배포 대기<br/>이슈"]
  G -.->|레인 인계| D["deploy-cycle 레인:<br/>검증 → 승격 → 배포"]
  V -.->|실패 반송| R
```

세 루프가 충돌하지 않는 이유는 소유권이 **라벨 경계**이기 때문이다: closeout 이 PR 을 집으면 `harvesting` 라벨을 달고, issue-runner 는 `harvesting` PR 을 건드리지 않는다. verify-runner 도 `flow:verify` PR 을 같은 방식으로 점유한다. closeout 은 한 틱에 PR 하나를 끝까지 마감하며(`MAX_CLOSEOUT = 1`), 페이스는 `/loop` 주기로 조절한다. 그리고 자율에는 천장이 있다 — 루프는 `main` 머지·계획문서 reconcile·후속 이슈 발행까지 무인으로 하지만, **프로덕션 배포는 closeout 이 하지 않는다** — closeout 이 "배포 대기" 이슈를 발행하고 거기서 멈추면, 그 이슈를 **deploy-cycle 레인**이 집어 검증 → 승격 → 배포 → 종료를 무인으로 돈다. 여기서 머지는 항상 사람이 한다는 issue-runner 불변은 그대로다. 상세는 [`skills/closeout/SKILL.md`](skills/closeout/SKILL.md).

<details>
<summary><b>왜 검증 레인을 따로 두나?</b></summary>

<br>

검증(헤드리스 크롬 E2E + 외부 codex CLI)은 *느리다.* 예전엔 issue-runner 가 디스패치한 타임박스 워커 안에서 인라인으로 돌렸다 — 워커가 그 느린 일을 끝내기 전 죽거나 시간초과되면 PR 이 드롭됐고, 여러 워커가 동시에 뜨면 그만큼 배로 샜다. 검증을 **버리지 않고 매 틱 재집는 전용 루프**가 소유하면 드롭이 원천 불가하고, 엄격 직렬(`MAX_VERIFY = 1`)이라 크롬 부하가 한 세트로 고정돼 박스가 안 터진다. 이것이 생산 → 검증 → 마감 3루프 분리다.

</details>

세 루프가 라벨을 어긋나게 옮기지 않도록, 라벨 이동은 전부 `scripts/transition.sh` 한 곳을 지난다 — `transition.sh <전이> <owner/repo> <이슈|-> <PR|->` 가 PR 과 연결 이슈를 한 호출로 옮기고(전이 표는 그 파일 상단이 SSOT), 편집 뒤 라벨을 다시 읽어 어긋나면 exit 1·gh 실패면 exit 2 로 실패를 드러낸다. 그리고 "지금 무엇이 걸려 있는가"는 `scripts/loop-status.sh` 가 찍는다 — 라벨·PR 상태만 읽는 순수 읽기 스냅샷(쓰기 0)으로, 레포별로 **"누가 들고 있나"** 로 이름 지은 10줄 버킷(#276·#577) — 대기·**반송대기**·issue-runner·검증대기·verify-runner·마감대기·closeout·**보류**·needs-human·배포대기(`X대기` 는 그 루프가 집기 전, 루프 이름은 그 루프가 지금 들고 있음; 라벨 대응은 `agent-ready` 만 → `agent-ready`+`verify:반송` → `agent:claimed` → `flow:verify` → `verifying` → `flow:ready` → `harvesting` → `hold:*` → `needs-human`/`hold:conflict`+`full-cycle` → `deploy-wait`, 표는 `scripts/loop-status.sh` 머리 주석이 SSOT) — 과 창 안의 실패·파생·승격 대기, 그리고 불변식 warn(무소속 PR·단계 라벨 중복·미러 불일치·**정지 미러 불일치**·좌초형·블로커 needs-human·**워커 사망 의심**)을 낸다. PR 은 이슈 칸을 **6쌍**으로 미러한다(#281·#282 — 이슈 `agent-ready` 만 ↔ PR `flow:agent-ready`, `agent:claimed` ↔ `flow:claimed`, 그 뒤 `flow:verify`·`verifying`·`flow:ready`·`harvesting` 은 같은 이름): 대기 줄과 issue-runner 줄도 검증대기 줄처럼 연결 PR 을 `#i ← PR #n` 으로 그리고(이슈 칸과 일치할 때만), 어긋나면 양방향으로 warn `미러 불일치 — 이슈 flow:verify · PR flow:claimed` 가 뜬다(워커 칸 두 쌍은 PR 이 그 라벨을 달고 이슈가 정지 중이 아닐 때만 대조 — 홀드 전이는 그 둘을 일부러 안 맞춘다; 이슈 대기 칸 + PR `flow:claimed` 는 홀드 해제·claim 회수 뒤의 **재claim 대기** 모양이라 warn 대신 대기 줄에 붙는다). `무소속 PR` warn 은 단계 라벨이 **정말 하나도 없는** 열린 agent PR 만이다 — 라벨 0 PR(옛 워커·사람이 연 PR)에는 종전 인계 전 창(`HANDOFF_GRACE_MIN`, 기본 90분) 규칙이 폴백으로 남아 창 안이면 issue-runner 줄에 `← PR #n(인계 전)`, 밖이면 warn + 사망 의심 꼬리표다. `flow:claimed` PR 은 창과 무관하게 issue-runner 줄에 붙고, 창 밖인데 **claim 경과**(가장 최근 `agent:claimed` 시각 기준)도 창 이상이면 warn `워커 사망 의심 #i ← PR #n — agent:claimed 인데 N분 경과` 가 따로 뜬다(재디스패치 건은 claim 이 최근이라 안 뜬다). `반송대기` 도 `대기` 의 갈래다(#577) — 검증에서 반송된 이슈(`verify-redispatch` 가 이슈에 붙이는 `verify:반송`)만 따로 센다. 그 표식이 없던 시절엔 반송된 이슈와 한 번도 안 집힌 새 이슈가 목록에서 완전히 같아 보였다(둘 다 `agent-ready` 만 남는다). 게이트는 이 라벨을 읽지 않아 반송 건은 계속 후보로 나오고, `claim-issue.sh` 가 집는 그 edit 에서 뗀다(안전망은 `handoff-verify`·`release-labels.sh`). `막힘` 은 `대기` 의 갈래다 — `대기` 판정을 통과한 이슈 중 열린 블로커(본문 줄 시작의 `Blocked by #N` ∪ 라벨 `blocked-by:<N>` — 규칙의 SSOT 는 `eligible-issues.sh`)가 있는 건이 `#4986 ← #4985(needs-human)` 처럼 블로커와 그 버킷을 달고 내려간다(대기·반송대기에서 옮겨 온 것이라 `열림 N` 은 그대로 — 못 집는 쪽이 이긴다). 블로커 상태는 이미 받은 열린 이슈·열린 PR 목록 안에서만 판정해 **추가 gh 호출이 0** 이고, 블로커가 needs-human·배포대기(사람이 답해야 풀리는 게이트)면 블로커 기준으로 묶어 warn `블로커 needs-human #4985(bodat) — 하위 #4986 #4930 정체` 한 줄이 뜬다. `보류` 는 기계 정지 칸이다(#244) — `hold:*` 가 있는데 `needs-human` 이 없는 이슈(사다리 재개 대기 · `hold:policy` 재심 전 · 단독 `hold:conflict` 의 충돌 재개 대기, #345)가 사유를 달고 온다(`#4772(ladder)`). 단독 `hold:conflict` 는 사유 뒤에 **재개 횟수/상한**이 붙는다(`#43(conflict, 0/1)` — 횟수는 `<!-- conflict-resume: N -->` 마커 코멘트 수, 상한은 `CONFLICT_RESUME_LIMIT`; 조회는 needs-human 의 질문 조회와 같은 경로·같은 상한 `HOLD_NOTE_MAX` 를 쓰되 보류 conflict 이슈당 코멘트 조회 1회가 더 든다; 못 셌으면 횟수를 빼고 warn `재개 횟수 미확인`, #346). 우선순위는 `배포대기 > needs-human > 보류 > 단계 라벨(뒤 단계가 이김) > 막힘 > 대기` 로 단계 라벨보다 앞이고, 표시 순서는 그 역순(사다리 → 보류 → needs-human → 배포대기)이다 — 기계가 멈춘 건은 그 단계를 들고 있는 루프가 없기 때문이고, 이 칸이 없으면 그 이슈들이 `대기`(집을 수 있는 이슈) 로 읽힌다. needs-human 줄(`needs-human`, 그리고 사람이 `full-cycle` 로 인수한 `hold:conflict`)에는 사유 라벨(`hold:conflict`·`hold:policy`·`hold:ladder`)이 병기되고, 질문 한 줄이 필수인 `hold:policy`·`hold:conflict` 인데 **같은 사유의** `<!-- hold-note: <사유> -->` 코멘트가 없으면 `질문 없음` 이 함께 찍힌다(사람이 무엇을 답해야 할지 없는 홀드 — 마커는 홀드가 풀려도 남으므로 낡은 사유의 마커는 질문으로 세지 않는다) — 유무를 못 본 건은 `질문 없음` 으로 접지 않고 warn `질문 유무 미확인` 으로 낸다(조회 상한은 `HOLD_NOTE_MAX`, 기본 50). `closeout-dup` 으로 닫힌 PR 은 `중복종료` 로 따로 센다. `hold:ladder`·단독 `hold:conflict` 로 멈춘 이슈는 `scripts/resume-sweep.sh`(issue-runner ① Reconcile)가 `RESUME_AFTER_MIN` 뒤 자동 재개한다(`ladder` 는 `LADDER_RESUME_LIMIT` 회, `conflict` 는 워커 한 회차 더 — `CONFLICT_RESUME_LIMIT` 회, #345; 상한 초과 시 둘 다 `hold:policy` 로 승격하고 `policy` 는 재심 1회 뒤 사람 몫) — 실측 필요는 멈출 이유가 아니라 다음 할 일이며, 통로는 `references/live-verification-ladder.md` 가 정한다. 그래서 대시보드의 `보류` 는 루프가 풀 칸이고 블로커 warn(`블로커 needs-human …`)의 대상이 아니다. `승격 대기` 줄 위에는 `에픽` 절(#260)이 있다 — 열린 `epic` 라벨 이슈마다 leaf(본문의 `Epic #N` 전용 줄 — 줄 끝까지 그 줄뿐이어야 한다) 의 종료/전체·현재 버킷 분포·P 분포를 한 줄로 찍고, leaf 가 하나 이상인데 전부 닫혔으면 `에픽 leaf 전부 종료`, 열린 leaf 의 P 가 둘 이상 섞이면 `에픽 내 P 혼재` warn 을 낸다. 세 루프가 ④ Report 끝에 이 출력을 그대로 붙이고, 사람은 손으로 친다 — 루프 세션 cwd(`.loop/repos` 가 있는 곳)에서는 인자 없이 `scripts/loop-status.sh`, 아니면 `scripts/loop-status.sh --repo owner/repo`. 세 루프는 `--post <루프> --delta "<한 줄>"` 로 레포마다 고정 이슈 **루프 현황**(라벨 `loop-dashboard`, 첫 줄 마커 필수)의 본문을 매 틱 덮어쓴다 — 깃헙에서 그 이슈 하나만 열면 누가 들고 있고 각 루프가 마지막으로 언제 돌았는지 보인다.

## 배포 — main·release 와 배포 게이트

closeout 은 `main` 까지 자율이고 **거기서 멈춘다.** `main` 머지는 배포가 *아니다.* 프로덕션은 별도 포인터 브랜치(관례상 `release`)를 추적하며, 그 브랜치는 **deploy-cycle 레인**만 전진시킨다 — 그래서 `main` 이 나아가도 "라이브" 를 뜻하지 않는다.

핸드오프는 이슈다. closeout 이 초록불 PR 을 `main` 에 머지하면 배포하지 않고 **배포 대기 이슈**를 발행하고 멈춘다. 그 이슈가 closeout → **deploy-cycle 레인** 경계다. 거기서부터 deploy-cycle 레인이 게이트를 돈다:

1. **일괄(Batch)** — 배포 대기 이슈가 `main` 위에 쌓인다. 하나하나가 머지됐지만 아직 배포 안 된 변경이다.
2. **dev/스테이지 검증** — deploy-cycle 레인이 배포 대기 이슈 묶음을 dev 서버/스테이지에서 확인한다. 루프가 스스로 완전히 증명하지 못한 동작을 실제로 돌려본다.
3. **승격(Promote)** — 통과한 SHA 를 `release` 로 승격하고 버전 태그를 찍는다. 실패하면 승격을 중단하고 프로덕션은 이전 `release` 를 유지한다.
4. **배포(Ship)** — 프로덕션(또는 워커)이 `release` 를 당겨 배포하고 스모크한다.
5. **마감(Close)** — deploy-cycle ⑤ 가 배포된 배포 대기 이슈를 일괄 종료한다. 배포 뒤 남은 검증 항목은 `테스트` 이슈로 옮겨져 e2e-test 레인이 밟는다.

```mermaid
flowchart TD
  subgraph auto["자율 루프 (무인)"]
    A1["agent-ready 이슈"] --> A2["issue-runner → verify-runner → closeout"]
    A2 --> A3["main 머지"]
    A3 --> A4["배포 대기 이슈 발행 · 게이트에서 정지"]
  end
  subgraph lane["deploy-cycle 레인 (무인)"]
    H1["배포 대기 이슈 N건 일괄"] --> H2["dev / 스테이지 검증"]
    H2 -->|통과| H3["SHA 를 release 로 승격 + 버전 태그"]
    H3 --> H4["프로덕션 배포 → 스모크"]
    H4 --> H5["배포 대기 이슈 일괄 close"]
    H2 -->|실패| H6["중단 · 프로덕션은 이전 release 유지"]
  end
  subgraph consumer["소비자 (프로덕션·워커)"]
    C1["release 만 당김 · main 머지 ≠ 라이브"]
  end
  A4 --> H1
  H3 --> C1
  H6 -.->|고침 이슈를 루프로| A1
```

즉 `main` 은 루프가 소유하는 통합 브랜치, `release` 는 deploy-cycle 레인만 전진시키는 프로덕션 포인터, 버전 태그가 매 승격을 표시한다. 이 레포 자체의 스킬 변경도 같은 게이트를 지난다 — 머지된 PR 이 "배포 대기" 이슈를 발행하고, deploy-cycle 레인이 심링크된 체크아웃을 동기화(`git pull`)·검증한 뒤에야 라이브가 된다.

## 가드레일

루프는 폭주를 안전하게 하도록 설계됐다 — 각 상한이 "사람이 잃을 수 있는 최악" 을 묶는다. 상수는 [`SKILL.md`](SKILL.md) 상단에 있다.

| 상수 | 기본값 | 동작 |
|---|---|---|
| `MAX_AGENTS` | `4` | 동시 in-flight 이슈. in-flight = 작업 중 + 보수 중 + 빨간 PR. 사람 리뷰만 기다리는 초록불 PR 은 슬롯을 점유하지 않는다 |
| `MAX_OPEN_PRS` | `14` | **레포별** 열린 PR 배압. 캡에 닿은 레포의 신규 디스패치만 멈추고(보수·다른 레포는 계속) Report 에 캡 도달 레포당 적체 warn 한 줄 (#362) |
| `MAX_REPAIRS_PER_PR` | `3` | PR 당 보수 상한. 초과하면 멈추고 이슈에 `needs-human` 라벨 (서킷 브레이커) |
| `ISSUE_TIMEBOX_HOURS` | `1` | PR 없이 이만큼 지나면 **진행 증거**를 묻는다 — 경과 초과 자체는 더 이상 중단 사유가 아니다(#200). 증거가 없으면 중단·worktree 폐기(push 된 커밋은 재디스패치용으로 보존) |
| `STALL_MIN` | `25` | "무진전" 기준(분). 증거 = 브랜치 최신 커밋이 이보다 젊거나, 그 head SHA 의 CI 티켓이 박스 전역 직렬 큐에 살아 있음. `bin/ci` 한 판 + 큐 대기를 무진전으로 세지 않도록 잡은 값 |
| `MAX_TIMEBOX_GRACE` | `9` | 한 claim 안에서 허용하는 누적 유예 횟수 — 완화가 무한 유예가 되지 않게 하는 상한. 판정이 5분 틱에 이뤄지므로 실제 상한은 ~1시간 50분(타임박스 1시간 + 알아채는 데 최대 한 틱 + 유예 9틱 ≈ 45분). 틱 간격이 바뀌면 유예 창 ≈ 45분이 되도록 같은 비율로 맞춘다. 상태 파일이 아니라 append 전용 이슈 코멘트 마커로 센다 |
| `SOFT_TOKEN_BUDGET_PER_ISSUE` | `300k` | 관측치 전용 — 중단하지 않고 Report 에 승격 권고만 표시 |

그리고 숫자가 아닌 불변: **issue-runner 는 절대 머지하지 않는다.** `needs-human` 이슈는 **사람이 직접 세운 정지**다. 기계 정지는 `hold:*` 사유 라벨 하나만 단다(#244) — 게이트가 `hold:` **접두**를 보므로(#242) 그 라벨을 떼야 다시 흐르고, `hold:policy` 재심이 "사람 몫 유지" 로 끝난 건은 `needs-human` 까지 붙어 있으니 둘 다 떼야 한다. 그 기계 정지는 **이슈와 연결된 열린 PR 양쪽**에 미러되므로 해제도 **이슈와 PR 양쪽**에서 해야 한다 — 같은 네 게이트가 PR 라벨도 보기 때문에, 이슈만 깨끗해지고 PR 에 사본이 남으면 그 PR 은 어느 루프에도 안 잡힌다. 이슈에서만 뗐다면 다음 틱의 재개 스윕 정지 미러 정리(`scripts/resume-sweep.sh`, #265)가 PR 사본을 떼고, 그때까지는 `loop-status.sh` 가 `정지 미러 불일치` warn 으로 알린다. 그 정리는 라벨 **이벤트 이력**으로 "이슈에서 뗀 것이 PR 에 붙은 것보다 늦다" 를 확인했을 때만 돈다(전이가 PR 만 고치고 실패해 남은 반쯤 이동한 상태를 사람 해제로 오독하지 않게) — 그리고 **사람이 PR 에만 손으로 붙인 `needs-human`**(사유 라벨 없이 단독)은 기계가 만들 수 없는 모양이라 스윕이 **절대 떼지 않는다**. 머지 직전에 PR 한 건만 손으로 세우고 싶으면 그것이 제 통로다.

---

<details>
<summary><h3>설치</h3></summary>

<br>

issue-runner 는 프로젝트가 아니라 **사용자 레벨**(`~/.claude/skills`)에 설치한다 — 특정 레포가 아니라 *계정 전체*를 대상으로 하는 디스패처이기 때문이다: 루프 세션은 어느 디렉토리에서든 뜰 수 있고, 매 틱 옵트인한 레포들로 워커를 보낸다. 레포별 제어는 설치가 아니라 **옵트인 신호** — `setup-labels.sh` 가 만드는 라벨 세트다.

```bash
# 1. clone (위치는 자유)
git clone https://github.com/ggqgga/issue-runner ~/Projects/refs/issue-runner

# 2. Claude Code 가 인식할 스킬 symlink
mkdir -p ~/.claude/skills
ln -s ~/Projects/refs/issue-runner                     ~/.claude/skills/issue-runner
ln -s ~/Projects/refs/issue-runner/skills/loop-issues  ~/.claude/skills/loop-issues
ln -s ~/Projects/refs/issue-runner/skills/verify-runner ~/.claude/skills/verify-runner  # 검증 레인 (옵트인)
ln -s ~/Projects/refs/issue-runner/skills/closeout     ~/.claude/skills/closeout         # 마감 도크 (옵트인)

# 3. 각 레포를 루프에 옵트인 (= 옵트인 신호)
~/.claude/skills/issue-runner/scripts/setup-labels.sh <owner/repo>
```

`setup-labels.sh` 는 `gh repo edit --delete-branch-on-merge` 도 설정해 머지된 head 브랜치를 GitHub 가 자동 삭제하게 한다.

**라벨 규약:**

| 라벨 | 의미 |
|---|---|
| `agent-ready` | 집어가도 되는 이슈. 스펙 완결 후 **마지막에** 사람이(또는 `/loop-issues` 로) 부착. 디스패처는 임의로 붙이지 않는다 |
| `agent:claimed` | 디스패처가 점유 중. **수동 부착/제거 금지** — 루프가 라이프사이클을 관리 |
| `P0` / `P1` / `P2` | 우선순위 — **주제(에픽) 단위**로 정하고 leaf 가 상속한다(leaf 마다 따로 매기지 않는다). `P0` 장애·핫픽스(루프 전체가 기다린다) · `P1` 승격 막힘 수정(판정 실패 수정 이슈·`reland` — 상속 밖) · `P2` 기본 = 그 밖 전부(에픽의 leaf 는 에픽 P 를 그대로 상속, 에픽 없는 단발도 여기). 없으면 P2 와 같은 칸. 같은 칸 안의 순서는 생성순(FIFO). **에픽 본체에는 붙이지 않는다** — 에픽의 P 는 leaf 들의 P 로 표현된다 |
| `blocked-by:<N>` / `Blocked by #N` | 의존성. 라벨 또는 전용 본문 라인 중 하나. OPEN 인 블로커가 하나라도 있으면 디스패치 제외. `<N>` 은 **이슈** 번호이며, 블로커가 닫히면 게이트가 자동 해제 |
| `Epic #N` | 주제 연결. 에픽에 속한 leaf 의 본문 **전용 라인**(형식은 `Blocked by #N` 과 같다 — 줄 시작 위치, 이슈당 하나, 대소문자 무시). 디스패처가 같은 P 안에서 시작한 에픽부터 집고, closeout 이 leaf 전부 종료된 에픽을 닫는다. 의존이 아니라 디스패치를 막지 않는다 |
| `spinoff` | closeout 6단계가 발행한 파생 이슈라는 출처 표식. `loop-status.sh` 의 `파생` 집계가 이 라벨로만 센다 |
| `full-cycle` | **레인 소유** 표시 — 사람 세션 스킬 `full-cycle` 사이클이 들고 있는 산출물(구현 이슈·PR·배포 대기). 상태가 아니라 "누구 레인인가" 이며 `agent-ready` 와 **배타**(루프가 집지 않는다). `setup-labels.sh` 가 만든다(#245) — 없는 레포에선 `--add-label full-cycle` 편집이 통째로 실패한다 |
| `deploy-wait` | closeout 4단계·full-cycle §7 이 만든 배포 대기 이슈 — **deploy-cycle 루프의 레인**(사람 정지가 아니다). `loop-status.sh` 가 배포대기를 needs-human·보류와 가르는 버킷 라벨이기도 하다. closeout 은 `needs-human` 을 붙이지 않는다(#243) — 붙이는 주체는 **deploy-cycle** 이다(승격·배포·스모크 실패에, BoDAT #5197 — 숨은 정지 파일 폐지, 사람 몫은 이 라벨 하나). 그래서 2026-09-13 부터 버킷은 needs-human 이 배포대기보다 앞이다 |
| `테스트` | deploy-cycle ⑤ 가 배포 뒤에도 `- [ ]` 가 남은 배포 대기 이슈에서 항목을 그대로 옮겨 발행하는 배포 뒤 검증 이슈(BoDAT #5197) — 배포 대기 이슈는 닫힌다. 사람 정지가 아니라 **밟을 비용**(TEST 워커 런·시간 창·프로덕션 관측)이 남은 것 — 사용자가 `e2e-test` 스킬을 부를 때 비운다. 어느 루프도 안 집는다. `loop-status.sh` 버킷 `테스트`(needs-human 뒤·배포대기 앞). `needs-human` 과 축이 달라 겹칠 수 있다(실장비 **그리고** 사람 조작). `setup-labels.sh` 가 만든다 |
| `hold:conflict` · `hold:policy` · `hold:ladder` | **기계 정지**와 그 사유. `transition.sh verify-held|closeout-blocked|runner-held --reason <사유>` 가 **이 라벨을 단독으로** 붙인다(#244 — `needs-human` 을 겹쳐 붙이지 않는다. 그래야 needs-human 칸이 사람이 손댈 수 없는 것으로 차지 않는다). `ladder` 와 `conflict` 는 창(`RESUME_AFTER_MIN`)이 지나면 재개 스윕이 자동 재개하고(사람 개입 불요 — `ladder` 는 `LADDER_RESUME_LIMIT` 회, `conflict` 는 1회(`CONFLICT_RESUME_LIMIT`, #345)로 closeout 홀드 노트를 워커의 rebase 범위로 인라인한다; `full-cycle` 이 붙은 `hold:conflict` 는 사람이 인수한 것이라 절대 재개하지 않는다), 상한을 넘기면 둘 다 `policy` 로 승격되고 `policy` 는 루프 재심 1회(#155) 뒤 "사람 몫 유지" 판정 뒤에야 `needs-human` 이 붙는다(`transition.sh policy-kept`). **연결된 열린 이슈가 없는 PR** 의 `hold:conflict`(`closeout-blocked - <pr>`, 또는 홀드 뒤 참조 이슈 닫힘)는 재개할 워커가 없으므로 스윕의 PR 축이 창 뒤 `policy` 로 승격해 PR 단독 재심이 사람에게 잇는다(#345, #421). 그래서 `loop-status.sh`·`eligible-issues.sh` 는 단독 `hold:conflict` 를 **보류**(기계, 스스로 재개)로 세고, `needs-human` 과 `full-cycle` 인수만 사람 대기로 센다. 디스패치·검증·마감 게이트는 이 **접두**를 직접 본다(#242) — 사람이 홀드를 풀 때는 **이슈와 열린 PR 양쪽에서** 뗀다(PR 에 남은 사본은 스윕의 정지 미러 정리가 떼 준다, #265). `hold:dup`·`hold:hardware` 는 일부러 없다 — 중복은 `closeout-dup` 이 닫고, 실장비는 사다리를 오른다 |
| `dup` | `closeout-dup` 으로 머지 없이 닫힌 PR(이미 main 에 반영·중복). `loop-status.sh` 가 `실패` 와 갈라 `중복종료` 로 센다 |

자격 조건: `open + agent-ready + ¬agent:claimed + 모든 블로커 CLOSED`. 정렬: **`P0` → `P1` → `P2`, 같은 칸은 생성순(FIFO)** — 에픽은 정렬에 쓰이지 않는다.

**(선택) 워크플로우 hook.** GitHub Actions 를 쓰지 않는다 — 대신 레포가 루프 위생을 강제하는 Claude Code hook 세트([`hooks/`](hooks/))를 동봉한다: 로컬 CI 캐시 + 머지 게이트, 모든 PR 에 자동 codex 리뷰, 그리고 작업을 토픽 브랜치·이슈 추적 가능 상태로 묶는 가드 2개. 각각 옵트인 — 심링크 후 `~/.claude/settings.json` 에 등록한다.

| hook | 발동 | 하는 일 |
|---|---|---|
| `local-ci.sh` | PostToolUse · `git push` | 그 HEAD 의 `bin/ci` 를 **박스 전역 FIFO**(`scripts/ci-queue.sh`)에 넣고, 결과 캐시·commit status 게시; 세션에는 백그라운드로 띄울 `wait` 명령을 알려 판정이 나면 깨어나게 한다 |
| `ci-gate-before-pr-merge.sh` | PreToolUse · `gh pr merge` | 해당 HEAD 의 캐시된 CI 가 통과가 아니면 머지 차단 (fail-closed); 결과가 없으면 *실행 중 / 대기열 N번째 / 없음* 으로 구분해 안내. deploy-cycle 이 수집하는 레포(`deploy-wait` 라벨 실재)에선 `.md`·`.html` 밖 파일을 바꾼 `(no-issue)` PR 도 차단 — 코드는 배포 대기 이슈가 있어야 하고, 없으면 승격이 그 커밋에서 멈춘다(#637) — 단 레포의 `script/change-lane --pr`(`repo-script.sh` 경유)이 정확히 `docs`·`ops` 면 통과(#661, 레인 판정 실패는 차단). 통로: 본문 전용 줄 `배포 대기: 머지 뒤 발행` · 파일·라벨 조회 실패는 차단 |
| `deploy-wait-after-merge.sh` | PostToolUse · `gh pr merge` | 본문에 `배포 대기: 머지 뒤 발행` 이 있는 PR 이 머지됐는데 `배포 대기: #N` 마커 코멘트가 없으면 `deploy-wait-issue.sh <repo> <PR> --sha <머지 SHA> --title <요약> …` 를 지금 돌리라고 세션에 알린다. 아직 OPEN 이면(merge queue — 나중의 머지를 볼 PostToolUse 가 없다) 머지가 끝나는 대로 돌리라고 남긴다(#637). 레포의 `script/change-lane --pr <N>` 이 exit 0 으로 정확히 `docs`·`ops` 를 내면 요구하지 않는다(#661) |
| `guard-ci-root.sh` | PreToolUse · Bash | 어떤 워크트리에서 `bin/ci` 가 도는 동안 **그** 워크트리를 겨냥한 테스트(`rails test`·`bin/ci`)·HEAD 를 움직이는 git(commit·reset·checkout·rebase 등)·`git worktree remove` 를 막고(exit 2) `wait` 명령을 알린다 — 이 겹침이 실행 중에 테스트 DB 를 비우거나 HEAD 를 바꾸거나 ROOT 를 지운다(#586). `ci-queue.sh busy <DIR>` 로 판정하고, 그 밖의 실패는 통과시킨다. CI 보다 먼저 시작된 테스트와 사람 터미널은 막지 못한다 |
| `codex-review-on-pr-create.sh` | PostToolUse · `gh pr create` | Claude 가 독립적인 `codex:codex-rescue` diff 리뷰를 백그라운드로 스폰하도록 지시 |
| `warn-on-main-branch.sh` | PreToolUse · `Write`/`Edit` | `main`/`master` 에서 편집할 때 비차단 경고 — 먼저 브랜치 |
| `require-issue-in-pr.sh` | PreToolUse · `gh pr create` | 본문에 전용 `Closes/Refs #N` 줄이 없는 PR 차단 (`(no-issue)` 로 우회) |

**Codex 머지 게이트 = 내장 리뷰어.** `scripts/codex-review-gate.sh --base <ref> | --commit <sha> | --prompt "<text>"` 가 `codex exec review`(기본 `gpt-5.6-sol`, medium)를 감싸 발견을 판정으로 매핑한다 — `[P0]`·`[P1]` → BLOCKER(exit 1), `[P2]` → WARN, `[P3+]` → NIT, 없음 → CLEAN; 미산출(codex 부재·모델 오류·타임아웃) → exit 2 로 호출자가 fail-closed. 판정 입력은 **모델의 문장이 아니라 구조 신호**다(#375): ⑴ 렌더된 발견 항목(`- [P<n>]`)이 하나라도 있으면 모델이 무엇을 썼든 위 판정 ⑵ 항목 0 이고 정확히 `REVIEW_STATUS: no-basis` 인 줄이 있으면 exit 2 미산출(헬퍼가 `--prompt` 호출에 덧붙이는 선택 힌트 — 범위를 못 읽었으면 발견을 지어내지 말고 그 줄을 쓰라는 것) ⑶ 항목 0 이면 `--json` 이벤트 스트림(`<out>/events.jsonl`)에 `git ` 또는 `--cd` 경로가 든 **성공한** `command_execution` 이 하나 이상 있을 때만 CLEAN — diff 를 읽지 않은 "문제 없음" 은 CLEAN 이 아니라 exit 2 다. 옛 필수 마지막 줄 계약(`REVIEW_STATUS: reviewed`, #207/#283/#279)은 폐기했다 — 프로덕션 크기 프롬프트에서 모델이 그 줄을 내지 않았고(실호출 0/8) 게이트는 모델이 낸 판정을 버리고 있었다. `~/.codex/config.toml` 의 `model` 은 로그인 계정이 쓸 수 있는 모델로 유지할 것(`codex debug models`); 0.153+ 는 미설정 시 Astra 가 기본이다.

**실호출 스모크(선택, `bin/ci` 밖).** `scripts/manual/codex-review-gate-smoke.sh` 는 발견이 확실히 나는 diff 를 담은 임시 레포에 게이트를 **실제로** 1회 호출해 verdict 가 `NONE` 이 아님을 단언한다. `scripts/tests/` 의 스텁 격자는 이 부류의 결함을 구조적으로 못 본다 — 스텁은 발견 항목·이벤트 기록을 시키는 대로 내주므로, 진짜 CLI 가 그것을 **실제로 렌더하는지**는 스텁 밖의 사실이다. 네트워크와 codex 로그인이 필요해 CI 게이트에는 넣지 않는다; 게이트 판정부·프롬프트 계약문을 건드린 뒤, codex CLI 업그레이드 뒤, 계획부합 판정이 폴백으로만 날 때 손으로 돌린다. exit 0 = 통과, 1 = 회귀, 2 = 못 돌림(codex 부재), 3 = 미결정(발견이 안 렌더됨 — 무죄의 증거가 아니니 다시 돌려라).

> **Homebrew cask 의 Codex 0.153+:** cask 는 `codex-code-mode-host` 를 동봉하지만 `/opt/homebrew/bin` 엔 `codex` 만 링크한다. 호스트가 `PATH` 에 없으면 `codex exec review` 의 도구 호출마다 "code-mode host" 협상 타임아웃 ~45초가 붙는다(100줄 리뷰가 7분). 한 번만 링크: `ln -sf /opt/homebrew/Caskroom/codex/<ver>/bin/codex-code-mode-host /opt/homebrew/bin/`. `features.code_mode_host` 는 끄지 말 것 — 리뷰 모드에 실행 도구가 없어져 눈감은 CLEAN 을 낸다(게이트는 그 문구를 잡아 fail-closed).

**`bin/ci` 는 머신 전체에서 한 번에 하나.** push 훅·루프의 `run-local-ci.sh`·세션 직접 호출 — 모든 진입점이 `scripts/ci-queue.sh` 를 거친다. 데몬 없는 티켓 락: 티켓은 `~/.claude/.local-ci/.queue/` 에, 맨 앞(`P0` 먼저, 그다음 오래된 순)의 살아 있는 티켓이 `mkdir .running` 에 성공하면 실행, 죽은 PID 는 지나가는 대기자가 치운다. 호출자가 `--p0` 를 주거나, 브랜치의 열린 PR·그 PR 이 닫는 이슈·브랜치 이름에 든 번호의 열린 이슈에 `P0` 라벨이 있으면 `P0` 티켓이다(조회가 실패하거나 느리면 일반 티켓). 실행 중인 `bin/ci` 는 끊지 않는다. 워크트리 둘(또는 세션 둘)이 잇달아 push 해도 같은 테스트 DB 를 물거나 박스를 포화시키지 않는다 — 두 번째는 자기 차례를 기다린다. 차례가 왔을 때 레포 HEAD 가 이미 움직였으면 폐기(exit 2) — 새 push 가 자기 티켓을 쥐고 있다. `bin/ci` 가 **도는 도중** ROOT 가 사라지면(워크트리 삭제) 판정을 남기지 않는다: 로그 끝에 `인프라: ROOT 소실`, commit status 는 `error`, `run` 은 exit 3 — fail 로 캐시하면 같은 SHA 의 재실행이 그 가짜 fail 을 물려받는다. 화면 테스트(`test:system`)도 `exec` 로 같은 줄에 선다(#694) — 이미 차례를 쥔 실행 안에서 부른 `exec` 는 바로 돈다.

```bash
scripts/ci-queue.sh run <ROOT> <SHA> [--slug <slug>] [--repo owner/repo] [--p0]   # 등록 + 실행(블록; 0 pass · 1 fail · 2 폐기 · 3 ROOT 없음 · 4 실행 시간 초과)
scripts/ci-queue.sh status [<SHA>]                                          # running / queued N / none
scripts/ci-queue.sh wait <SHA> [--timeout <sec>]                            # 판정까지 블록 — run_in_background 로 띄우면 끝날 때 세션이 깨어난다
scripts/ci-queue.sh forget <SHA>                                            # 캐시된 판정 삭제(플레이크·인프라 실패) — 다음 run 이 다시 돈다
scripts/ci-queue.sh busy <DIR>                                              # DIR 이 실행 중 bin/ci 의 ROOT 안이면 0 + SHA, 아니면 1 (guard-ci-root.sh)
scripts/ci-queue.sh exec [--root <DIR>] [--p0] -- <cmd…>                    # 화면 테스트 같은 무거운 명령을 같은 줄에서 실행 — 종료 코드 그대로, 캐시 없음(3 ROOT 없음 · 4 실행 시간 초과)
```

```bash
mkdir -p ~/.claude/hooks
for h in local-ci ci-gate-before-pr-merge deploy-wait-after-merge guard-ci-root codex-review-on-pr-create warn-on-main-branch require-issue-in-pr; do
  ln -s ~/Projects/refs/issue-runner/hooks/$h.sh ~/.claude/hooks/
done
```

```json
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "Write|Edit", "hooks": [
        { "type": "command", "command": "~/.claude/hooks/warn-on-main-branch.sh" }
      ]},
      { "matcher": "Bash", "hooks": [
        { "type": "command", "command": "~/.claude/hooks/ci-gate-before-pr-merge.sh",
          "if": "Bash(gh pr merge*)", "timeout": 30 },
        { "type": "command", "command": "~/.claude/hooks/require-issue-in-pr.sh",
          "if": "Bash(gh pr create*)" },
        { "type": "command", "command": "~/.claude/hooks/guard-ci-root.sh", "timeout": 10 }
      ]}
    ],
    "PostToolUse": [
      { "matcher": "Bash", "hooks": [
        { "type": "command", "command": "~/.claude/hooks/local-ci.sh",
          "if": "Bash(git push*)", "timeout": 20 },
        { "type": "command", "command": "~/.claude/hooks/codex-review-on-pr-create.sh",
          "if": "Bash(gh pr create*)", "timeout": 30 },
        { "type": "command", "command": "~/.claude/hooks/deploy-wait-after-merge.sh",
          "if": "Bash(gh pr merge*)", "timeout": 30 }
      ]}
    ]
  }
}
```

hook 은 Claude Code 하네스가 실행하므로 **세션 안에서의** 해당 동작에만 발동한다. PR-create hook 2개와 codex 리뷰는 `codex` 플러그인/실제 PR 이 없으면 no-op 이라 전부 켜도 안전하다.

**`repos.conf` — 경로 매핑과 레포별 플래그 (필요할 때만).** 스크립트는 레포 체크아웃을 `$HOME/Projects/<레포명>` 에서 찾고(`ISSUE_RUNNER_PROJECTS_ROOT` 로 변경) 없으면 그리로 clone 한다. 다른 곳에 이미 있다면 이 레포 루트의 `repos.conf` 로 매핑한다(gitignore — 머신별 설정):

```
# <owner/repo> <절대경로> [flag ...]   — 한 줄에 하나
acme/webapp ~/Work/clients/acme-webapp
acme/other  -                          link-secrets   # `-` = 기본 경로 그대로
```

**`link-secrets` — 기본 off.** 워크트리는 새로 체크아웃되므로 gitignore 된 credential 파일(`.env`, `config/master.key`)이 안 깔린다. 메인 체크아웃에서 심링크해 주면 워커가 credential 의존 테스트(`foreman run`, Rails credentials 복호화)를 사람과 똑같이 돌릴 수 있다 — 대신 무인 워커의 작업공간에 **라이브 시크릿**을 놓는 것이고, 이슈 본문이 곧 워커 프롬프트라 프롬프트 인젝션이 훔칠 대상이 생긴다. 그래서 레포별 opt-in 이고, `repos.conf` 는 머신별·gitignore 라 그 판단이 사용자 손에 남는다.

플래그가 없으면 `make-worktree.sh` 가 stderr 에 `secrets: … 미링크` 를 남기고, 이전 실행이 깔아둔 심링크가 있으면 회수한다. 그 레포의 credential 의존 테스트는 못 돈다 — 워커는 이를 실패가 아니라 **skip** 으로 보고하고 PR 본문에 명시해야 한다.

</details>

<details>
<summary><h3>운영</h3></summary>

<br>

**별도 세션에서 돌린다.** 기획(이슈 작성)과 루프를 다른 터미널로 분리한다 — 기획 세션은 이슈만 만들고, 루프 세션이 소비한다.

```
claude -n issue-runner     # /loop 5m  /issue-runner
claude -n verify-runner    # /loop 60m /verify-runner
claude -n closeout         # /loop 60m /closeout
```

무인 세션에 필요한 권한 설정은 각자 붙인다 — 권한 확인에서 멈추면 루프가 멈춘다. BoDAT 의 `stage-loop` 도 그 레포에서 같은 방식으로 띄운다. 세션 이름은 고정이다 — 루프가 다음 루프를 한 줄 메시지로 깨우고, 60분 주기는 신호가 끊겼을 때를 위한 것이다. 규약은 [`references/loop-conventions.md`](references/loop-conventions.md) §11.

**특정 레포로 스코프 좁히기.** 기본은 계정 전체다. 프로젝트별 루프를 한 세션이 다른 세션의 이슈를 집어가지 않게 돌리려면 세션의 작업 디렉토리에 `.loop/repos` 허용목록(줄당 `owner/repo` 하나)을 둔다. 파일이 없으면 계정 전체.

**Report 한 줄 읽는 법** — `정리 1 · 보수 0 · 신규 2 · 대기 3 · warn 0`:

| 항목 | 의미 |
|---|---|
| 정리 | 머지/거부된 PR 뒷정리 (worktree 제거, claim 해제, lessons 기록) |
| 보수 | 열린 PR 에 보수 워커 투입 (CI 수리·리뷰 코멘트·rebase) |
| 신규 | 새로 claim 해 워커를 투입한 이슈 |
| 대기 | 자격은 되지만 슬롯이 없어 다음 틱으로 미룬 이슈 |
| warn | 사람 확인 필요 — 사유가 함께 출력된다 |

**돌아가는 중 개입:**

- **PR 에 할 말이 있으면** 리뷰 코멘트를 남긴다 — 다음 Maintain 이 보수 워커를 투입한다. 머지는 언제나 사람이.
- **거부하려면** PR 을 머지 없이 닫는다 — Reconcile 이 `agent-ready` 까지 제거해 같은 일을 다시 벌이지 않는다. 재시도는 스펙 보완 후 라벨 재부착.
- **`agent:claimed` 는 수동으로 만지지 않는다** — 루프가 라이프사이클을 소유한다.

**lessons — 루프의 자기 개선.** PR 이 머지/거부될 때 디스패처가 객관적 실패 사실만(codex 로) 대상 레포의 `.loop/lessons.md`(gitignore, 20줄 캡)에 기록하고 이후 워커에 주입한다 — 같은 실수를 반복하지 않게. lessons 를 CLAUDE.md 로 승격하는 판단은 사람만 한다.

**트러블슈팅:**

| 증상 | 확인 |
|---|---|
| 이슈가 안 집힌다 | `scripts/eligible-issues.sh` 실행 — `agent-ready` 부착·`agent:claimed` 잔존·블로커 전부 CLOSED 여부. GitHub 검색 인덱스는 몇 분 지연될 수 있다 |
| 워커가 죽고 PR 이 없다 | 다음 Reconcile 이 회수 — push 된 커밋이 있으면 보수로 이어받고, 없으면 claim 을 풀어 재디스패치 |
| worktree 가 안 지워진다 | dirty/미push 면 reconcile 이 **보존하고 warn**. 확인 후 직접 `git worktree remove` |
| 워커가 "과거 교훈: 없음" 만 받는다 | `scripts/repo-dir.sh <owner/repo>` 경로 밑 `.loop/lessons.md` 확인 — gitignore 로컬이라 머신 이관 시 복사 필요 |

</details>

## 전제 조건

**필수:** [`gh`](https://cli.github.com/) (인증 완료 — `gh auth status`) · [`jq`](https://jqlang.github.io/jq/) · bash 3.2+ (macOS 기본 bash 로 충분 — 스크립트는 3.2 호환) · `/loop` 과 백그라운드 서브에이전트를 지원하는 Claude Code.

**선택:** `codex` 플러그인 — `codex:codex-rescue` 서브에이전트가 verify-runner 의 correctness 리뷰·closeout 의 계획 부합 검증·디스패처의 lessons 추출을 맡는다. 없으면 `general-purpose` 리뷰어로 폴백하므로 루프는 그대로 돈다 · [codegraph](https://github.com/colbymchenry/codegraph) (사전 인덱싱 코드 그래프 — 워커가 grep 대신 조회, 없으면 grep/Read 폴백) · 동봉된 [local-ci hook 세트](#설치) · `shellcheck` (이 레포 자체 `bin/ci` 가 설치 시 실행).

## 참고 자료

프롬프트가 아니라 루프 — 이 설계가 자라난 담론:

- [Keep Claude working toward a goal](https://code.claude.com/docs/en/goal) — Claude Code 공식 `/loop` 패턴. Reconcile → Dispatch → Report 틱이 여기서 출발했다.
- Boris Cherny("write loops, not prompts")와 Peter Steinberger(메인테이너 패턴 — 사람은 큐 큐레이션과 머지 판단만): [Claude Code Creator: "Write Loops, Not Prompts" (YouTube)](https://www.youtube.com/watch?v=EH2MMQTaPEA) · [r/myclaw 논의](https://www.reddit.com/r/myclaw/comments/1u047p8/so_is_loop_engineering_the_next_ai_dev_buzzword/).
- [`bin/ci` 컨벤션](https://guides.rubyonrails.org/8_1_release_notes.html) — Rails 8.1 의 실행형 CI 를 언어 무관으로 일반화.

## 라이선스

[MIT](LICENSE)
