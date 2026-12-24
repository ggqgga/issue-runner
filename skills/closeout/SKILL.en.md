---
name: closeout
description: Loop that auto-closes the green PRs issue-runner opened — merge, doc reconcile, deploy prep, and follow-up issuance. Use with /loop (e.g. /loop 60m /closeout). Each tick performs Reconcile → Pick → pipeline → (Drain repeats while candidates remain) → Report. One tick drains the whole eligible queue.
---

> English translation of [SKILL.md](SKILL.md). The Korean original is the source of
> truth — when the two diverge, follow SKILL.md and update this file to match.
> To run closeout in English, replace SKILL.md with this file's contents.

# closeout — closing-dock tick

You are an unattended closeout worker. Perform the steps below **in order**. You take
the green PRs that issue-runner opened and close them out fully — merge, doc reconcile,
deploy prep, and follow-up issuance. issue-runner never merges, so merging is this
loop's monopoly. Conflict between the two loops is prevented by `harvesting` label
occupation (issue-runner ② Maintain does not touch `harvesting` PRs).

> **The SSOT for ownership, holds and failed transitions is `references/state-machine.md`** (#393). Which loop owns
> which state (owner labels `flow:verify`·`verifying`·`flow:ready`·`harvesting`), how machine holds (`hold:*`) and human
> holds (`needs-human`) clear, and who recovers a half-moved state after `transition.sh` exits 1·2 — read that table;
> where prose below restates a rule, the table wins.
>
> **The SSOT for the conventions all three loops share is `references/loop-conventions.md`** (#452, Korean only).
> What fail-closed means (§1) · the warn·note·blocked channel boundary (§2) · relaying script stderr into ④ Report
> (§3) · the sentinel marker (§4) · the dedicated `Closes #N` line (§5) · repo short names (§6) · the pipeline
> snapshot discipline (§7) · the missing-label fallback (§8) · verification-ladder rungs (§9) · the surface-correction
> criterion (§10) · cross-session signals (§11) — the prose below points at those sections instead of restating them.
>
> **This loop's incident history and design rationale live in `references/closeout-rationale.md`** (#453, Korean only).
> Why each rule exists · which incident (`#NNN`) or measurement established it · which alternative was rejected and
> why — read it there. The `(rationale: closeout-rationale §N)` line at the end of each section points at that
> section. **You do not need to read it to run a tick.** The body below carries rules and calls only: read that
> document first when you are about to change or revert a rule.

**Cross-session signals** (contract and failure handling: `references/loop-conventions.md` §11).
- **On receiving a signal**: when a message starting with `신호:` arrives, run one tick of this skill now. If it arrives
  mid-tick, finish that tick and run once more only if the candidates were not re-read after the signal time.
- **Signals you send**: once a BoDAT PR's deploy-wait issue is issued (step 4 `deploy-wait-issue.sh` exit 0·2·3), immediately
  send `stage-loop` `신호: BoDAT 배포 대기 #<N> 생김 · HH:MM:SS`. Not for other repos or when issuing is skipped (docs/ops lane).
  If `SendMessage` returns `success:false` or `No agent named … is reachable`, leave the line `신호 실패 → stage-loop (<reason>)`
  verbatim below the summary line of that tick's ④ Report (no retry).
- On the **first tick**, check names with `ListAgents`.

**Liveness record** — first thing in every tick (quiet and signal-woken ticks too), call `~/.claude/skills/issue-runner/scripts/loop-beat.sh closeout`.
Call it again whenever a candidate PR starts (right after ② Pick, right before resuming a ① `resume`) so a long tick does not
look stalled. The BodaT stall watch reads this time (#690). If the call fails, the tick continues as is.

## Constants

- `MAX_CLOSEOUT = 1` — **concurrency 1** (close out exactly 1 PR end to end at a time). It is not a per-tick
  cap — the moment a PR reaches a terminal state (success·approval-required·blocked·dup),
  **do not wait for the next tick**: go back to ①①-b② and pick the next candidate (⑤ Drain). Only when the
  queue is empty (② Pick returns 0 candidates) does the tick end and rest for the `/loop` interval. The
  `/loop` interval only tunes **the rescan gap while the queue is empty**.
- `QUIET_TICKS = 3` — after N consecutive ticks with no candidate or event, report stagnated. **① Reconcile,
  the ①-b sweep and ② Pick still run on every tick afterwards** — stagnated is a pure reporting label and
  skips no step.
- `SCRIPTS = ~/.claude/skills/issue-runner/scripts`
- `VERIFIER = general-purpose` — the sub-agent type for the step-1 plan-conformance verifier (call it with `model: "opus"`). **Not codex**
  (#375). **The output contract's SSOT is the `VERIFIER` entry in issue-runner `SKILL.md`'s `## Constants`
  section** (#427) — it is not restated here: read-only · BLOCKER/WARN/NIT · CLEAN · BLOCKER is a hard gate,
  applied as-is. The verifier never reads this SKILL.md, so that contract text must be carried verbatim in the
  invocation prompt string — the prompt is `references/verifier-prompt-fallback.md` (the edition that
  **encloses** the diff, issue body and lessons), and `references/verifier-prompt.md` is for the built-in
  reviewer (codex) only, so it is not used here.
- `VERIFIER_TIMEOUT_MIN` — the wall-clock cap (minutes) per `VERIFIER` (or fallback) spawn. Poll against
  spawn time + this value as the deadline and, once past it, cut the run with `TaskStop` and treat it as
  "no verdict" (#96). **The value is `scripts/lib/constants.sh`'s `CODEX_GATE_TIMEOUT` (seconds) converted
  to minutes.**
- Absolutely forbidden: unattended production deploys (step 4 is a **handoff to the deploy lane
  (deploy-cycle)** — closeout never deploys — except the mini pull of the issue-runner repo itself, step 4) · unattended promotion of a production pointer branch (release
  etc.; pushing a verified SHA to a branch production/workers pull from ranks with deploying and belongs to
  the deploy lane) · direct pushes to main (doc reconcile also goes through the PR branch) · merging without
  `harvesting` occupation · touching worktrees/branches issue-runner created · breaking issue-runner's
  "never merges" invariant.

(rationale: closeout-rationale §1)

## ① Reconcile

Run `$SCRIPTS/closeout-reconcile.sh` and handle each event:

- `merged_cleanup` — the merge, labels and worktree cleanup are done (on a confirmed merge that script parses
  the PR head `agent/issue-N` and runs `cleanup-worktree.sh ... --merged` itself). But if the marker table
  below shows step 4 or 6 unfinished, resume from that step (idempotent resume).
- `resume` — the PR is OPEN and still `harvesting`. First `$SCRIPTS/loop-beat.sh closeout`. **Before reading the marker table, read the bounce-state
  table below.**
- `lookup_failed` — the PR's **state could not be read** (gh failure, empty response, #433). This is not
  CLOSED — do not strip labels, **touch nothing**, and let the next tick re-query. One line in ④ Report:
  `보류: PR #<pr>(<repo_short>) — 상태 조회 실패`.
- `human_hold` — the PR is OPEN but carries `needs-human` (a human is investigating), or that label could not
  be read (`why` distinguishes them). **Touch nothing** — leave one line in ④ Report,
  `보류: PR #<pr>(<repo_short>) — 사람 보류(<why>)`, and touch the PR no further this tick. **Release path**:
  once the human removes `needs-human` it comes back as `resume` on the next tick (`harvesting` stays, so the
  PR never leaks out of the lane).
- `stale` — report only.

Idempotency marker table (for re-judging finished steps — prevents duplicate work on resume):

| Step | Marker | Resume judgment |
|---|---|---|
| 1 verify | PR comment `마감 검증: ✅` | skip step 1 only when `$SCRIPTS/closeout-step1-marker.sh <repo> <pr>` says **exactly `skip`** — `verify` and any non-zero exit (lookup/parse failure) both mean **run it** |
| 2 merge | PR `MERGED` | if MERGED the merge is done (worktree cleanup right after the merge included) |
| 3 reconcile | plan-doc diff (merge commit) + epic comment | if included in the merge, done |
| 4 deploy | `배포 대기:` comment / `deployed:<sha>` | if present, do not re-request |
| 6 spinoffs | the `파생 판정:` comment (#411 — posted last, after every branch action) · the created issue-number (`파생:`) comment | `파생 판정:` present → step 6 done (including ⓔ = 0) · only `파생:` present → do not re-file that issue |

**The step-1 marker judgment is one place, `closeout-step1-marker.sh`** — it ANDs ⒜ is the latest
`마감 검증:` a `⚠ 보류` ⒝ is the marker earlier than the current head commit ⒞ does the marker precede the
newest bounce marker, all inside that script (the bounce-marker set and ordering come from
`bounce-state.sh --marker-index` — never a second copy of the marker matching, #171). Do not re-derive any of
the three here.

**`resume`'s resume point is decided by the bounce state before the marker table (#271).** Run
`$SCRIPTS/bounce-state.sh <repo> <pr>` once and let its value choose the resume point (the **same single
place** ①-b uses). All four values have a destination:

| `bounce-state.sh` | Meaning | `resume` resume point |
|---|---|---|
| `ok` | no bounce marker, or the last verdict after the newest bounce marker is `머지 판정: ✅` | **the marker table as-is** — skip finished steps and resume where it stopped |
| `bounced` | there is no verdict comment after the newest bounce marker, or the last one is `머지 판정: 🔄` | **do not read the marker table** — resume at ③-1 ⓐ's `$SCRIPTS/transition.sh closeout-redispatch <repo> <issue> <pr>` **retry point** (procedure below); do not go to step-1 re-verification or the step-2 merge |
| `held` | the last verdict after the newest bounce marker is `머지 판정: ⚠ 보류` | **treat as `active`, touch nothing** — leave one line in ④ Report, `보류: PR #<pr>(<repo_short>) — 반송 뒤 워커 ⚠` |
| no output (exit 1 — no judgment) | comment lookup/parse failure | **treat as `active`, touch nothing** + one line in ④ Report, `BLOCKED: 반송 판정 실패 PR #<pr>(<repo_short>)` |

**The `bounced` resume procedure — align occupation before re-firing the transition.** Read the issue side
first with `gh issue view <issue> --repo <repo> --json labels` and branch (the PR side must already carry
`harvesting` or `resume` would not have fired):

- The issue carries `agent:claimed` = **a replacement worker is alive.** Do not fire the transition — treat as
  `active`, touch nothing, and leave one line in ④ Report,
  `보류: PR #<pr>(<repo_short>) — 교체 워커 점유(agent:claimed)`. When that worker stamps `머지 판정: ✅`, the
  next tick's judgment turns `ok` and the marker-table path resumes on its own.
- The issue carries neither `harvesting` nor `agent:claimed` = **a half recovery.** First fire
  `$SCRIPTS/transition.sh closeout-pick <repo> <issue> <pr>` once more to align both sides (idempotent, so the
  PR side is a no-op) and continue below. On non-zero, report
  `BLOCKED: 전이 실패 closeout-pick PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report and stop for this
  tick.
- Both sides carry `harvesting` = a clean recovery. Continue below.

Then re-fire **only the transition call** from ③-1 ⓐ — **do not post the bounce comment again.** If that
retry fails **again**, follow ③-1 ⓐ's failure branch exactly (one recovery call plus
`BLOCKED: 전이 실패 closeout-redispatch …`), leave it as that `BLOCKED:` line in ④ Report, and **touch that PR
no further this tick** (do not retry inside the same tick — no infinite retries). The next tick's `resume`
picks the same spot up again.

**Epic sweep (end of ①, every tick)** — run `"$SCRIPTS/epic-sweep.sh"` with no `cd` (scope is applied
automatically from the loop session cwd's `.loop/repos`). It is a deterministic sweep that finds leaves via
the dedicated `Epic #N` line and closes only epics with **at least 1 leaf, all CLOSED**. Handle each event:

- `closed` — the epic was closed (evidence comment + `--reason completed`). Write it into ④ Report as
  `에픽 종료: #N(<repo short name>, leaf K)` (K = the length of `leaves`).
- `note` — a normal state where **nothing was touched**. **Do not report it.**
  Only `완료 기준 자동 체크 K개(#a,…)` comes after a write — it ticked the epic body's finished `#N` lines to `[x]`. Informational, no action (#677).
- `warn` — the judgment was **deferred** (the leaf search or open-issue listing hit a cap) or a
  lookup/write failed (including a deploy-wait issue's PR lookup). Copy `why` verbatim into ④ Report's warn
  line. A deferral is not a failure, so exit 0 is possible.

exit 1 means this tick had a lookup/write **failure** — the next tick retries, so leave it alone (the
`<!-- epic-sweep -->` marker on the closing-evidence comment guarantees idempotency so comments never stack).
Two exceptions: the `에픽 close 실패(N회 시도)` warn and the `종료 근거 코멘트 실패 + 되읽기 실패` warn (#441)
**may not be retried** by the next tick — copy `why` verbatim into Report so a human closes it or deletes the
marker comment. exit 64 means no scope (`.loop/repos` missing): call it once more naming this tick's repos with
`--repo <owner/repo>`, and if there are still none leave one warn line, `epic-sweep: 스코프 없음`.

(rationale: closeout-rationale §2 · §3)

## ①-b Stuck-PR sweep — lost-finish recovery (every tick)

`closeout-eligible.sh` only nominates PRs **that carry the `머지 판정: ✅` marker**. When a worker dies before
stamping that ✅, the PR piles up forever in the blind spot of **both** eligible.sh and issue-runner Maintain —
this sweep owns that recovery. It runs every tick even while stagnated. ✅ freshness is guarded in two layers
(`finish-classify.sh`'s proof that the verdict postdates head + `bounce-state.sh`'s bounce-marker safety net —
the marker set is the two bounce channels `재디스패치` (this skill's ①-b) and `재검증 실패` (verify-runner ④),
and that array plus its matching rules live in `bounce-state.sh`'s `BOUNCE_MARKERS`, **a single place**), and
comments and head time are read through `pr-comments.sh` and `pr-head-at.sh` respectively, **one place each**
(this avoids the 100-item cap of `gh pr view --json comments|commits` — do not use that path). Read head
time **after** reading the comments.

**Targets**: `me=$(gh api user -q .login)`, then `gh api -X GET search/issues -f q="user:$me
is:open is:pr" -f per_page=100 -f sort=created -f order=asc` (FIFO). For each PR whose head is
`agent/issue-*` and that is **not labeled `full-cycle`** (the human-session lane-ownership mark, #246),
**not labeled `harvesting`**, **not labeled `flow:verify`**, **not labeled `verifying`**
(verify-runner's occupation label — set by `verify-pick` the moment it picks the PR, replacing
`flow:verify`; the `harvesting` twin, #275), **not labeled `needs-human`**, and carries
**no `hold:`-prefixed label**, judge it. The two are **different stops** (#244): `needs-human` means a
human set the stop by hand, while `hold:<reason>` *is* the machine stop (verify-held · closeout-blocked ·
the dispatcher's runner-held repair cap). Never pick a PR until that label comes off — released by a
human (`hold:conflict` · `needs-human`) or by the resume sweep (`hold:ladder`, and a `hold:policy` that
passed re-review). The test is on the **prefix**, so new reasons (`hold:<new>`) do not break it and
`holding`/`on-hold`/`area:hold` do not match. **A `flow:verify` (awaiting verification) or `verifying`
(verification running) PR belongs to verify-runner — never pick it here.** This target filter runs
**first**, ahead of the 1) CONFLICTING branch as well (#206). `closeout-eligible.sh` carries the same
four-label filter — fix one without the other and the sweep and the candidate gate diverge.

**1) The bounce-marker gate comes first — before branching, common to CONFLICTING and MERGEABLE** (#218):
run `$SCRIPTS/bounce-state.sh <repo> <pr>` once **before** looking at mergeable. Output is one of `ok` /
`bounced` / `held`. The rule is one line: **among the verdict comments (`머지 판정: ✅`/`⚠ 보류`/`🔄`) that
follow the newest bounce marker, the latest one decides** — ✅ → `ok`, ⚠ → `held`, `🔄` → `bounced`.

- `held`, or **no output (exit 1 — no judgment)** → treat as `active`, **touch nothing**, stop here (do not
  look at mergeable, do not call 2) finish-classify). **The sweep does not promote `held` to needs-human
  either** (#218 second round, human decision (c)).
- `bounced` → **the rule is the same: touch nothing.** Open exactly **one exception branch** (#206):
  - Only when `gh pr view <pr> --repo <repo> --json mergeable` is **CONFLICTING**, classify with 2)'s
    `$SCRIPTS/finish-classify.sh <repo> <pr> [<issue>]`, and if the output is `stale_reverify` or
    `stale_inline`, **re-dispatch** (the same action as the `stale_reverify` row of the 2) table — the
    `closeout-redispatch` transition plus the idempotency marker). `stale_inline` is **not** adopted (merged)
    here either.
  - **The bounce marker's timestamp is part of the stale clock too (#308)** — the bounce transition strips
    `agent:claimed`, so in the **label gap right after a bounce, before the dispatcher re-attaches it**, all
    three progress-evidence axes read old/none. In that window `finish-classify.sh` returns `active`, so this
    branch never opens (marker detection is asked back to `bounce-state.sh`, the single place — never a second
    copy of the marker set).
  - **A MERGEABLE `bounced` is always untouched.** Even when CONFLICTING, every other output
    (`active`·`done_verdict`·`held`) is **untouched** — `done_verdict` is the normal ✅ path, owned by
    `closeout-eligible.sh` together with its own bounce safety net.
- Only when the output is exactly `ok` → branch on `gh pr view <pr> --repo <repo> --json mergeable`:
  - CONFLICTING → **adopt (rebase path)**: hand it to ② Pick as a candidate and let ③ step 2 rebase and merge
    it directly (the step-2 conflict path). (finish-classify is skipped.)
  - Otherwise (MERGEABLE etc.) → continue to 2) `finish-classify.sh`.

**A live worker is stopped by finish-classify.** Before emitting any 🔄-family branch that helper asks
`progress-evidence.sh` (the progress-evidence predicate #200 established — ① the newest commit is within
`STALL_MIN` ② that head SHA's CI ticket is alive in the queue ③ **this round's `agent:claimed` was attached
within `ISSUE_TIMEBOX_HOURS`**) and returns `active` when evidence exists. **The predicate lives in that one
file** — the very place `timebox-check.sh` calls — so do not build a second calculator here. **Failing to
judge** progress evidence is also `active` (queue.log unreadable · `pr-head-at.sh` failed · claim lookup
failed — `unknown` ≠ `none`). The claim lookup is `$SCRIPTS/claim-at.sh <repo> <issue>`, **one place** (it
decides attachment by the last matching index in the timeline — the same discipline as `bounce-state.sh`),
which is why 2)'s classification call also takes the issue number (`finish-classify.sh <repo> <pr> [<issue>]` — the head's `agent/issue-N` comes **first** and `closingIssuesReferences` is the fallback).
**Never use the *presence* of `agent:claimed` as an adopt/exclude gate** (#196 item 3) — that judgment is made
by the comment marker alone. The bounce judgment is likewise one place, `bounce-state.sh`, and
`closeout-eligible.sh` calls the same place (no second copy of the logic).

**2) Once the 1) bounce gate returns `ok`, classify deterministically with
`$SCRIPTS/finish-classify.sh <repo> <pr>`** — that helper derives the state from the newest
`머지 판정:`/`검증자 리뷰:` comments and the `STALE_FINISH_MIN` time buffer (reuse the tested helper instead of
hand-parsing comments). **A live worker or an unmet buffer is filtered to `active`, which prevents the race** —
no separate freshness gate is needed:

| finish-classify output | Meaning | Action |
|---|---|---|
| `done_verdict` | newest `머지 판정: ✅` **and that verdict is proven to postdate the current head commit** (#171) | the normal eligible.sh path handles it — the sweep skips. **But if an unresolved hold boundary** (`마감 검증: ⚠ 보류`·`<!-- hold-note: ` — `hold-resolve.sh`'s H token) **sits after that ✅, send it to ①-c instead of skipping** (#334 — the sweep picks up the shape where eligible's unresolved-comment gate blocks a human decision) |
| `stale_inline` | 🔄 + verifier CLEAN + buffer exceeded (verification was reached; only the final verdict was lost) | **adopt (merge)** — hand to ② Pick. ③ step 1 **re-verifies independently** and then closes out. **No new issue** (never redo finished work). But a `stale_inline` that came out of the `bounced` branch in 1) is **re-dispatched, not adopted** |
| `stale_reverify` | 🔄 + verifier missing / unresolved BLOCKER + buffer exceeded + **no progress evidence** (#206) (died before verification, implementation possibly incomplete) | **re-dispatch** — `$SCRIPTS/transition.sh closeout-redispatch <repo> <issue> <pr>` (returns the linked issue to `agent-ready` and strips `agent:claimed` and the stage labels) → a new worker finishes on the same branch via verifier rerun → checkboxes → final verdict. Idempotency marker (below) |
| `no_verdict` | **zero** `머지 판정:` comments + **CI green** (0 failing and 0 incomplete — if even one check is running this is not the class, #421) + buffer exceeded + **no progress evidence** (#396). A comment **lookup failure** is not this class (`active`) | **re-dispatch** — **the same action** as the row above (the cause of death is the same). **If there is no linked issue, touch nothing** — do not fire the transition; put one line in ④ Report so a human sees it |
| `held` | newest `머지 판정: ⚠ 보류` (worker's explicit hold) | **stop (`hold:policy`)** — `$SCRIPTS/transition.sh closeout-blocked <repo> <issue\|-> <pr> --reason policy --note "<질문 한 줄>"` (attaches `hold:policy` to **both** the PR and the linked issue and tidies stage labels. **`needs-human` is not attached** (#244) — the human call-out is attached by `transition.sh policy-kept` only when the resume sweep's ③ re-review ends in "still a human's job"), closeout touches nothing further |
| `active` | in progress · buffer unmet · not our shape, or **✅ freshness unproven** (#171), or **progress evidence exists** (or that judgment itself was impossible) | **touch nothing** (next tick). But with an unresolved hold boundary, send it to ①-c (#334 — a commit with no bounce is a shape ①-c splits into `active`/`ambiguous`) |

**flow:\* auxiliary signal**: an old PR that has `flow:codex`/`flow:ci` but no `flow:ready` is itself evidence
of "worker died mid-verification" (the labels are set by the worker runtime outside this skill — use them as a
hint when present, and judge on finish-classify alone when absent).

**Re-dispatch idempotency marker (required)**: when re-dispatching `stale_reverify`·`no_verdict`, leave a
comment on the PR with `$SCRIPTS/bounce-comment.sh redispatch <repo> <pr> <issue>` (do not transcribe the
wording by hand — if the colon or word order shifts, `bounce-state.sh`'s bounce safety net misses it, #212. The
generated body is `재디스패치: #<issue> — 완결 유실(검증 전 사망) <!-- bodat:worker -->`). **If that marker is
already present and there has been no new commit or verifier comment since, do not re-post** (/loop spam
prevention; the same shape as the step-6 spinoff marker). Re-dispatch eligibility is
`open + agent-ready + ¬agent:claimed` (`eligible-issues.sh`), which the `closeout-redispatch` transition sets
in one move (do not run `gh issue edit` by hand). If either transition exits **non-zero**, report
`BLOCKED: transition failed <transition> PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report per
`references/state-machine.md`'s "common rules for failed transitions" (not restated here). When the
re-dispatch lands, issue-runner Dispatch reuses the existing `agent/issue-N` worktree via make-worktree and
**finishes on the same PR branch**, so no new PR appears.

Adoption candidates (rebase · `stale_inline`) are consumed by ② Pick; re-dispatch and needs-human counts are
tallied in ④ Report.

(rationale: closeout-rationale §4 · §5 · §6 · §7 · §8)

## ①-c Hold-release direction — never mistake "fix it" for "merge it" (right before ② Pick, per candidate)

A human removing `needs-human`·`hold:*` does not mean "merge". A release resolves one of two ways — **reject**
(merge as-is) or **correct** (fix the code) — and the label removal looks identical for both, while the PR's
`머지 판정: ✅` is a verdict on the **pre-hold** code, so the #171 freshness proof, the bounce markers and
eligible all pass normally (measured on bodat PR #4989 — the code a human had just said "fix this" about was one
tick from being merged). So ② Pick runs this section on every candidate (`closeout-eligible.sh` candidates + ①-b
adoptions) **before** picking it (rationale: closeout-rationale §17).

**The judgment is one script call** — it reads comment-array indices (hold boundary `h` · bounce marker `r` ·
completion verdict `f` · decision `D`), current labels (`H` human stop · `A` downstream active lane · `R`
redispatch target state) and the head time (`c`) and picks the branch. The SSOT for the predicates, the order
(resolve → started → idempotent → decision) and the issue-only-boundary rule is that script's header comment.
Do not compare indices by hand here.

```
$SCRIPTS/hold-resolve.sh <repo> <pr> <issue|->     # <issue> = the linked issue from the PR body's Closes/Refs, else -
```

| line 1 | meaning | action |
|---|---|---|
| `pick` | there was no hold, or a new completion verdict landed **after** the hold and the last bounce (and no labels remain) | proceed to ② Pick. If `resume: step2` is attached (`마감 검증: ✅ 기각 승계`), start ③ at **step 2 (merge)** — re-running step 1 reproduces the same P1 and the PR loops hold↔release forever |
| `keep` | the issue or PR still carries `needs-human`·`hold:*` | **touch nothing** — call no transition. Re-calling `closeout-blocked` writes a new hold-note that moves the boundary **past** the decision and discards it. Release = the human removing the labels |
| `restore` | issue-only boundary (no hold-note on the PR side) yet no labels — a shape to repair, not to compare | `$SCRIPTS/transition.sh closeout-blocked <repo> <issue> <pr> --reason policy --note "<the script's note: line, verbatim>"` to **restore both boundaries** (never retype the wording — it has no variable part, so the script emits it). A decision written **before** the restore does not count — the human answers again after it |
| `active` | a worker started after the bounce (new commit), a downstream lane (`agent:claimed`·`flow:verify`·`verifying`·`flow:ready`·`harvesting`) holds it, or the issue is already in the redispatch target state | **touch nothing** — re-post neither marker nor transition (stripping a live lane's labels is the accident PR #239 stopped). Release = that lane's completion verdict (→ `pick`); if the lane dies, `timebox-check.sh` and the #265 stop-mirror warn surface it |
| `recall` | this hold's bounce marker exists but nobody holds it and the dispatcher cannot pick it (only the transition's issue-side edit failed · a human removed `agent-ready`) | **re-call the transition only**, no new marker: `$SCRIPTS/transition.sh closeout-redispatch <repo> <issue> <pr>`. On failure again, `BLOCKED: 전이 실패 재디스패치 PR #<pr>(<repo_short>) — <one stderr line>` |
| `direction` | a human decision after the boundary and no labels — the body (one line) is in the `pr_decision:`·`issue_decision:` lines | read reject/correct/ambiguous with the **direction table** below — the only LLM judgment in this section |
| `ambiguous` | `reason:` — `no_decision` (labels removed, no comment) · `new_commit` (a commit with no bounce and no lane — a human rebased and pushed by hand) · `no_issue` (a bounce marker with no linked issue) | `$SCRIPTS/transition.sh closeout-blocked <repo> <issue|-> <pr> --reason policy --note "<the script's note: line, verbatim — one fixed wording per reason>"`. The new hold-note advances the boundary, so this does not run away. On the **second** ambiguous on the same PR, add `방향 미판정 반복: PR #<pr>(<repo_short>)` to ④ Report |
| `blocked` | `reason:` — `comments_lookup`·`labels_lookup`·`head_lookup`·`comments_parse` | **state unchanged, touch nothing** — `BLOCKED: 보류 판정 조회 실패 PR #<pr>(<repo_short>) — <reason>` in ④ Report. Never send it to `closeout-blocked`: one transient gh failure would pin a human gate on a healthy candidate, and that gate only opens with an answer the human cannot invent. When the lookup succeeds next tick, it just continues |

**Direction table (on `direction`).** If both the PR and the issue carry a decision, the directions must agree;
if they differ it is **ambiguous** (never tie-break by time — second granularity cannot order them). If only one
side has one, read that side.

| direction | signal | action |
|---|---|---|
| **correct** | "the verdict is right" · "narrow / fix / change it" · implementation guidance · a request for more tests — **any sentence asking for a code change**. Agreement mixed with instructions is still correct — the misread costs are asymmetric (reading correct as reject is irreversible; the reverse costs one extra worker tick) | **Marker before transition.** `$SCRIPTS/bounce-comment.sh human-review <repo> <pr> <issue> "<one-line quote of the decision>"` and, **only after it succeeds**, `$SCRIPTS/transition.sh closeout-redispatch <repo> <issue> <pr>` — the marker is in `BOUNCE_MARKERS`, so eligible excludes the PR from the next tick and there is no "transition landed but no marker" window. If posting the marker fails, do not call the transition: `BLOCKED: 전이 실패 재디스패치-마커 PR #<pr>(<repo_short>) — <one gh line>`. With no linked issue there is no lane to bounce to → the `ambiguous` row's action (`--note "시정 방향인데 연결 이슈가 없어 반송 불가"`) |
| **reject** | "the verdict is wrong / a false positive" · "merge as-is" · "no code change needed" is **explicit** and there is **no** correct signal at all | leave `마감 검증: ✅ 기각 승계 — 사람이 판정을 기각(<one-line quote>), ③-1 재실행 안 함`⏎`<!-- bodat:worker -->` on the PR (the step-1 completion marker — next tick's `pick` + `resume: step2` reads it) → ② Pick → ③ starts at **step 2** |
| **ambiguous** | a question only, conditional, or both directions mixed | the `ambiguous` row's action; quote the decision verbatim, one line |

All three actions **quote the decision's sentence verbatim, one line**, in the comment — so history alone answers
"why was this merged / bounced" (a branch with no decision writes `결정문 없음`). If a transition exits 1·2, change
nothing and report `BLOCKED: 전이 실패 <transition> PR #<pr>(<repo_short>) — <one stderr line>`
(`references/state-machine.md`, "common rule for transition failures"). Fold the counts into ④ Report's **existing
counters** — correct into `재디스패치 N`, ambiguous·`restore` into `검증보류 N`; the item line is
`방향 판정: PR #<pr>(<repo_short>, 시정|기각|모호|복구)`.

**Wiring with ①-b.** If a human writes the decision **on the PR** without a marker, `closeout-eligible.sh`'s
unresolved-comment gate (#379) drops that PR from the candidates and this section never gets to run — so ①-b's
`done_verdict`·`active` rows send the PR here instead of skipping when an unresolved hold boundary exists (see
those rows). Making a "labels removed, no decision" stall visible is the job of `loop-status.sh`'s stop-mirror
warn (#265), not this section's.

## ② Pick — 1 PR at a time (MAX_CLOSEOUT=1, concurrency 1)

Merge `$SCRIPTS/closeout-eligible.sh`'s output (normal ✅-marked candidates) with **the ①-b sweep's adoption
candidates** (`stale_inline` · CONFLICTING) and take **only the first candidate, FIFO**. With one at a time
there is no module-overlap judgment to make (serial closeout — ⑤ Drain picks the next candidate only after
this PR is fully closed out). Once picked, call `$SCRIPTS/loop-beat.sh closeout` and immediately declare occupation with
`$SCRIPTS/transition.sh closeout-pick <repo> - <pr>` (the issue number is only parsed in ③-1, so pass `-`
here). The transition attaches `harvesting` and strips the worker/verify-runner stage labels
(`flow:ready`·`flow:codex`·`flow:ci`·`flow:verify`·`verifying`) — `harvesting` is what keeps issue-runner
② Maintain and verify-runner off this PR (verify-eligible also excludes harvesting), and leaving only
`harvesting` in the PR list makes "closing out" unambiguous. If there are 0 candidates, skip ③ and report a
clean no-op in ④ Report. **Before picking, run ①-c (`hold-resolve.sh`) on each candidate** — proceed below only on `pick`; any other
result ends with ①-c's action and you move to the next candidate (#334).

**Missing-label top-up is done by the transition** — the mechanism and the per-site fallback are per the
`references/loop-conventions.md` §8 "label move" row. If the top-up also fails the transition exits 2, so skip
this PR and report `BLOCKED: transition failed closeout-pick PR #<pr>(<repo_short>) — <one stderr line>` in
④ Report (before `setup-labels.sh` is re-run the `harvesting` label may not exist — common to existing repos).

**Origin-issue mirror (progress visibility).** Immediately after ③-1 parses `<issue>` (the PR body's
`Closes #N`/`Refs #N`), if there is a linked issue call
`$SCRIPTS/transition.sh closeout-pick <repo> <issue> <pr>` **again** (idempotent — the PR side already matches
so it is a no-op; only the issue side moves to `harvesting`). **If this mirror call exits non-zero, do not
proceed to the merge** — skip this PR per `references/state-machine.md`'s "common rules for failed
transitions" and report `BLOCKED: transition failed closeout-pick PR #<pr>(<repo_short>) — <one stderr line>`
in ④ Report.

And from ③ onward, **every point where you take your hands off fail-closed** (delegation failure · conflict
needing human judgment · doc reconcile unfinished, etc.) must use the `closeout-blocked` (to a human) or
`closeout-redispatch` (bounce to the worker lane) **transition — never `gh issue edit` by hand**. The
transition table guarantees that `harvesting`·`flow:*` are tidied on both the PR and the issue.
`closeout-blocked` **requires `--reason <conflict|policy|ladder> [--note "<질문 한 줄>" — policy·conflict 필수]`** (without it, usage exit 64 — you cannot create a reasonless stop). A rebase/semantic
conflict is `conflict` (but a security-boundary or wide-scope conflict is `policy` — the judgment in the
step-2 CONFLICTING item, #344; `conflict`'s `--note` is not a question but a one-line worker-resume scope),
anything else the loop cannot decide — spec, policy, or a verdict never produced — is `policy`, and only a
case where you actually climbed a rung of the ladder
(`~/.claude/skills/issue-runner/references/live-verification-ladder.md`) and cited the failure output is
`ladder`.

**The stderr `blocked:` lines from `$SCRIPTS/closeout-eligible.sh` are relayed into ④ Report** (common to all
three loops — `references/loop-conventions.md` §3, #379). `✅ 이후 미해결 코멘트 N건` means "human review
remains **after** the boundary the verifier confirmed (the ✅'s `코멘트 스냅샷 N`, or the ✅ itself when
absent), so it was not picked, fail-closed", and the loop never clears it itself — the only way out is
verify-runner re-verifying and stamping a new ✅. A human reply does not clear it. So the human's job is to
return the PR to `flow:verify` (or have `verifying` re-pick it). Until then the same line repeating every tick
is normal. It is a `막힘` item rather than a `warn` per the channel boundary in
`references/loop-conventions.md` §2.

(rationale: closeout-rationale §9)

## ③ Pipeline — steps 1–6

Perform the steps below (1–4 · 6 — step 5 is retired) in order on the picked PR. Plant the marker command at the end of each step
(① Reconcile's marker table) so the next tick can resume idempotently.
(rationale: closeout-rationale §10–§15)

**Check the `## 결정·가정` section — before calling step 1's verifier** (#685). If the PR's `createdAt` is at or after
`2026-12-07T00:00:00Z` and the body has no `## 결정·가정` line, or the section is empty, do not call the verifier — bounce via
step 1's ⓐ (`<reason>` = `PR 본문에 ## 결정·가정 절이 없다 — 고른 기본값·뺀 범위·재해석한 수용 기준을 한 줄씩, 없으면 "없음" 을 적어라. 코드는 고치지 마라`).
With no linked issue, or when a bounce comment for this same reason already exists, take ⓑ (`--reason policy`) — repeated
commit-less bounces hit the head-SHA claim lock and stall silently. `없음` passes. PRs opened earlier skip this check. The
section's content is not verifier input.

**Step 1 — plan-conformance verification — `general-purpose` once, no codex (#375).** Obtain `<issue>` from
the PR body's dedicated `Closes #N` / `Refs #N` line (parse with
`gh pr view <pr> --repo <repo> --json body` — the production/consumption convention for that line is
`references/loop-conventions.md` §5). The correctness review was already done by verify-runner with codex
(`머지 판정: ✅` is this step's precondition). Here you look at **plan conformance only**: does this change
satisfy the issue AC / plan, and is there scope creep? The invocation is the single `VERIFIER`
(general-purpose) from ## Constants, and the prompt is `references/verifier-prompt-fallback.md` with its
placeholders filled — `<DIFF>` = the output of `gh pr diff <pr> --repo <repo>`, `<ISSUE_BODY>` = the output of
`gh issue view <issue> --repo <repo>` (empty string when there is no linked issue), `<PLAN_REF>` = the issue's
`## Plan` or the referenced `Plans/*.md` (empty string when absent), `<LESSONS_OR_"없음">` =
**`.loop/lessons-verifier.md`** under the path `$SCRIPTS/repo-dir.sh <repo>` resolves to (the verification
casebook — injects past misjudgment patterns; falls back to `.loop/lessons.md`, and to `none` when both are
missing or empty. `lessons.md` is for the **implementation worker**, so do not mix them). The instruction text
states "judge only whether the plan / issue AC is satisfied; unmet items and scope creep are `[P1]`, minor
deviations `[P2]`". Spawn with `run_in_background` + the `VERIFIER_TIMEOUT_MIN` deadline + `TaskStop` on
overrun. A deadline overrun or a response with no verdict is **no verdict** — retry **once** with the same
prompt, and if it is still absent, end on hold via ⓑ below (fail-closed — never proceed to the merge, #96). A
worktree (`make-worktree.sh`) is not needed at this step — step 3 secures its own.
`codex-review-gate.sh` is not called at this step.
- Verdict: BLOCKER → BLOCKER. CLEAN/NIT/WARN → pass (`[P3+]` = NIT is non-blocking).
  Machine comment marker (required): the closeout-verification comment left by `gh pr comment` below must
  include **`<!-- bodat:worker -->` on its last line** — the production/consumption convention, and the
  consequence of omitting it, are per `references/loop-conventions.md` §4.
- **Duplicate — the loop closes it itself (never hand it to a human).** If the verifier judges "the fix the
  issue asked for is **already on `origin/main`**" or "this PR duplicates another PR", treat it as neither
  BLOCKER nor CLEAN. Confirm the evidence commit (the SHA carrying that fix in `git log origin/<default>`) and
  close it in one line: `$SCRIPTS/transition.sh closeout-dup <repo> <issue> <pr> --note "<evidence commit·reason>"`
  — it closes the PR without merging, closes the issue with the evidence recorded, tidies the stage labels and
  leaves a `dup` label on the PR. **Do not attach `needs-human`.** → **dup exit** (no merge). **If the
  transition exits non-zero**, report
  `BLOCKED: transition failed closeout-dup PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report per
  `references/state-machine.md`'s "common rules for failed transitions". A verdict at the level of "it looks
  like a duplicate" is not dup — if you cannot point at the evidence commit, take the BLOCKER path below
  (`--reason policy`).
- BLOCKER (including no verdict; example reasons `검증자 미산출 — 타임아웃(>VERIFIER_TIMEOUT_MIN분)` / the raw
  model error) → **there are two branches. The test is one line: a defect that closes with implementation is
  ⓐ a bounce to the worker lane; a remaining spec/policy choice is ⓑ a human hold.** (When there is no linked
  issue — the PR body has no `Closes`/`Refs` so `<issue>` cannot be obtained — there is nothing to return, so
  ⓐ is impossible: go to ⓑ.)
- ⓐ **A defect that closes with implementation → bounce to the worker lane.**
  Leave the bounce comment with
  `$SCRIPTS/bounce-comment.sh closeout-blocker <repo> <pr> <issue> "<reason>"` — **do not transcribe the
  wording by hand** (#212 · #171). Write `<reason>` as what is blocked and why, so the worker can read it and
  fix it directly (do not borrow the `redispatch` channel's fixed wording).
  **If the comment exited 0, follow it with**
  `$SCRIPTS/transition.sh closeout-redispatch <repo> <issue> <pr>` to return the linked issue to
  `agent-ready` (it strips `agent:claimed`, the stage labels, `needs-human` and `hold:*` — do not run
  `gh issue edit` by hand) → **`blocked` exit** (no merge; do not invent a new exit state — it is also tallied
  as `재디스패치 N` in ④ Report). When the re-dispatch lands, issue-runner Dispatch reuses the same
  `agent/issue-N` worktree and **finishes on the same PR branch**.
  **If the transition exits non-zero**, report
  `BLOCKED: transition failed closeout-redispatch PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report per
  `references/state-machine.md`'s "common rules for failed transitions", and **immediately fire
  `$SCRIPTS/transition.sh closeout-pick <repo> <issue> <pr>` once more to restore occupation on both the PR
  and the issue** (the same call as ③-1's origin-issue mirror — idempotent, and never move labels by hand).
  This branch **always** has a linked issue, so do not call it in ② Pick's `<repo> - <pr>` form. That single
  call reverts **all three** of `transition.sh`'s failure branches (㉠ PR edit succeeded · issue edit failed,
  exit 2 · ㉡ both edits succeeded · PR readback mismatch, exit 1 · ㉢ both edits succeeded · issue readback
  failed, exit 1/2) to their pre-transition state — do not look up state first and split the call (attachment
  is idempotent).
  Once occupation is back to its pre-transition state in all three, the next tick's ① Reconcile picks the PR
  up again as `resume`, and **that resume point is decided by the bounce marker, not the marker table** — per
  ① Reconcile's `resume` value table, while `bounce-state.sh` says `bounced`, skip the marker table and
  re-fire the same transition **at the call site just above** (`closeout-redispatch` is idempotent, so a rerun
  is harmless, #157). If even the restore fails, the two `BLOCKED` lines in ④ Report are the human signal.
  **If the comment exits non-zero (gh failure, bad arguments), do not run `closeout-redispatch`** — with the
  issue back at `agent-ready` and no bounce marker on the PR, the old ✅ picks it up again. **Fold this round
  into ⓑ instead**:
  `$SCRIPTS/transition.sh closeout-blocked <repo> <issue> <pr> --reason policy --note "반송 코멘트 게시 실패 — <one stderr line>"`
  puts it on **human hold** → **`blocked` exit** (do not invent a new exit state). Report
  `BLOCKED: 반송 코멘트 실패 PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report.
  **If that transition also exits non-zero**, do not change the PR's exit state; add one more line,
  `BLOCKED: 전이 실패 closeout-blocked PR #<pr>(<repo_short>) — <one stderr line>`, to ④ Report and
  **touch that PR no further this tick**. The next tick's `resume` takes the marker-table path (the ledger
  holds no bounce trace), and what guarantees ③-1 runs again there is `closeout-step1-marker.sh`'s ⒜⒝⒞
  judgment.
- ⓑ **A spec/policy choice remains (including no verdict — after the single retry) → human hold.**
  `gh pr comment <pr> --repo <repo> --body "마감 검증: ⚠ 보류 — <reason>
  <!-- bodat:worker -->"`
  + `$SCRIPTS/transition.sh closeout-blocked <repo> <issue|-> <pr> --reason policy --note "<질문 한 줄>"`
  (removes `harvesting` from the PR + attaches `hold:policy` to the PR and the linked issue and tidies stage
  labels — `needs-human` is not attached, #244) → **blocked exit** (no merge). The reason is `policy` (neither
  `conflict` nor `ladder`). A missing verdict is **always this branch.**
  **If the transition exits non-zero**, report
  `BLOCKED: transition failed closeout-blocked PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report per
  `references/state-machine.md`'s "common rules for failed transitions".
- CLEAN/WARN → `gh pr comment <pr> --repo <repo> --body "마감 검증: ✅ <CLEAN or WARN n>
  <!-- bodat:worker -->"` (this comment is the step-1 completion marker).
- **Recording a reversed false BLOCKER (lessons).** If this PR already has a prior tick's
  `마감 검증: ⚠ 보류 — …` BLOCKER comment yet this re-verification is CLEAN/WARN, or a human released the stop
  and the original flowed through — that BLOCKER was reversed as a false judgment. Append one line,
  `- [YYYY-MM-DD PR#<pr>] <false-BLOCKER pattern → preventive action>`, to
  **`.loop/lessons-verifier.md`** under the path `$SCRIPTS/repo-dir.sh <repo>` resolves to and trim to the
  cap — **call the one place, `$SCRIPTS/lessons-trim.sh append <file> 20 "<line>"`** (it creates the file
  when missing). **Never append outside that call** (#208). **Cap: 20 entries** — when exceeded, delete whole
  entries oldest-first **until the entry count is at or below the cap** (an entry is one line starting with
  `- [`, or a `##` header through to just before the next entry — not line-by-line). If it is not a reversal
  (a normal CLEAN), record nothing.

**Step 2 — merge gate.** The merge command **must pass `--repo <repo>`** — closeout merges PRs in repos
outside cwd, so the ci-gate hook has to query that repo via `--repo` or it hits fail-closed (#47). Gate
conditions: `$SCRIPTS/closeout-ci-pass.sh <repo> <pr>` (exit 0) + the worker's `검증자 리뷰:` comment has 0
BLOCKERs + re-confirm `gh pr view <pr> --repo <repo> --json mergeable` ≠ CONFLICTING + the **merge gate**
`$SCRIPTS/merge-gate-hook.sh <repo> <pr>` exit 0 (BoDAT #8623) + the **`[dev]` line gate** `$SCRIPTS/dev-lines-gate.sh <repo> <pr> <issue|->` exit 0 (#693).
- **`[dev]` line gate — call it before the merge gate** (#693, Gun's decision of 2026-12-07: "check everything on the PR, worker checks included, then merge").
  It checks that every `[dev]` line in the BodaT PR and linked-issue bodies carries a pass tag from this PR (always 0 outside BodaT). If an unmarked live line
  would become `[dev]` in step 4, add `[dev]` to that line in the PR body **before** calling. closeout does not step lines.
  - **exit 1 (failed line)** → same procedure as step 1's BLOCKER worker bounce — `bounce-comment.sh closeout-blocker` (reason `m2 dev 실측 실패: <first stdout line>`) + `closeout-redispatch`.
  - **exit 3 (unjudged line)** → return it to the verify queue with `$SCRIPTS/transition.sh closeout-reverify <repo> <issue|-> <pr>` and **end this PR** —
    verify-runner waits for the slot/worker and steps it. No human call. If the transition exits non-zero, report `BLOCKED: 전이 실패 closeout-reverify PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report.
  - **anything else (2 undecidable · 64 · 127 etc.)** → do not merge; return it as for exit 3 and add one warn line to ④ Report.
- **Merge gate.** If the repo's origin default branch has `script/merge-gate`, that version judges the PR body; a repo without one is 0
  (a stale local checkout missing the gate file does not pass — the hook runs the fetched default branch in a temporary worktree).
  **Any non-zero exit blocks the merge** — exit 1 is a block the repo's gate decided (`머지 관문 막힘: <gate stdout lines>`), anything else (2 undecidable · 64 · 127 etc.) is
  `머지 관문 판정 불가: <one stderr line>`. Leave that line⏎`<!-- bodat:worker -->` on the PR **once** (do not re-post if a comment with the same body
  already exists), then `$SCRIPTS/transition.sh closeout-blocked <repo> <issue|-> <pr> --reason policy --note '<first line>'` (single quotes — blocked lines contain `"`·`$`·backticks)
  → **blocked exit**. Do not attach `needs-human` directly (#244 — machine stops are `hold:policy`, a human call is `policy-kept` after re-review).
  It clears when that line's verdict changes (Gun's answer → tag `통과`); if the label clears and it is picked again, it passes through this gate again.
  Rationale: on 12-02 PR #8507 merged 1 minute after `판정 건님`, so the 12-03 scheduled promotion was 0 (42 commits stalled behind it).
- **Re-verifying a rebased HEAD (`revalidate:true` pre-gate, #70).** If the candidate ② Pick took has
  `revalidate` true (= `closeout-ci-pass.sh` exited 2 — the current HEAD's local CI cache is empty, i.e. "not
  a fail but never run"), re-verify the current HEAD **before** judging the exit-0 gate above: one call to
  `$SCRIPTS/make-worktree.sh --sync <repo> <N>` secures the worktree and **force-syncs it to the rebased
  remote head** (`<N>` = parsed from the PR head `agent/issue-N`, same as step 3. The sync procedure and the
  trap that "an existing worktree is returned as-is and may still have the pre-rebase SHA checked out" are
  owned by that script's header comment — #445). If `--sync` exits **3 (uncommitted changes in the worktree —
  nothing was overwritten)** or **4 (no such head branch on the remote)**, do not merge: skip this PR and
  report `BLOCKED: worktree 동기화 실패 PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report.
  Then fill the **current HEAD** cache with `$SCRIPTS/run-local-ci.sh <repo> <N>`. If `run-local-ci.sh` exits
  non-zero (integration with the new base is broken), do not merge — end on hold, fail-closed
  (`$SCRIPTS/transition.sh closeout-blocked <repo> <issue|-> <pr> --reason policy --note "<질문 한 줄>"`
  + `blocked` exit, no new exit state — if that transition exits non-zero, report
  `BLOCKED: transition failed closeout-blocked PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report per the
  "common rules for failed transitions"). On 0 the cache is filled as pass, so join the exit-0 gate below.
  This path fires **regardless of whether step 3 made a doc commit.** (With `revalidate:false` the cache is
  already pass, so skip this re-verification.)

If everything passes, **perform step 3 (doc reconcile) here first** to create and push the doc commit on the
PR branch — so the squash merge includes it — and then run
`gh pr merge <pr> --repo <repo> --squash` (the ci-gate hook judges once more). That is, the step numbers run
1→2→3, but the step-3 commit is inserted just before the step-2 merge (step 3's header "before the merge" is
that insertion point). **Just before `gh pr merge`, if step 3 pushed a new doc commit**, re-confirm that
`$SCRIPTS/closeout-ci-pass.sh <repo> <pr>` is pass (exit 0) with bounded polling (e.g. every 2–3 s, at most 5
times; never wait indefinitely) — step 3's `run-local-ci.sh` fills the cache synchronously so it is usually
pass immediately — and if pass is not reached within the bound, do not merge and end on hold, fail-closed
(the same path as step 3's cache non-zero/unreached handling — the `closeout-blocked … --reason policy`
transition + `blocked` exit).
**Immediately after `gh pr merge` succeeds**, call `$SCRIPTS/cleanup-worktree.sh <repo> <N> --merged` to clean
up this PR's worktree (`agent/issue-<N>`) directly. `--merged` relaxes the unpushed guard for the trap where a
squash merge auto-deletes the remote head and `@{u}` disappears (the dirty guard stays — if dirty, warn and
defer, best-effort).

- **CONFLICTING → closeout rebases and proceeds itself.** Do not skip. Keeping `harvesting` occupation:
  `$SCRIPTS/make-worktree.sh <repo> <N>` to secure the worktree (`<N>` = head `agent/issue-N`) →
  `git -C <wt> fetch origin` → `git -C <wt> rebase origin/<BASE>` (`<BASE>` = the default branch).
  **If a conflict arises, spawn a rebase-repair agent synchronously** (read the worker template at
  `~/.claude/skills/issue-runner/references/worker-template.md`, fill its placeholders, but replace the
  "procedure" instruction with "in this worktree (`<WT_PATH>`), rebase onto `origin/<BASE>`, resolve the
  conflicts faithful to the original intent, `git push --force-with-lease`, **no merge commits**. **If you
  cannot resolve it, `git rebase --abort` and write in your exit report ⑴ the list of conflicting files (all
  paths) ⑵ why it exceeds the rebase scope — the extra work required (e.g. a guard on a new branch + 1 test
  that bites)**", keeping the push discipline and prohibitions. The agent's scope is "the rebase and only the
  test alignment it breaks") → after the agent exits, regenerate the rebased HEAD cache with
  `$SCRIPTS/run-local-ci.sh <repo> <N>`. On non-zero (integration with the new base is broken), do not merge —
  **delegate fail-closed**: `$SCRIPTS/transition.sh closeout-redispatch <repo> <issue> <pr>` returns the
  linked issue to `agent-ready` (or spins one off) and hands it over; blocked exit. On 0, join the exit-0 merge
  gate above and squash-merge normally. If the agent **cannot resolve** the conflict (rebase abort, repeated
  failure), closeout does not resolve a semantic conflict itself (no unattended forced resolution) — instead
  **split the hold reason** (#344). The resume itself is done by the follow-on resume sweep (`hold:conflict`,
  one automatic resume):
  - **`--reason policy`** (a human's job — not an automatic-resume candidate) — if either: ⓐ **security
    boundary** — the conflicting files touch authentication, authorization, session, secret/credential,
    external-input validation, or trust-boundary paths. Use the repo `CLAUDE.md`'s designated
    security-boundary paths if it has them; otherwise, when the file path/name contains `auth`·`session`·
    `secret`·`credential`·`permission`·`policy`, or the agent reported it had to touch such code while
    resolving. ⓑ **wide scope** — **4 or more** conflicting files, or **6 or more** PR-unique commits
    (`git rev-list --count origin/<BASE>..HEAD`).
    `$SCRIPTS/transition.sh closeout-blocked <repo> <issue|-> <pr> --reason policy --note "<질문 한 줄>"`
    — `--note` is the one-line question the human must answer, and must name which criterion (security
    boundary / scope) was hit (e.g. `보안 경계 — lib/auth/session.rb 충돌, 세션 만료 분기 어느 쪽?`).
  - **`--reason conflict`** (the loop will auto-resume it once) — everything else. `--note` is not a question
    but **the one-line scope the resuming worker receives** (the worker-resume-scope sentence form):
    `충돌 <상대 PR #M>·<파일 목록> — 워커 재개 범위: origin/<BASE> 위로 rebase 해 원안 의도대로 해소 + <에이전트가 보고한 추가 작업>`
    (i.e. `conflict <other PR #M>·<file list> — worker resume scope: rebase onto origin/<BASE> resolving per the original intent + <additional work the agent reported>`;
    e.g. `충돌 #5114·client.rb, client_test.rb — 워커 재개 범위: origin/main 위로 rebase 해 원안 의도대로 해소 + proxy_push 분기 before_send: guard + 무는 테스트 1건`).
    `$SCRIPTS/transition.sh closeout-blocked <repo> <issue|-> <pr> --reason conflict --note "<워커 재개 범위 한 줄>"`
    If the agent's exit report has no conflicting-file list (the judgment input is missing), it is **not**
    "everything else" — go **`policy`, fail-closed** (note:
    `판정 입력 부재 — 에이전트가 충돌 파일 목록을 보고하지 않음, 워커 재개인가 사람인가?`).
    **A PR with no linked open issue (`<issue>` is `-`) is also `policy`, not `conflict`** (#345).
  Either branch ends in a blocked exit (this path is the only one whose reason is `conflict`). If either
  transition (redispatch·blocked) exits **non-zero**, report
  `BLOCKED: transition failed <transition> PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report per
  `references/state-machine.md`'s "common rules for failed transitions".

**Step 3 — doc reconcile (before the merge, a commit on the PR branch).** Turn the `- [ ]` items in the plan
document sections whose implementation step 1 confirmed into `- [x]`. Commit and push from the PR-branch
worktree (`$SCRIPTS/make-worktree.sh <repo> <N>` secures it — `<N>` parsed from the PR head branch
`agent/issue-<N>` via `gh pr view <pr> --repo <repo> --json headRefName`, idempotent) so the squash merge
includes it (never push to main directly). If there is an epic, leave a progress roll-up comment.
- **Absorbing surface corrections (ride them on the same commit).** Among step 1's verifier WARN/NIT items,
  the **surface-correction** class is not handed to step-6 spinoff issues — **fix it right here** and load it
  onto this commit. **The criterion, what it accepts and what it blocks are one copy in
  `references/loop-conventions.md` §10** (**the same one line** as verify-runner ⓪). If it passes the
  criterion, fix it here; if even one item trips, it is a step-6 issue.
  - **State what you fixed in a comment on the original PR**: `표면 교정(closeout 3단계): <file> — <what>`.
  - If the cache top-up below exits non-zero (local CI failed), **revert that correction commit** and take the
    original fail-closed path.
  - If the verifier raised a BLOCKER, or this PR is heading for a hold or a re-dispatch, do not touch it
    (passing PRs only).
- **Cache top-up (right after the push, option 1).** If you pushed a doc commit, call
  `$SCRIPTS/run-local-ci.sh <repo> <N>` once **right after** (`<N>` = the issue number parsed above — used to
  identify the worktree path `issue-<N>`; different from `closeout-ci-pass.sh`'s `<pr>`). That helper reads
  the worktree HEAD SHA and fills the **main repo slug**'s local CI cache via `repo-dir.sh` — exactly where
  the step-2 merge gate reads. **Idempotency guard before the call**: if
  `$SCRIPTS/closeout-ci-pass.sh <repo> <pr>` is already pass (exit 0), do not rerun `run-local-ci.sh`. If
  `run-local-ci.sh` exits non-zero (= bin/ci failed), the cache was not filled as pass, so do not merge — end
  on hold, fail-closed
  (`$SCRIPTS/transition.sh closeout-blocked <repo> <issue|-> <pr> --reason policy --note "<질문 한 줄>"`
  + `blocked` exit — if that transition exits non-zero, report
  `BLOCKED: transition failed closeout-blocked PR #<pr>(<repo_short>) — <one stderr line>` in ④ Report per the
  "common rules for failed transitions").
- **Single-issue degrade**: if there is no `Plans/*.md` or `## Plan`, skip the doc edit. If there is no epic,
  skip the roll-up. Reconcile only the issue's own checkboxes. With neither, this step is a no-op — **and since
  there is no new doc commit or push, skip the cache top-up too** (there is no new HEAD SHA to fill).

**Step 4 — deploy-lane handoff (dry run).** **closeout does not deploy (the issue-runner repo itself is the one exception — "deploys on merge" below); it hands a deploy-wait issue to the
deploy-cycle loop.** Fill `references/deploy-check-issue.md` (`<DEPLOY_CMD>` = the repo's deploy entry point,
or "repo deploy procedure" if unknown; `<VERIFY_URL>` = the prod base URL (reference for operators and
e2e-test), or leave it blank if unknown; `<LIVE_CHECKS>` = **every live line in the PR test plan
and the issue body that has no verdict yet** — and every tagged `[dev]` line
(the step 2 gate confirmed they passed — carry them **tag and all** so promotion needs no dev round, #693) ·
"post-deploy live verification" · hardware / real-device lines. It is the sole handoff destination for verification
items step 1's verifier excluded from the merge gate — a line dropped here is never stepped again).
If the PR body's `## 결정·가정` section has lines other than `없음`, append `결정·가정:` and those lines verbatim to the end of `## 변경 요약` (#685).

**`<LIVE_CHECKS>` must be one of two shapes — no prose.**
- If there is **nothing at all** to step through (no `[dev]` line and nothing for after
  the deploy), exactly the single word `없음`. Add no explanation after it. Only `[dev]` lines left is still not `없음` —
  carry them as a list.
- Otherwise, a **`- [ ]` checkbox list**. One line = one action one actor (verify-runner · the post-deploy
  round · `e2e-test`) steps through once. Background, rationale and caveats go in `## 변경 요약`; leave only what is to be stepped here.
- **closeout does not climb the ladder — it only classifies** (Gun's decisions 13·15 of 2026-11-08; the per-actor cap
  table is `references/loop-conventions.md` §9). The actors that step lines before the deploy are verify-runner on the
  PR branch and the BoDAT dev round on the merged `main`; after the deploy it is e2e-test. closeout writes **one prefix
  mark** per carried line to record its nature — the mark is **shape enforcement of the same grade** as `없음` and
  `- [ ]` (#309). The basis for the test is the mark, not the sentence's meaning:
  - **`[dev]` — the default.** A line whose verdict stands on the production dump (m2 dev) — screens · filters · state
    transitions · write round trips · claim→outcome reproducible with dev workers (`zdev_`). `- [ ] [dev] <action>`
    (BoDAT only, #596). verify-runner steps it on the PR before the merge (#693).
  - **`[기계]`** — a check no human eye can see that only means something on prod (e.g. rows the old code wrote between
    the migration and the new code booting). The post-deploy round steps it.
  - **`[칸 ③-prod]`** — a real-device line that must be stepped on the deployed code with the production TEST worker
    (profile #18) — only what a dev worker cannot reproduce. The old mark `[칸 ③]` keeps being read with the same
    meaning (`smoke-tally.sh` · `deploy-wait-issue.sh` · BoDAT deploy-cycle ⑤) — do not write it anew.
  - **BoDAT `[건님]` covers three cases only** (BoDAT `Plans/m2-automation-redesign.md` decision 10, #8767) — (1) work that needs a
    human's hands or equipment (on-site install, UAC, staff PC) (2) prod operations the machine has no rights for (prod mini secrets,
    sudo reload) (3) decisions only a human can make (target of a prod operation, accepting downtime). A line that looks at a prod
    screen is `[기계]`. An operation that changes prod data is not a post-deploy line — split it into a `[dev]` line stepped on dev.
    **End every line with a `(왜: … 면 문제)` failure condition** — the post-deploy verdict uses that condition, not the line wording.
  - **BoDAT requires a mark on every line** (decision 18) — `[건님]` for a human operation, `[dev]` when
    unsure. A line with no mark is rejected by `deploy-wait-issue.sh` (exit 65). **The owner marks `[상원]`·`[지혜]` are not used in
    deploy-wait issues** (#643, 건님 decision 2026-11-26 — the same exit 65) — write a post-deploy prod screen check as
    `- [ ] [기계] 배포 뒤 운영 <화면>(<경로>)에서 … (dev 불가: 운영 화면)` with a `(왜: … 면 문제)` failure criterion on the line — after deploy a machine reads the prod screen and closes it
    (BoDAT `Plans/m2-automation-redesign.md` decision 10, ggqgga/BodaT#8767 — not handed to a human owner). It must show how it is stepped — if it
    needs a means outside the browser, write that means on the line so `e2e-test` can step it straight away.
  - **Post-deploy marks `[기계]`·`[칸 …]`·`[건님]` require `(dev 불가: <reason>)` inside the line** (decision 18, 2026-11-14) — state the
    concrete reason it cannot be stepped on dev (e.g. `(dev 불가: 운영 DB 줄 수)`). Only `[dev]` lines are exempt
    (`[칸 ③] [dev]` passes too). A missing reason is the same exit 65.
  - **BoDAT `[dev]` lines end with the means to step them** (BoDAT decision 22, ggqgga/BodaT#8330) — e.g. `(수단: zdev_TH_01 · 주입 dom_error)`.
    Copy the means from the PR test plan when it is there; otherwise move the line as is and do not invent one (building the means is the implementing PR's job).
  - **Do not move BoDAT "check on the next provisioning/install/deploy" lines** (BoDAT decision 21) — that check belongs to the script's self-check
    (assertion · nonzero exit · red console summary / `/pcs` card / deploy report). If the PR added a self-check, drop the line and write one line
    "자기검사가 대신함" in `## 변경 요약`; if such a line exists without a self-check, move it as `[건님] … (dev 불가: <reason>)` and write `자기검사 없음 — 결정 21` in `## 변경 요약`.
  - Repos other than BoDAT have no `[dev]`·`[기계]` — classify with no mark (normal for those repos) or with `[칸 ③-prod]` only.
- **Carry lines verify-runner judged on the PR branch together with their tag.** If a PR test plan or linked-issue line
  ends with a BoDAT verdict tag `{판정 통과|실패|dev시험조건필요 · <missing thing> · PR#<M> <SHA> · <시각>}` (the old name `dev미비` and the old `dev미비 #N` form still parse) (verify-runner 2-b) — even if it
  was `[x]` in the PR — carry it as `- [ ] [dev] <action> … {판정 …}` with the tag and evidence **unchanged to the
  letter** (never as `[x]` — promotion reads the tag, and an `[x]` line is not carried by deploy-cycle ⑤ and vanishes).
  The tag grammar SSOT is BoDAT `script/dev-verdicts`.
  Carry the two fragments at the end of the evidence, `안 봄:` (not checked) and `읽기 감사:` (read audit), **as they are, on the same checkbox line,
  before the `{판정 …}` tag** (#693) — do not shorten them or move them to a new line (the BoDAT deploy-cycle report collects `안 봄:`).
- **Not trying is not failing.** Classification is not a verdict, so it needs no attempt or failure citation — a line
  that only says "needs real hardware" is still marked by its nature and carried. Never attach a mark by default —
  `[칸 ③-prod]` goes only on lines a dev worker cannot reproduce (the moment it is attached, a line that would close
  before the deploy slips to after it).

**Branch — if you merged, always create a promotion ticket (user decision, 2026-08-16). A merged PR files
exactly one deploy-wait issue, without exception.** Do not judge — test-only or a one-line comment, being
merged means it entered the promotion scope, and that fact must be visible to a human.
**The only exception is a lane the repo itself decides** (BoDAT #8659): before issuing, call
`$SCRIPTS/repo-script.sh <repo> script/change-lane --pr <pr>`; if stdout is exactly `docs` or `ops` (docs lane · ops lane — the
promotion gate passes them by the same judgment), do not issue and leave one PR comment
`배포 대기 이슈 생략: <lane> 레인 (script/change-lane)`. Anything else (`code` · empty output = repo without the script · non-zero
exit) issues — when the judgment fails, issue (fail-closed: a code commit without an issue is blocked by the promotion gate).

- **Issuance command (required form — never substitute prose).** The whole issuance procedure — title shape ·
  body sections · labels · the 3-rung missing-label ladder · label readback right after issuance · the PR
  marker — is **one call to `$SCRIPTS/deploy-wait-issue.sh`** (#446). Do not assemble `gh issue create` by
  hand here:

  ```
  $SCRIPTS/deploy-wait-issue.sh <repo> <pr> --sha <merge SHA> \
    --title "<one-line summary>" --summary-file <change-summary file> --items-file <items file|없음> \
    [--verify-url <production base URL>] [--deploy-cmd <deploy entry point>] \
    [--parent-issue <parent issue#>] [--hardware]
  ```

  Always pass the issue the PR closes as `--parent-issue` — its `Epic #N` becomes the deploy-wait issue's first line and an epic
  sub-issue link (BoDAT decision 8, #8767). Omit it when the PR closes no issue **or closes an issue in another repo** — the script
  looks the parent up in the publishing repo, so a foreign number fails inheritance with exit 3 (#673, 12-05). Pass P via `--priority` then.

  **The title regex (`배포 대기: PR #<M>`) · the section names (`## 검증 URL`·`## 라이브/하드웨어 검증 항목`) ·
  `없음` · `(승격만)` are the parsing contract deploy-cycle and hotfix read**, and their SSOT is that
  script's header comment (not this prose — to change a literal, fix its consumers first). What it does: it
  enforces the item shape (either the single line `없음` or **every line** a `- [ ] ` checkbox — one prose
  line and it exits 65 **before issuing**) → appends ` (승격만)` to the title when there are 0 checkboxes →
  issues with `--label deploy-wait` (plus the P inherited via `--parent-issue`, and `needs:hardware` only when
  `--hardware` **and the repo defines it**) → on a missing label, `setup-labels.sh` once + one retry → and
  failing that, **issues with no `--label` at all** to prevent ticket loss → reads the labels back and tops
  them up → leaves the marker `배포 대기: #<number>` on the PR. stdout is the issue number, one line. Omit
  `--verify-url` when `<VERIFY_URL>` is unknown.
  - **exit 0** → the marker landed too, so **end as approval-required**.
  - **exit 65 (shape violation before issuance — the issue does not exist yet)** — it means `<LIVE_CHECKS>` is
    prose, or (BoDAT) a line has no owner mark, or a `[기계]`·`[칸 …]`·`[건님]` line lacks `(dev 불가: <reason>)`, or a line carries `[상원]`·`[지혜]` (rewrite it as `[기계]` + `(dev 불가: 운영 화면)`) (stderr names the first one). Move background and rationale into `## 변경 요약`, leave only `없음` or `- [ ]` in the items slot,
    and **call it again**. **Do not end step 4 on exit 65** — if it is still 65 after one more call: for a **mark violation (BoDAT)** prefix the unmarked lines with `[dev]` and
    call again (for a **reason violation**, either add a concrete `(dev 불가: <reason>)` or switch the line to `[dev]` (default) and call again — never drop the item)
    (for an **owner-mark violation**, replace that line's `[상원]`·`[지혜]` with `[기계]` and add `(dev 불가: 운영 화면)`, then call again —
    prefixing `[dev]` still yields 65, and an `[x]` line carried with its verdict tag is no exception; never drop the item) (never fall back to `--items-file 없음` — that silently drops verification items). Only for a **prose
    violation** move the prose to `## 변경 요약` and **issue** with `--items-file 없음` (a `(승격만)` ticket). In that case also
    report `BLOCKED: 배포 대기 항목 형태 위반 — PR #<pr>` in ④ Report.
  - **exit 1 (no issue created)** — report `BLOCKED: 배포 대기 이슈 발행 실패 — PR #<pr>` in ④ Report.
  - **exit 2 (the issue was created — number on stdout)** — labels/marker are off. Report
    `BLOCKED: 배포 대기 이슈 deploy-wait 라벨 부착 실패 — #<번호>` in ④ Report and ask the human for
    **the 3-rung recovery in `references/loop-conventions.md` §8**. Do not stack another attempt at the same
    label edit here (#223). Never pass over it silently.
  - **exit 3 (the issue was created · `deploy-wait` and the marker are fine — only an extra mark is
    missing: `needs:hardware` (#570) · BoDAT stage label · epic inheritance/link)** — `--hardware` was given but the existence lookup failed (transient outage) or the label
    did not attach. Report `BLOCKED: 배포 대기 이슈 needs:hardware 누락 — #<번호>` in ④ Report and ask the
    human for one line: `gh issue edit <번호> --repo <repo> --add-label needs:hardware` (not the 3-rung recovery).
    A missing BoDAT first stage label (`dev 검증 대기` when an open `[dev]` line lacks this PR's pass tag, otherwise `승격 대기`), a failed parent
    inheritance, or a missing epic sub-issue link is the same exit 3 (ggqgga/BodaT#8767) — report it as
    `BLOCKED: 배포 대기 이슈 부가 표시 누락(<what stderr names>) — #<번호>` and ask only for that one step.
    With `--parent-issue`, the parent's `Epic #N` becomes the body's first line.

  `deploy-wait` is both the bucket label `loop-status.sh` uses to separate deploy-waiting from needs-human and
  **the lane mark by which the deploy-cycle loop picks this ticket up** — that one label is mandatory.
  **closeout does not attach `needs-human` (#243, plan stage 2) — do not revert this.** The actor that
  attaches it is deploy-cycle.

**The issue-runner repo itself deploys on merge (user decision 2026-10-28).** If `<repo>` is `ggqgga/issue-runner`,
if the filing above returns **exit 0 or 3** (deploy-wait label and marker intact) **deploy on the spot and close the ticket.**
On exit 2 (label/marker off) follow the recovery above and do not deploy — without the label the backstop cannot pick it up either. Do not wait for the 07:25 deploy-cycle — there is no release, and pulling the mini checkout is the deploy
(the dev-server split and the deploy window are BoDAT's alone). The ticket is still filed (one PR = one ticket, 2026-08-16).

```bash
D=~/Projects/refs/issue-runner   # closeout runs on the mini — from a MacBook session wrap the same line in ssh bodat-mini '…'
git -C $D pull -q --ff-only && git -C $D merge-base --is-ancestor <merge SHA> HEAD && git -C $D rev-parse --short HEAD
```

- **On failure** (dirty checkout or non-ff · not an ancestor) do not close — put `BLOCKED: issue-runner 즉시 배포 실패
  #<number> — <one stderr line>` in ④ Report. The 07:25 deploy-cycle picks the ticket up again as a backstop.
- **Success + items `없음` (or all `[x]`)** → `gh issue close <number> --repo ggqgga/issue-runner --comment "배포 완료 — 미니
  issue-runner <sha> (머지 즉시 배포)"`.
- **Success + `- [ ]` left** → do not step them. File a `테스트` issue in exactly deploy-cycle ⑤(b)'s shape and close the
  ticket (shape SSOT: BoDAT `.claude/skills/deploy-cycle/SKILL.md` ⑤(b) — on the mini
  `~/Projects/BODA/BoDAT/.claude/skills/deploy-cycle/SKILL.md`). Write `미니 issue-runner <sha>` where it says
  `$NEW_TAG (release $TARGET)`. **Close only once you have the `테스트` issue number** — if filing fails, leave the
  ticket open and put `BLOCKED: 테스트 이슈 발행 실패 #<number>` in ④ Report (so the items are not lost).
- Then end as approval-required.

**The `<LIVE_CHECKS>` shape discipline still stands** — it no longer decides whether the issue is filed, but
it still decides what is left after the deploy:

- **If there is at least one checkbox**, that list is the condition for closing the issue — after the deploy
  deploy-cycle ⑤ carries the leftover lines into a `테스트` issue and BoDAT `e2e-test` steps them.
- **If it is `없음`**, append `(승격만)` to the issue title and leave `없음` as-is under
  `## 라이브/하드웨어 검증 항목`. The deploy-cycle lane closes this issue once promotion is done.

**Do not bundle.** Never merge several deploy-wait issues into one (user decision, 2026-08-13). However many
there are, keep **one PR = one ticket = one vessel with a clear closing point**.

**Step 5 — retired (2026-11-08, #606).** There is no post-deploy Chrome smoke step — step 4 is followed by step 6.
Post-deploy checks belong to deploy-cycle ④ (server liveness) · ⑤ (carrying leftover verification items into a
`테스트` issue) · BoDAT's post-deploy `[기계]` round (prod data) · the operators' Slack #3-확인요청 (prod screens).
The number is left empty (step 6's markers and wording use its number). (rationale: closeout-rationale §18)

**Step 6 — spinoff issues.** The input is the worker PR body's `follow-up:` items plus the adjacent work
step 1's diff review flagged. **Do not transcribe the input into issues — judge every item first; an issue is
only the last of five branches, ⓔ** (user decision 2026-09-13, #411). The reviewer is input, not the decider —
"codex said P2, so it's an issue" is not a verdict (rationale: closeout-rationale §15).

| Nature of the item | Handling |
|---|---|
| ⓐ Ends inside this PR's files and changes no behavior (comments, terms, anchors, guard tokens, test names — what `references/loop-conventions.md` §10 accepts) | **Absorb** — the class step 3's surface-correction commit should have taken. If it is past the merge and there is no commit to ride, do not issue it; write `흡수 누락:` in the verdict comment below |
| ⓑ A scenario outside the loop's normal operation (a human rewriting history · settings outside the docs · a limit set past its cap) | **Reject** — `기각: <reason>` in the verdict comment |
| ⓒ The target code is being changed by a sibling PR, or the line is no longer in `origin/<default>` at issuance time (check with `git grep`) | If it already merged and the code is gone, **reject**. If the sibling has **not read its body yet** — the linked issue is waiting as `agent-ready` (no `agent:claimed`) or the PR is `flow:verify` (before the verifier picks it — a worker reads the body when its round starts, the verifier when it picks) — **append the finding to the sibling's linked issue body** — `gh issue edit <sibling issue> --repo <repo> --body-file` adding a `## 인접 지적 (closeout 6단계, PR #<origin>)` section + one line of what and why at the end (skip if a section for the same origin PR already exists — idempotent). **Re-read the sibling's state right after the edit** — if another loop claimed or picked it meanwhile (`agent:claimed`·`verifying`), it already read the pre-edit body, so **send this item back to ⓔ** (the race window is seconds, but losing it loses the defect for good). The body is the only **consumed input** (workers read the issue body, the verifier receives `<ISSUE_BODY>`). PR comments are not a channel (#379). closeout does not bounce another lane's PR (ownership). If the sibling is already running (`flow:claimed`·`verifying` — the body has been consumed), past ✅ (`flow:ready`·`harvesting`), or has no linked issue, nobody will read it, so **judge it ⓔ** |
| ⓓ A fork only a human can settle ("one of the two") | **Raise it to a machine-hold state, no issue** — the target must be an **open** issue (the resume sweep scans `--state open` only — a `hold:policy` on a closed issue is never seen): the parent epic (open) → else the deploy-wait issue step 4 filed (if it was closed meanwhile, `gh issue reopen <number> --repo <repo>` first). On that issue run `$SCRIPTS/transition.sh closeout-blocked <repo> <that issue> - --reason policy --note "<the one-line question a human must answer>"` (PR slot is `-` — the origin PR is already merged). That attaches `hold:policy` and leaves the question as a `사람 확인(policy):` comment, which the resume sweep ③ re-review carries into human-wait. A comment alone is invisible to every tick because `loop-status.sh` counts by labels only. One line in ④ Report: `사람 결정 요청 #<number>` |
| ⓔ What remains after ⓐ–ⓓ: a **real defect that must be fixed** — code outside this PR, or inside it when step 3 passed it on as "changes behavior". The source (verifier P2 · a P1 downgraded to WARN as out of scope · worker `follow-up:` items) is not a condition — follow-up items go through ⓐ–ⓓ first too | **Issue** — fill `references/spinoff-issue.md` and file an agent-ready issue with the command below. The body's second line `Spinoff of PR #<pr> (issue #<parent>)` origin line is filled by the script |

Leave the verdict as one comment on the original PR — `파생 판정: ⓐ N · ⓑ N · ⓒ N · ⓓ N · ⓔ N — <branch and one-line reason per item>`
(ending with `<!-- bodat:worker -->`). **That comment is the step-6 completion marker** (① Reconcile marker table) —
post it **last, after every branch action** (ⓒ body edit · ⓓ transition · ⓔ issuance) has succeeded. If the tick is
cut short, the next tick re-runs step 6 for lack of the marker; ⓒ skips when a section for the same origin PR exists
and ⓔ is blocked by the `파생:` marker, so the only repeat is ⓓ's (idempotent) transition. If ⓔ is 0, step 6 ends
with that comment — zero issuance is the normal case.
The whole issuance procedure for ⓔ — inheritance (#261) · the body's first line `Epic #N` · the second line
`Spinoff of PR #<pr> (issue #<parent>)` origin line (#411) · labels · the missing-label fail-closed · readback
right after issuance · the parent PR marker — is **one call to `$SCRIPTS/spinoff-issue.sh`** (#447). Do not
assemble `gh issue create` by hand here.

- **Deciding the parent (the input to inheritance — this is this step's judgment, not the script's).** The
  parent is **the N in the closing PR's head branch `agent/issue-<N>`**, first. Use
  `closingIssuesReferences` only to **cross-check** that N is in that list, or as the **fallback** when the
  head is not in `agent/issue-*` form — `[0]` is not guaranteed to be the branch issue. If you can obtain
  neither, do not pass `-` to the script: **do not file** — report
  `BLOCKED: spinoff parent unknown — PR #<pr>` in ④ Report (never file without inheritance).
- **Issuance command (required form — never substitute prose).** Write the filled `spinoff-issue.md` to a
  file and pass it with `--body-file` (the template is **body-only**, so labels written into it would render
  in the issue body — the script supplies labels on the command line):

  ```
  $SCRIPTS/spinoff-issue.sh <repo> <parent issue#> <parent PR#> \
    --title "<title>" --body-file <body file> [--label <repo-convention label>...]
  ```

  The rules' SSOT is that script's header comment. What it does: reads the parent **once** via
  `spinoff-inherit.sh` to get `epic=`·`priority=` → fills the body's dedicated `<EPIC_LINE>` slot with
  `Epic #N` (a blank line when there is no epic), guaranteeing it is the **first line** → fills the `<ORIGIN_LINE>` slot with
  `Spinoff of PR #<pr> (issue #<parent>)`, guaranteeing it is the **second line** (#411) → issues with
  `--label agent-ready --label spinoff --label "$priority"` plus the convention labels you passed → on a
  missing label, per the `references/loop-conventions.md` §8 "issue filing" row → reads the labels and the
  `Epic #N` first line back and tops them up → leaves the marker
  `파생: #<new number> (Epic #<N|없음> · <P>)` on the parent PR. stdout is the new issue number, one line.
  - **exit 0** — copy the stderr `marker:` line verbatim into ④ Report's `파생` item.
  - **exit 1 (no issue was created · no output)** — unknown parent, inheritance failure, or filing failure.
    Report `BLOCKED: spinoff parent unknown — PR #<pr>` or `BLOCKED: spinoff issuance failed — PR #<pr>` in ④ Report.
  - **exit 2 (the issue was created — number on stdout)** — one of labels/body/marker is off. Report
    `BLOCKED: spinoff issue labeling failed — #<number>` in ④ Report (recovery is a human's job: rerun
    `setup-labels.sh` → `gh issue edit --add-label`). Do not stack another attempt at the same edit here.

  What you pass via `--label` is **the repo convention axis only** (BoDAT's `difficulty:*`·`frontend` (only
  when touching UI)·`needs:hardware` — the label section of the repo CLAUDE.md is SSOT). `agent-ready`,
  `spinoff` and P are attached by the script, so do not pass them again. Do not raise `priority` by hand — to
  raise it, a human raises it per epic (#401).
- **Surface corrections step 3 already absorbed are not filed here.** When one finding mixes surface and code,
  step 3 takes the surface and **only the code part** becomes an issue — do not restate the already-fixed part
  in the issue body.

## ⑤ Drain — continue to the next candidate immediately

**Immediately after** the ③ pipeline drives the picked PR to a terminal state
(success·approval-required·blocked·dup), accumulate that PR's result for ④ Report and **go back to
①①-b② without waiting for the next tick**:

- Run ① Reconcile + the ①-b stuck sweep + ② Pick again. If ② Pick **takes a new candidate**, continue
  immediately into the ③ pipeline with that PR.
- If ② Pick has **0 candidates**, the queue is empty — stop draining, report **all PRs processed this tick
  tallied at once** in ④ Report, and schedule the next tick on the `/loop` interval.

Infinite-loop prevention: each iteration reduces the eligible/adoption set by at least 1. If the same PR is
picked twice (unexpected — a missing marker, etc.), skip that PR and report
`BLOCKED: re-selection loop — #<pr>` in ④ Report to break the drain. If a separate cap is needed, one tick's drain
runs at most the length of the eligible snapshot (PRs opened after the snapshot belong to the next tick).

## ④ Report

**The first line is the wake token — verbatim Korean, in backticks, nothing else on that line** (`references/loop-conventions.md` §11 —
even on a quiet tick). Use one of the three:
- `신호로 깸` (woken by a signal)
- `주기로 깸(처음 잡음 N)` (woken by the interval; N = items this tick was the first to pick up)
- `알림으로 깸` (woken by a completion notification)

The retrospective tally reads this string with a regex, so style and output-style guidance does not apply to it. Rewriting it as a sentence
or prefixing a label ("why I woke: …") makes it uncountable. Explain from the next line on. `<why you woke>` at the head of `--delta` is the same string.

When the drain ends (② Pick has 0 candidates), after the wake-token line report **all PRs processed this tick summed**
(N is this tick's cumulative count): `closed N · verify-hold N · dup-closed N · deploy-wait N · spinoff N · recovered N · re-dispatched N · stale N`
(the Korean report line calls the third one `중복종료 N`).
Count PRs the ①-b sweep adopted to close/rebase as `recovered N` (also reflected in `closed`
if it became that tick's Pick), and `stale_reverify` re-dispatches / `held` needs-human as
`re-dispatched N`.

Below that, **name the numbers item by item**:
`closed: PR #4795(bodat)←#4788 · spinoff: #4823(bodat)←PR #4788 (Epic #4968 · P2) · re-dispatched: #4770(bodat, stale_reverify)`.
Write the spinoff item in the **same shape** as step 6's PR marker comment —
`#<new number> (Epic #<N|없음> · <P>)`.
The repo short-name rule is per `references/loop-conventions.md` §6.
Epics closed by ①'s epic sweep are appended to the same line as
`에픽 종료: #285(runner, leaf 4)` — omit that fragment entirely when none were closed
(`note` is never reported).

**Also report `승격 대기 N커밋` every tick (never omit it).** Do not drop it even on a tick
with zero closeouts — it is the only number a human reads to see whether anything is waiting
to be promoted. If the repo has a promotion pointer branch (`release` etc.), count with
`git fetch origin <pointer> <default-branch>` then
`git rev-list --count origin/<pointer>..origin/<default-branch>`; if the repo has no pointer
branch, write `승격 대기 —` to state that it does not apply. If it is 0, write
`승격 대기 0커밋` verbatim (do not omit — omission and 0 are different).
(The `loop-status.sh` block below also prints promotion-waiting, but this line **stays** —
the duplication is deliberate redundancy given that omission history.)

**Pipeline snapshot (required every tick).** After the lines above, run
`$SCRIPTS/loop-status.sh --post closeout --delta "<why you woke> · <this tick's one-line summary>"` and paste its
output verbatim — the pasting discipline (no `cd` · even on a quiet tick) and the exit 1·64
handling are per `references/loop-conventions.md` §7.
- The stderr `blocked: PR #<pr>(<repo>) — ✅ 이후 미해결 코멘트 <n>건(마커 없음 = 사람 리뷰
  대기)` line from `$SCRIPTS/closeout-eligible.sh` (see ② Pick; literally "N unresolved
  comments after ✅, no marker = awaiting human review") is pasted verbatim as a `막힘`
  (blocked) item, one line — not as a warn. It is normal for it to repeat every tick until
  verify-runner re-verifies and stamps a new ✅ (a human reply does not clear it — see ② Pick).

State the 6 exit states — for **each** PR processed (per-PR when the drain handled several):
- **success** — ran steps 1–4 · 6, merged the PR, and issued follow-ups (including adopt/rebase recoveries).
- **clean no-op** — ② Pick had 0 candidates, so there was no PR to close (but if there were ①-b re-dispatches it is not a no-op — report `re-dispatched N`).
- **blocked** — step-1 verification was a BLOCKER, or step-2 rebase integration failed, so it is on hold (no merge).
- **dup** — step-1 verification judged it "already on `origin/main`·duplicate", so
  `closeout-dup` closed the PR and the issue without merging (no `needs-human` — the loop
  finished it). Counted as `dup-closed N` (`중복종료 N` in the Korean report line).
- **approval-required** — step 4 issued a deploy issue and handed it to the deploy-cycle lane.
- **stagnated** — quiet for `QUIET_TICKS` consecutive ticks (the ①-b sweep runs every tick even then).

Even after `QUIET_TICKS` consecutive quiet ticks, ①② still run on every tick —
stagnated only affects reporting; no step is ever skipped. (rationale: closeout-rationale §16)

## References

Non-operational notes — they do not affect tick execution.

- Incident history and design rationale: `references/closeout-rationale.md` (§1–§18, **Korean only**). The
  `(rationale: closeout-rationale §N)` line at the end of each section points at that section.
- Role split: issue-runner = the factory that opens work (never merges, preserves
  invariants), closeout = the closing dock (monopolizes merging). The two loops
  prevent conflict via `harvesting` label occupation.
- Deploy lane (deploy-cycle): closeout does not deploy to production or promote (sole exception: the issue-runner
  repo itself, pulled on the mini and closed in step 4, 2026-10-28)
  release — step 4 files a dry-run deploy-wait issue and hands it to the deploy-cycle
  loop, which owns deploying, promoting and closing; its ⑤ carries leftover verification items
  (rung ③-prod, the production TEST worker, included) into a `테스트` issue for `e2e-test`. The rest — merge, doc reconcile, follow-up issuance — closeout does
  unattended.
- Operation: run closeout as a `/loop` session separate from issue-runner
  (start it with `claude -n closeout`, then `/loop 60m /closeout`) — the two coordinate occupation purely by label.
- Dependencies: the deterministic helpers (`closeout-reconcile.sh`·
  `closeout-eligible.sh`·`closeout-ci-pass.sh`·`closeout-step1-marker.sh`
  (the ① marker table's step-1 judgment)·`transition.sh` (label moves)·
  `loop-status.sh` (the ④ Report snapshot)) live in `$SCRIPTS`
  (=`~/.claude/skills/issue-runner/scripts`), and the 3 references
  (`verifier-prompt.md`·`deploy-check-issue.md`·`spinoff-issue.md`) live in
  `skills/closeout/references/`.
- The attempt order, transports and citation rules for anything needing live measurement
  are in `~/.claude/skills/issue-runner/references/live-verification-ladder.md`
  (rung ①dev → ②worker runtime → ③-dev dev worker / ③-prod production TEST worker → ④human. Step 4 does not climb
  these rungs; it only picks each `<LIVE_CHECKS>` line's mark (`[dev]`·`[기계]`·`[칸 ③-prod]`) — the precondition for
  `--reason ladder` lives on the verify-runner side).
