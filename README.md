<div align="center">

<img src="assets/banner.svg" alt="issue-runner — autonomous issue to PR loop for Claude Code" width="100%">

<p>
  <strong>English</strong> &nbsp;·&nbsp; <a href="README.ko.md">한국어</a>
</p>

<p>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-yellow.svg"></a>
  <img alt="Platform: macOS · Linux" src="https://img.shields.io/badge/platform-macOS%20%C2%B7%20Linux-blue.svg">
  <img alt="Runs on Claude Code" src="https://img.shields.io/badge/Claude_Code-%2Floop-8957e5.svg">
  <img alt="Requires gh + jq" src="https://img.shields.io/badge/requires-gh%20%C2%B7%20jq-2ea043.svg">
  <img alt="Deploy: deploy-cycle lane" src="https://img.shields.io/badge/deploy-deploy--cycle_lane-d29922.svg">
</p>

<p><strong>An issue&nbsp;→&nbsp;PR factory. The loops own <code>main</code>; the deploy-cycle lane owns the release.</strong><br>
Pair it with <code>/closeout</code> — the dock that verifies and merges.<br>
Two loops, one repo, the deploy gate runs in the deploy-cycle lane.</p>

<p>🇰🇷 <code>agent-ready</code> 이슈를 자동으로 집어 격리 worktree에서 구현하고 PR을 여는 자율 루프 — 머지는 사람 몫.<br>
<strong>전체 한글 문서 → <a href="README.ko.md">README.ko.md</a></strong></p>

</div>

---

issue-runner is a **loop-engineering dispatcher** for [Claude Code](https://claude.com/claude-code). Run it with `/loop`, and every tick it scans your GitHub account for issues you've labeled `agent-ready`, claims one, implements it in an isolated git worktree, and opens a PR — then moves to the next. You curate the issue queue and review the PRs. The loop does everything in between.

> 📊 **See it run —** a [live-run case study](Docs/2026-06-12-live-run-case-study.md) *(written in Korean)*: the first unattended batch on a private Rails repo, with real numbers, timeline, and what broke.

## Contents

- [Why issue-runner?](#why-issue-runner)
- [How it works](#how-it-works)
- [Quick start](#quick-start)
- [Writing loop-ready issues](#writing-loop-ready-issues)
- [The loop family — factory, lane, dock](#the-loop-family--factory-lane-dock)
- [Shipping — main, release & the deploy gate](#shipping--main-release--the-deploy-gate)
- [Guardrails](#guardrails)
- [Installation](#installation) · [Operating it](#operating-it) · [Requirements](#requirements)
- [Prior art](#prior-art) · [License](#license)

## Why issue-runner?

Coding agents can write the code. The bottleneck is everything *around* it — picking the next ready issue, spinning up a clean workspace, keeping the PR green, cleaning up after a merge, and not letting a runaway agent burn your afternoon.

**issue-runner is the loop that does the around-it part.** You do two things — curate the issue queue, and review & merge the PRs. Between those, the dispatcher runs unattended: claim → implement in an isolated worktree → open a PR → repeat.

Two properties make it safe to leave running:

- **It never merges.** That's a hard invariant, not a setting. Merging stays with you — or, if you opt in, with a *separate* loop ([`/closeout`](#the-loop-family--factory-lane-dock)).
- **Every guardrail caps the worst case.** Concurrency limit, per-PR repair circuit breaker, per-issue timebox, open-PR backpressure. Walking away costs you a bounded amount, never your whole repo. See [Guardrails](#guardrails).

The single source of truth is **GitHub itself** — labels, assignees, PR state. There is no local state file to corrupt or sync; every tick reconciles against reality, so you can stop and resume the loop any time.

### An orchestration layer, not a runtime

Make no mistake — issue-runner *does* orchestrate agents: it dispatches workers, manages their lifecycle, and holds the guardrails. In that sense it's harness-like. What it deliberately **isn't** is a standalone runtime: it brings no binary, daemon, or agent engine of its own. It's a thin **skill** (plus deterministic bash) that rides Claude Code's harness and points it at your issue backlog — it composes with the agent you already run instead of replacing it. That choice is the whole personality:

- **Nothing to install or run.** ~15 bash scripts and some markdown, symlinked into `~/.claude/skills`. No runtime, no compile step, no background service — you can read the whole thing in an afternoon and audit exactly what it does to your repos.
- **GitHub is the only state.** No proprietary session files to back up, corrupt, or sync (a small `.loop/lessons.md` cache aside). Because the truth lives in labels and PRs, the loop resumes cleanly after any interruption and is fully inspectable with plain `gh`.
- **It drains a backlog, not a task.** It picks the next ready issue itself and keeps a fleet moving across every opted-in repo, unattended. The goal isn't depth on one problem you're driving — it's throughput over a queue you curate.

If you want a standalone runner that drives one task deeply with its own runtime, reach for one of those. If you want your `agent-ready` backlog to quietly turn into reviewable PRs on top of Claude Code, that's this.

## How it works

A single dispatcher skill (`/issue-runner`) is run on an interval by `/loop`. Each **tick** runs four stages in order:

| Stage | What it does |
|---|---|
| ① **Reconcile** | Sweep every claimed issue — clean up merged/rejected PRs, release dead claims, record lessons |
| ② **Maintain** | Repair open PRs — fix failing CI, resolve review comments, rebase on base conflicts |
| ③ **Dispatch** | For each free slot, claim a new issue → create a worktree → launch a background worker |
| ④ **Report** | One-line summary — `cleaned N · repaired N · new N · waiting N · warn N` |

Before opening its PR a worker nests one fresh-context **pre-reviewer** (`general-purpose`, non-gating, fail-open, one round — see `references/worker-template.md` step 9-b) so obvious spec/correctness misses are caught before the verify lane, which cuts verify-runner bounces. Workers push on every commit, so a worktree is always safe to discard. The only thing the loop won't throw away is a dirty or unpushed worktree — it **preserves and warns** instead, so that's the one case a human looks at.

## Quick start

```bash
# 1. Clone and symlink into Claude Code's skills directory (location is up to you)
git clone https://github.com/ggqgga/issue-runner ~/Projects/refs/issue-runner
mkdir -p ~/.claude/skills
ln -s ~/Projects/refs/issue-runner ~/.claude/skills/issue-runner

# 2. Opt a repo into the loop (creates the label set + enables branch auto-delete)
~/.claude/skills/issue-runner/scripts/setup-labels.sh <owner/repo>
```

3. **Write an issue.** The worker shares none of your planning context — **the issue body is the entire spec.** Give it concrete, checkable acceptance criteria and a `## Test plan` with the commands to run.

4. **Label it and run the loop.** In Claude Code:

   ```bash
   gh issue edit <N> --repo <owner/repo> --add-label agent-ready --add-label P2
   ```
   ```
   /loop 5m /issue-runner
   ```

Every 5 minutes a tick fires: the dispatcher claims the issue, a background worker implements it and opens a PR. You review and merge; the next tick's Reconcile cleans up the worktree and moves on.

> **Tip — natural language works too.** Claude Code routes on skill descriptions, so "run the issue loop" or "put this issue on the loop" reach the same place. Full walkthrough in [Installation](#installation) and [Operating it](#operating-it).

## Writing loop-ready issues

This is the part that decides whether the whole thing works. The worker shares **none** of your planning context — the **issue body is the entire spec**. A vague issue doesn't produce a vague PR; it produces a confident PR that solves the wrong problem. Get the front door right and everything downstream is easy.

So the repo ships a second skill, **[`/loop-issues`](skills/loop-issues/SKILL.md)**, as that front door — a gate that only lets an issue become `agent-ready` once it can actually be built unattended. It has **three modes**, all reachable by natural language:

- **Close out one issue** ("put this on the loop") — take the issue at hand, run it through the checklist, and attach `agent-ready` + a priority **only if it passes**. If it doesn't, you get a list of what's missing instead of a bad dispatch.
- **Create from a plan** ("make a loop issue for this" / "we'll put this on the loop") — when the work isn't an issue yet, it writes the spec into a **new** issue — decomposing *high*-difficulty work into sub-issues serialized with `Blocked by #N`, or attaching a **`## Plan`** (numbered tasks + the files each touches + a per-task verify command) — then closes it out. This plan-to-issue step is how a big idea becomes loop-ready work instead of one giant ambiguous ticket.
- **Triage a backlog** ("analyze which issues can go on the loop") — sweeps your **opted-in** repos (the ones with the label set), skips issues already labeled `agent-ready`/`agent:claimed`/`needs-human`, and classifies the rest as **READY / FIXABLE / UNFIT**, proposing fixes for the fixable ones. Nothing is relabeled until you approve.

The checklist every mode enforces, in short: a **self-contained spec** · **checkbox acceptance criteria** (no "works well") · a **`## Test plan`** with real commands · **dependencies** as `Blocked by #N` lines · a **priority** label · **epic → split, label only leaves** · **repo readiness** (label set present + build/test commands in the repo's `CLAUDE.md`) · **no collision** with another in-flight issue on the same module · and a **difficulty** judgment (high work gets decomposed or a `## Plan` first). Attach `agent-ready` **last**, after all of it — the dispatcher never adds it on its own.

## The loop family — factory, lane, dock

issue-runner is the **factory** — it produces PRs and never merges. Two *opt-in* loops finish the job, each run in its own `/loop` session:

| Loop | Role | Merges? |
|---|---|---|
| [`/issue-runner`](SKILL.md) | issue → implement → **PR** (produce) | **Never** (invariant) |
| [`/verify-runner`](skills/verify-runner/SKILL.md) | slow external checks — E2E `test:system` + codex review, one PR at a time (verify) | Never |
| [`/closeout`](skills/closeout/SKILL.md) | green PR → merge · docs reconcile · deploy-prep · spinoffs (close) | **Exclusively** |

```mermaid
flowchart LR
  A["agent-ready<br/>issue"] --> R["issue-runner<br/><i>produce</i>"]
  R -->|opens PR| V["verify-runner<br/><i>verify</i>"]
  V -->|"verdict ✅"| C["closeout<br/><i>close</i>"]
  C -->|merge to main| G["deploy-pending<br/>issue"]
  G -.->|lane handoff| D["deploy-cycle lane:<br/>verify → promote → ship"]
  V -.->|fails| R
```

They don't collide because ownership is a **label boundary**: when closeout claims a PR it labels it `harvesting`, and issue-runner won't touch a `harvesting` PR. verify-runner similarly owns `flow:verify` PRs. closeout finishes one PR to completion per tick (`MAX_CLOSEOUT = 1`), with pacing set by its `/loop` interval. And the autonomy has a ceiling — the loops merge to `main`, reconcile plan docs, and file follow-up issues on their own, but **closeout never deploys to production** — it files a "deploy-pending" issue and stops there, and the **deploy-cycle lane** picks that issue up and runs verify → promote → ship → close unattended. Details in [`skills/closeout/SKILL.md`](skills/closeout/SKILL.md).

<details>
<summary><b>Why a separate verification lane?</b></summary>

<br>

Verification (headless-Chrome E2E + an external codex CLI) is *slow*. It used to run inline inside the timeboxed worker that issue-runner dispatched — so if the worker died or timed out before finishing, the PR was dropped (and with several workers in flight, dropped several times over). A dedicated loop that **re-picks the work every tick instead of discarding it** makes drops impossible, and running strictly serial (`MAX_VERIFY = 1`) pins the Chrome load to one set at a time so the box doesn't fall over. That's the produce → verify → close split.

</details>

So the three loops never move a label out of step, every label move goes through one place — `scripts/transition.sh`. `transition.sh <transition> <owner/repo> <issue|-> <pr|->` moves the PR and its linked issue in a single call (the transition table at the top of that file is the SSOT), then re-reads the labels and surfaces a mismatch as exit 1 (or exit 2 when gh itself fails). And "what is stuck right now" is printed by `scripts/loop-status.sh` — a pure-read snapshot (zero writes) over labels and PR state that lists, per repo, ten buckets named after **who holds the issue** (#276·#577) — 대기 (waiting) / 반송대기 (redispatch-waiting) / issue-runner / 검증대기 (verify-waiting) / verify-runner / 마감대기 (close-waiting) / closeout / **보류** (held) / needs-human / 배포대기 (deploy-waiting); `X대기` means "not yet picked by that loop", a loop name means that loop holds it now, and the label mapping is `agent-ready` only → `agent-ready`+`verify:반송` → `agent:claimed` → `flow:verify` → `verifying` → `flow:ready` → `harvesting` → `hold:*` → `needs-human`/`hold:conflict`+`full-cycle` → `deploy-wait` (the table in `scripts/loop-status.sh`'s header comment is the SSOT) — plus in-window failures, spinoffs, and promotion backlog, along with invariant warns (unowned PR · duplicate stage labels · mirror mismatch · **stop-label mirror mismatch** · stranded · blocker waiting on a human · **suspected dead worker**). A PR mirrors its issue's rung as **six pairs** (#281·#282 — issue `agent-ready` only ↔ PR `flow:agent-ready`, `agent:claimed` ↔ `flow:claimed`, then `flow:verify`·`verifying`·`flow:ready`·`harvesting` under the same names): the 대기 (waiting) and issue-runner lines draw the linked PR as `#i ← PR #n` just like the verify-waiting line (only when the PR matches the issue's rung), and a disagreement in either direction raises `미러 불일치 — 이슈 flow:verify · PR flow:claimed` (the two worker-rung pairs are compared only when the PR carries one of those labels and the issue is not stopped — the hold transitions deliberately leave them out of step; an issue back in 대기 whose PR still says `flow:claimed` is the **re-claim pending** shape left by a resumed hold or a reclaimed dead worker, so it sits on the waiting line instead of warning). The `무소속 PR` (unowned PR) warn is now limited to open agent PRs with **no stage label at all** — for such label-less PRs (old workers, PRs opened by hand) the handoff grace window (`HANDOFF_GRACE_MIN`, default 90 min) stays as the fallback: inside the window they sit on the issue-runner line as `← PR #n(인계 전)`, outside it they warn with the dead-worker tail. A `flow:claimed` PR sits on the issue-runner line regardless of the window, and when it is outside the window **and** the claim age (latest `agent:claimed` event) is also past it, a separate `워커 사망 의심 #i ← PR #n — agent:claimed 인데 N분 경과` warn is raised (a re-dispatched PR has a recent claim, so it stays quiet). `반송대기` (redispatch-waiting) is also a branch of `대기` (waiting) (#577): it counts only the issues a verification bounce sent back (`verify-redispatch` attaches `verify:반송` to the issue). Without that marker a bounced issue looked exactly like an issue never picked up at all — both are left with `agent-ready` alone. No gate reads the label, so a bounced issue stays a candidate, and `claim-issue.sh` removes it in the very edit that claims it (`handoff-verify` and `release-labels.sh` are the safety nets). `막힘` (blocked) is a branch of `대기` (waiting): an issue that otherwise qualifies as waiting but has an open blocker (a line-anchored `Blocked by #N` in the body ∪ a `blocked-by:<N>` label — `eligible-issues.sh` is the SSOT for that rule) moves down a line carrying the blocker and its bucket, as in `#4986 ← #4985(needs-human)` (it moved out of waiting or redispatch-waiting, so the `열림 N` total is unchanged — not being pickable wins). Blocker state is decided inside the issue/PR lists already fetched, so it costs **zero extra gh calls**, and when the blocker sits in needs-human or deploy-waiting (gates only a human can clear) the sub-issues are grouped under that blocker as one warn line, `블로커 needs-human #4985(bodat) — 하위 #4986 #4930 정체`. `보류` (held) is the machine-stop bucket (#244): an issue carrying a `hold:*` label but **no** `needs-human` — waiting for the ladder resume sweep, for the `hold:policy` re-review, or (a lone `hold:conflict`, #345) for the conflict resume — with its reason in parentheses (`#4772(ladder)`). A lone `hold:conflict` also carries its **resume count / limit** after the reason (`#43(conflict, 0/1)` — the count is the number of `<!-- conflict-resume: N -->` marker comments, the limit is `CONFLICT_RESUME_LIMIT`; the lookup goes through the same path and the same `HOLD_NOTE_MAX` cap as the needs-human question lookup but costs one extra comment lookup per held conflict issue; when it could not count it omits the number and raises a `재개 횟수 미확인` ("resume count unknown") warn, #346). It sits above the stage labels in the priority order (`배포대기 > needs-human > 보류 > stage (later wins) > 막힘 > 대기`; the printed order is the reverse — ladder, then 보류, then needs-human, then 배포대기), because nothing is holding that issue's stage. Without it those issues would fall into `대기` and read as "pickable". The needs-human line (`needs-human`, plus a `hold:conflict` a human took over with `full-cycle`) carries the reason label (`hold:conflict` · `hold:policy` · `hold:ladder`), adds `질문 없음` ("no question") when a `hold:policy`/`hold:conflict` issue — the two reasons that require a one-line question — has no `<!-- hold-note: <reason> -->` comment **for the reason it currently holds** (markers outlive the hold, so a stale `policy` marker no longer counts as the question for a `conflict` hold) (when the lookup itself could not tell, it says so as a `질문 유무 미확인` warn instead of claiming "no question"; the per-repo lookup cap is `HOLD_NOTE_MAX`, default 50), and PRs closed via `closeout-dup` are counted separately as dup-closed. Issues parked with `hold:ladder` or a lone `hold:conflict` are resumed automatically by `scripts/resume-sweep.sh` (issue-runner ① Reconcile) after `RESUME_AFTER_MIN` (`ladder` up to `LADDER_RESUME_LIMIT` times, `conflict` one more worker round — `CONFLICT_RESUME_LIMIT` times, #345; past the limit both escalate to `hold:policy`, and `policy` goes to a human after one loop re-review) — needing a live check is the next step, not a reason to stop; the transports are defined in `references/live-verification-ladder.md`. That is why the dashboard's `보류` (held) is a bucket the loops clear themselves and never the target of the blocker warn (`블로커 needs-human …`). Above the `승격 대기` (promotion backlog) line sits an `에픽` (epics) section (#260) — one line per open `epic`-labeled issue with its leaves' (issues whose body carries a dedicated `Epic #N` line — nothing but that reference on the line) close/total ratio, current bucket distribution, and priority distribution, warning `에픽 leaf 전부 종료` when one or more leaves exist and all are closed while the epic stays open, and `에픽 내 P 혼재` when the open leaves mix two or more priorities. The three loops paste its output at the end of their ④ Report, and you can run it by hand — with no arguments from a loop session cwd (the one holding `.loop/repos`), or `scripts/loop-status.sh --repo owner/repo` otherwise. The three loops call it with `--post <loop> --delta "<one line>"`, which also overwrites the per-repo pinned **loop dashboard** issue (label `loop-dashboard`, first-line marker required) every tick — open that one issue on GitHub to see who holds what and when each loop last ticked.

## Shipping — main, release & the deploy gate

closeout is autonomous up to `main`, and **stops there**. Merging to `main` is *not* shipping. Production tracks a separate pointer branch (conventionally `release`), and only the **deploy-cycle lane** advances it — so `main` moving forward never means "live."

The handoff is an issue. When closeout merges a green PR to `main`, it doesn't deploy — it files a **deploy-pending issue** and stops. That issue *is* the closeout → **deploy-cycle lane** boundary. From there the deploy-cycle lane runs the gate:

1. **Batch** — deploy-pending issues accumulate on `main`, each one a merged-but-unshipped change.
2. **Verify on dev/staging** — the deploy-cycle lane checks the batch against a dev server, exercising the behavior the loops can't fully prove on their own.
3. **Promote** — passing SHAs are promoted to `release` and tagged with a version. A failure halts promotion; production stays on the previous `release`.
4. **Ship** — production (or a worker) pulls `release`, deploys, and smoke-tests.
5. **Close** — deploy-cycle ⑤ closes the shipped deploy-pending issues in a batch. Verification items left after the deploy move into a `테스트` issue for the e2e-test lane.

```mermaid
flowchart TD
  subgraph auto["Autonomous loops (unattended)"]
    A1["agent-ready issue"] --> A2["issue-runner → verify-runner → closeout"]
    A2 --> A3["merge to main"]
    A3 --> A4["file deploy-pending issue · stop at the gate"]
  end
  subgraph lane["deploy-cycle lane (unattended)"]
    H1["batch deploy-pending issues"] --> H2["verify on dev / staging"]
    H2 -->|pass| H3["promote SHA to release + version tag"]
    H3 --> H4["deploy to prod → smoke"]
    H4 --> H5["close the deploy-pending issues"]
    H2 -->|fail| H6["halt · prod stays on previous release"]
  end
  subgraph consumer["Consumers (prod · workers)"]
    C1["pull release only · main merge ≠ live"]
  end
  A4 --> H1
  H3 --> C1
  H6 -.->|fix issue back to the loop| A1
```

So `main` is the integration branch the loops own, `release` is the production pointer only the deploy-cycle lane advances, and version tags mark each promotion. This repo's own skill changes ship through the same gate — a merged PR files a "deploy-pending" issue, and the deploy-cycle lane syncs (`git pull` the symlinked checkout) and verifies before it goes live.

## Guardrails

The loop is designed to run away safely — each limit bounds "the worst a human can lose." Constants live at the top of [`SKILL.md`](SKILL.md).

| Constant | Default | Behavior |
|---|---|---|
| `MAX_AGENTS` | `4` | Concurrent in-flight issues. In-flight = working + repairing + red PRs; a green PR waiting on human review does **not** hold a slot |
| `MAX_OPEN_PRS` | `14` | **Per-repo** open-PR backpressure. When a repo reaches it, new dispatch pauses for that repo only (repairs and other repos continue) and Report raises one backlog warn per repo at the cap (#362) |
| `MAX_REPAIRS_PER_PR` | `3` | Repair cap per PR. Beyond it, the loop stops and labels the issue `needs-human` (circuit breaker) |
| `ISSUE_TIMEBOX_HOURS` | `1` | Past this claim age a worker with no PR is asked for **progress evidence** — exceeding it alone no longer stops anything (#200). Without evidence it is stopped and its worktree discarded; pushed commits survive for re-dispatch |
| `STALL_MIN` | `25` | The "no progress" threshold. Evidence = the branch's latest commit is younger than this, or that head SHA's CI ticket is still alive in the box-wide serial queue. Sized so one `bin/ci` run plus its queue wait is not counted as stalling |
| `MAX_TIMEBOX_GRACE` | `9` | Cap on cumulative reprieves within one claim, so the relaxation cannot become an endless reprieve. The checks run on the 5-min tick, so the real ceiling is ~1h50m (1h timebox + up to a tick to notice + 9 reprieve ticks ≈ 45 min). If the tick interval changes, rescale so the reprieve window stays ≈ 45 min. Counted from append-only issue comment markers, not from any state file |
| `SOFT_TOKEN_BUDGET_PER_ISSUE` | `300k` | Observation only — never interrupts, just flags a promotion recommendation in Report |

And the invariant that isn't a number: **issue-runner never merges.** A `needs-human` issue means a human set the stop by hand. A machine stop carries only a `hold:*` label (#244) — the gate reads the `hold:` **prefix** (#242), so clearing one means removing that label; when a `hold:policy` re-review ended as "kept", the issue also carries `needs-human` and both must come off. That stop is mirrored onto **both the issue and its open linked PR**, so clearing it means clearing it on **both objects**: the same four gates read the PR's labels too, so a copy left on the PR keeps it out of every loop even after the issue is clean. If you only clear the issue, the resume sweep's stop-mirror cleanup (`scripts/resume-sweep.sh`, #265) drops the PR copy on the next tick and `loop-status.sh` reports the gap as a `정지 미러 불일치` warn until it does. That cleanup only runs once the label **event history** proves the issue-side removal came **after** the PR-side attachment — so a transition that edited the PR and then failed before the issue is never mistaken for a human clearing the hold. And a bare `needs-human` a human put on the PR **by hand** (no `hold:*` reason label alongside it) is a shape the machine cannot produce, so the sweep **never** removes it: that is the way to brake one PR right before a merge.

---

<details>
<summary><h3>Installation</h3></summary>

<br>

issue-runner installs at the **user level** (`~/.claude/skills`), not per-project — it's an *account-wide* dispatcher: a loop session can run from any directory and, each tick, sends workers into whichever repos have opted in. Per-repo control is not the install; it's the **opt-in signal** — the label set from `setup-labels.sh`.

```bash
# 1. Clone (location is free)
git clone https://github.com/ggqgga/issue-runner ~/Projects/refs/issue-runner

# 2. Symlink the skills Claude Code should see
mkdir -p ~/.claude/skills
ln -s ~/Projects/refs/issue-runner                     ~/.claude/skills/issue-runner
ln -s ~/Projects/refs/issue-runner/skills/loop-issues  ~/.claude/skills/loop-issues
ln -s ~/Projects/refs/issue-runner/skills/verify-runner ~/.claude/skills/verify-runner  # verification lane (opt-in)
ln -s ~/Projects/refs/issue-runner/skills/closeout     ~/.claude/skills/closeout         # dock / merge loop (opt-in)

# 3. Opt each repo into the loop (= the opt-in signal)
~/.claude/skills/issue-runner/scripts/setup-labels.sh <owner/repo>
```

`setup-labels.sh` also sets `gh repo edit --delete-branch-on-merge` so GitHub auto-removes merged head branches.

**Label convention:**

| Label | Meaning |
|---|---|
| `agent-ready` | The issue is safe to pick up. Attached **last**, after the spec is complete, by a human (or via `/loop-issues`). The dispatcher never adds it on its own |
| `agent:claimed` | The dispatcher owns it. **Do not add/remove by hand** — the loop manages the lifecycle |
| `P0` / `P1` / `P2` | Priority — set **per topic (epic)** and inherited by the leaves (never scored per leaf). `P0` outage/hotfix (the whole loop waits on it) · `P1` promotion-blocking fix (verdict-failure fix issues and `reland` — outside inheritance) · `P2` the default = everything else (a leaf inherits its epic's P verbatim; standalone issues land here too). Missing = the same bin as P2. Order inside one bin is oldest-first (FIFO). **Never attached to the epic itself** — an epic's priority is expressed through its leaves |
| `blocked-by:<N>` / `Blocked by #N` | Dependency. Either the label or a dedicated body line; a blocker that is still OPEN keeps the issue out of dispatch. `<N>` is an **issue** number, and the gate auto-clears when the blocker closes |
| `Epic #N` | Topic link. A **dedicated body line** on each leaf of an epic (same shape as `Blocked by #N` — line-anchored, one per issue, case-insensitive). The dispatcher picks from the epic already under way first within the same P, and closeout closes an epic once all of its leaves are closed. It is not a dependency, so it never blocks dispatch |
| `spinoff` | Provenance mark for an issue filed by closeout step 6. `loop-status.sh`'s spinoff tally counts by this label alone |
| `full-cycle` | **Lane ownership** mark — the artifact (implementation issue, PR, deploy-pending issue) is held by a human-session `full-cycle` cycle. Not a state but "whose lane", and **mutually exclusive** with `agent-ready` (the loop never picks it). Created by `setup-labels.sh` (#245) — on a repo without it, an `--add-label full-cycle` edit fails as a whole |
| `deploy-wait` | A deploy-pending issue created by closeout step 4 / full-cycle §7 — **the deploy-cycle loop's lane** (not a human stop). Also the bucket label `loop-status.sh` uses to separate deploy-waiting from needs-human/held. closeout never attaches `needs-human` to it (#243); **deploy-cycle does** when promotion/deploy/smoke fails (BoDAT #5197 — its hidden HALT file was retired, a human's share is expressed by this one label), so the needs-human bucket wins over deploy-waiting since 2026-09-13 |
| `테스트` | Post-deploy verification issue filed by deploy-cycle ⑤ when a deploy-pending issue still had `- [ ]` items after the deploy (BoDAT #5197): the items are moved verbatim, the deploy-pending issue is closed. Not a human stop — it means **cost** is left (a TEST-worker run, a wall-clock window, a production observation); the user drains it by calling the `e2e-test` skill. No loop picks it. `loop-status.sh` bucket `테스트`, after needs-human and before deploy-waiting. Orthogonal to `needs-human` (both can be attached: hardware **and** a human action). Provisioned by `setup-labels.sh` |
| `hold:conflict` · `hold:policy` · `hold:ladder` | A **machine stop** and its reason — attached **alone** by `transition.sh verify-held|closeout-blocked|runner-held --reason <reason>` (#244: `needs-human` is no longer attached alongside, so the needs-human bucket stops filling with things a human cannot act on). `ladder` and `conflict` are auto-resumed by the resume sweep once the `RESUME_AFTER_MIN` window has passed (no human action needed — `ladder` up to `LADDER_RESUME_LIMIT`, `conflict` once (`CONFLICT_RESUME_LIMIT`, #345) with the closeout hold note inlined as the worker's rebase scope; a `hold:conflict` carrying `full-cycle` was taken over by a human and is never resumed); past the cap both escalate to `policy`, which gets one loop re-review (#155) and only a "kept" verdict attaches `needs-human` (`transition.sh policy-kept`). A `hold:conflict` on a PR with **no open linked issue** (`closeout-blocked - <pr>`, or the references closed after the hold) has no worker to resume, so the sweep's PR axis escalates it to `policy` after the window and the PR-only re-review carries it to a human (#345, #421). So `loop-status.sh` / `eligible-issues.sh` file a lone `hold:conflict` under **held** (machine, resumes itself) — only `needs-human` and a `full-cycle` takeover count as human wait. The dispatch/verify/closeout gates read this **prefix** directly (#242) — when a human clears a hold, remove it **on the issue and on its open PR** (the sweep's stop-mirror cleanup drops a leftover PR copy, #265). `hold:dup` and `hold:hardware` deliberately do not exist — duplicates are closed by `closeout-dup`, and hardware climbs the ladder |
| `dup` | A PR closed without merge by `closeout-dup` (already on main / duplicate). `loop-status.sh` counts it as dup-closed, apart from failures |

Eligibility: `open + agent-ready + ¬agent:claimed + all blockers CLOSED`. Sort: **`P0` → `P1` → `P2`, oldest-first (FIFO) inside one bin** — the epic plays no part in ordering.

**Optional — workflow hooks.** GitHub Actions isn't used. Instead the repo ships a set of Claude Code hooks (in [`hooks/`](hooks/)) that enforce the loop's hygiene — a local CI cache + merge gate, an automatic codex review on every PR, and two guards that keep work on topic branches and traceable to issues. Each is opt-in: symlink it and register it in `~/.claude/settings.json`.

| Hook | Fires on | What it does |
|---|---|---|
| `local-ci.sh` | PostToolUse · `git push` | enqueues `bin/ci` for that HEAD on the **box-wide FIFO** (`scripts/ci-queue.sh`), caches the result, posts a commit status; tells the session which `wait` command to run in the background so it is woken when the verdict lands |
| `ci-gate-before-pr-merge.sh` | PreToolUse · `gh pr merge` | blocks the merge unless the cached CI for that HEAD passed (fail-closed); a missing result is reported as *running / queued Nth / absent*. In repos that deploy-cycle collects (a `deploy-wait` label exists) it also blocks a `(no-issue)` PR that changes any file other than `.md`/`.html` — code needs a deploy-wait issue, or the promotion stalls at that commit (#637) — unless the repo's `script/change-lane --pr` (via `repo-script.sh`) says exactly `docs`/`ops` (#661; a failed lane lookup still blocks). Escape: a dedicated body line `배포 대기: 머지 뒤 발행`; a failed file/label lookup blocks |
| `deploy-wait-after-merge.sh` | PostToolUse · `gh pr merge` | after a merged PR whose body has `배포 대기: 머지 뒤 발행` but no `배포 대기: #N` marker comment, tells the session to run `deploy-wait-issue.sh <repo> <PR> --sha <merge SHA> --title <summary> …` now; if the PR is still OPEN (merge queue — no later PostToolUse will see the merge) it says to run it as soon as the merge lands (#637). Skipped when the repo's `script/change-lane --pr <N>` exits 0 with exactly `docs` or `ops` (#661) |
| `guard-ci-root.sh` | PreToolUse · Bash | while `bin/ci` runs for a worktree, blocks (exit 2) tests (`rails test`, `bin/ci`), HEAD-moving git (commit/reset/checkout/rebase/…) and `git worktree remove` aimed at **that** worktree, and prints the `wait` command — those overlaps clobber the test DB, change HEAD or delete ROOT mid-run (#586). Uses `ci-queue.sh busy <DIR>`; fails open otherwise. Can't stop a test that started before the CI, or a human terminal |
| `codex-review-on-pr-create.sh` | PostToolUse · `gh pr create` | tells Claude to spawn an independent `codex:codex-rescue` diff review in the background |
| `warn-on-main-branch.sh` | PreToolUse · `Write`/`Edit` | non-blocking warning when you edit on `main`/`master` — branch first |
| `require-issue-in-pr.sh` | PreToolUse · `gh pr create` | blocks a PR whose body has no dedicated `Closes/Refs #N` line (bypass with `(no-issue)`) |

**Codex merge gate = the built-in reviewer.** `scripts/codex-review-gate.sh --base <ref> | --commit <sha> | --prompt "<text>"` wraps `codex exec review` (default `gpt-5.6-sol`, medium) and maps its findings to a verdict — `[P0]`/`[P1]` → BLOCKER (exit 1), `[P2]` → WARN, `[P3+]` → NIT, none → CLEAN; no verdict (codex missing, model error, timeout) → exit 2 so callers fail closed. The verdict input is **structural, not the model's prose** (#375): ⑴ one or more rendered findings (`- [P<n>]`) → the verdict above, regardless of anything else the model wrote; ⑵ zero findings and a line that is exactly `REVIEW_STATUS: no-basis` → exit 2, no verdict (an optional hint the helper appends to `--prompt` calls asks the model to write that line instead of inventing findings when it could not read the range); ⑶ zero findings otherwise → CLEAN only if the `--json` event stream (`<out>/events.jsonl`) shows at least one **successful** `command_execution` whose command contains `git ` or the `--cd` path — a "no problems" that never read the diff is exit 2, not CLEAN. The earlier mandatory last-line contract (`REVIEW_STATUS: reviewed`, #207/#283/#279) was dropped: with production-sized prompts the model never emitted it (0/8 real calls) while the gate threw away the verdicts it did emit. Keep `model` in `~/.codex/config.toml` set to a model your sign-in can use (`codex debug models`); 0.153+ defaults to Astra when unset.

**Real-call smoke (optional, outside `bin/ci`).** `scripts/manual/codex-review-gate-smoke.sh` calls the gate once for real against a throwaway repo whose diff is sure to draw a finding, and asserts the verdict is not `NONE`. The stubbed grid in `scripts/tests/` cannot see this class of bug — a stub renders findings and event records on demand, so whether the real CLI *does* render them is a fact outside the stub. Needs network and a codex sign-in, so it stays out of the CI gate; run it by hand after touching the gate's verdict logic or prompt contract, after a codex CLI upgrade, or whenever plan-conformance verdicts start coming only from the fallback. Exit 0 = pass, 1 = regression, 2 = cannot run (no codex), 3 = undecided (no findings rendered — not proof of innocence, run it again).

> **Codex 0.153+ via Homebrew cask:** the cask bundles `codex-code-mode-host` but links only `codex` into `/opt/homebrew/bin`. Without the host on `PATH`, every tool call in `codex exec review` waits ~45 s on a "code-mode host" negotiation timeout (a 100-line review took 7 min). Link it once: `ln -sf /opt/homebrew/Caskroom/codex/<ver>/bin/codex-code-mode-host /opt/homebrew/bin/`. Do not disable `features.code_mode_host` — review mode then has no execution tool and returns a blind CLEAN (the gate detects that wording and fails closed).

**One `bin/ci` at a time, machine-wide.** Every entry point — the push hook, the loop's `run-local-ci.sh`, and a session calling it directly — goes through `scripts/ci-queue.sh`, a ticket lock with no daemon: tickets live in `~/.claude/.local-ci/.queue/`, the front live ticket — `P0` first, then oldest — that manages `mkdir .running` runs, dead PIDs are reaped by whoever passes by. A ticket is `P0` when the caller passes `--p0`, or when the branch's open PR, an issue that PR closes, or the open issue numbered in the branch name carries the `P0` label; if that lookup fails or is slow the ticket is a normal one. The running `bin/ci` is never interrupted. Two worktrees (or two sessions) pushing back-to-back no longer race the same test database or saturate the box; the second one simply waits its turn. A job whose repo HEAD has moved by the time it reaches the front is dropped (exit 2) — the newer push holds its own ticket. A job whose ROOT disappears **while** `bin/ci` runs (worktree removed) records no verdict: the log ends with `인프라: ROOT 소실`, the commit status is `error`, and `run` exits 3 — a cached fail would be handed to every re-run of that SHA. Browser tests (`test:system`) stand in the same line through `exec` (#694); an `exec` called from inside a job that already holds the turn runs at once.

```bash
scripts/ci-queue.sh run <ROOT> <SHA> [--slug <slug>] [--repo owner/repo] [--p0]   # enqueue + run (blocks; 0 pass · 1 fail · 2 dropped · 3 no ROOT · 4 run timeout)
scripts/ci-queue.sh status [<SHA>]                                          # running / queued N / none
scripts/ci-queue.sh wait <SHA> [--timeout <sec>]                            # block until the verdict — run it with run_in_background so the session is woken
scripts/ci-queue.sh forget <SHA>                                            # drop a cached verdict (flake / infra failure) so the next run re-executes
scripts/ci-queue.sh busy <DIR>                                              # 0 + SHA if DIR is inside the ROOT of the running bin/ci, else 1 (guard-ci-root.sh)
scripts/ci-queue.sh exec [--root <DIR>] [--p0] -- <cmd…>                    # run another heavy command (browser tests) in the same line; returns its exit code, caches nothing (3 no ROOT · 4 run timeout)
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

The hooks are run by the Claude Code harness, so they fire only on the matching action **inside a session**. The two PR-create hooks and the codex review are no-ops without the `codex` plugin / a real PR, so it's safe to enable them all.

**`repos.conf` — path mapping and per-repo flags (only if needed).** Scripts look for a repo's checkout at `$HOME/Projects/<repo-name>` (override with `ISSUE_RUNNER_PROJECTS_ROOT`), cloning there if absent. If a checkout already lives elsewhere, map it in `repos.conf` (in this repo's root; gitignored — it's machine-specific):

```
# <owner/repo> <absolute-path> [flag ...]   — one per line
acme/webapp ~/Work/clients/acme-webapp
acme/other  -                          link-secrets   # `-` = keep the default path
```

**`link-secrets` — off by default.** Worktrees are checked out fresh, so gitignored credential files (`.env`, `config/master.key`) are not present in them. Symlinking them from the main checkout lets a worker run credential-dependent tests (`foreman run`, decrypting Rails credentials) exactly as you would — but it also puts **live secrets** in an unattended worker's workspace, and the issue body *is* the worker's prompt, so a prompt injection has something to steal. It is therefore opt-in per repo, and `repos.conf` is machine-local and gitignored, so that decision stays in your hands.

Without the flag, `make-worktree.sh` prints a `secrets: … 미링크` note on stderr and reaps any symlink a previous run left behind. Credential-dependent tests in that repo will not run — a worker should report them as **skipped**, not failed, and say so in the PR body.

</details>

<details>
<summary><h3>Operating it</h3></summary>

<br>

**Run it in its own session.** Keep planning (writing issues) and the loop in separate terminals — the planning session makes issues, the loop session consumes them.

```
claude -n issue-runner     # /loop 5m  /issue-runner
claude -n verify-runner    # /loop 60m /verify-runner
claude -n closeout         # /loop 60m /closeout
```

Add whatever permission settings your unattended sessions need — a session waiting at a prompt stops the loop. BoDAT's `stage-loop` is started the same way from its own repo. The session names are fixed: each loop wakes the next one with a one-line message, so the 60-minute interval is only the fallback. Contract: [`references/loop-conventions.md`](references/loop-conventions.md) §11.

**Scoping to specific repos.** By default the loop targets your whole account. To run per-project loops without one session stealing another's issues, drop a `.loop/repos` allowlist in the session's working directory (one `owner/repo` per line). No file = whole account.

**Reading the Report line** — `cleaned 1 · repaired 0 · new 2 · waiting 3 · warn 0`:

| Field | Meaning |
|---|---|
| cleaned | merged/rejected PRs tidied up (worktree removed, claim released, lessons recorded) |
| repaired | repair workers dispatched to open PRs (CI fix, review comments, rebase) |
| new | freshly claimed issues that got a worker |
| waiting | eligible but no free slot — deferred to a later tick |
| warn | needs a human look — the reason is printed inline |

**Intervening while it runs:**

- **Something to say about a PR?** Leave a review comment — the next Maintain dispatches a repair worker. Merging is always yours.
- **Rejecting?** Close the PR unmerged — Reconcile strips `agent-ready` too, so the loop won't re-open the same work. To retry, improve the spec and re-add the label.
- **Never touch `agent:claimed` by hand** — the loop owns that lifecycle.

**lessons — the loop's self-improvement.** When a PR merges or is rejected, the dispatcher extracts the objective failure facts (via codex) into the target repo's `.loop/lessons.md` (gitignored, 20-line cap) and injects them into later workers, so the same mistake isn't repeated. Promoting a lesson into CLAUDE.md is a human call.

**Troubleshooting:**

| Symptom | Check |
|---|---|
| Issue not picked up | Run `scripts/eligible-issues.sh` — is `agent-ready` on, `agent:claimed` off, all blockers CLOSED? GitHub's search index can lag a few minutes |
| Worker died, no PR | Next Reconcile recovers it — pushed commits get picked up as a repair; none → claim released for re-dispatch |
| Worktree won't delete | Dirty or unpushed → reconcile **preserves and warns**. Inspect, then `git worktree remove` yourself |
| Worker only gets "no prior lessons" | Check `.loop/lessons.md` under `scripts/repo-dir.sh <owner/repo>` — it's gitignored/local, so a machine move needs it copied over |

</details>

## Requirements

**Required:** [`gh`](https://cli.github.com/) (authenticated — `gh auth status`) · [`jq`](https://jqlang.github.io/jq/) · bash 3.2+ (stock macOS bash is fine — scripts are 3.2-compatible) · Claude Code with `/loop` and background subagents.

**Optional:** the `codex` plugin — its `codex:codex-rescue` subagent powers verify-runner's correctness review, closeout's plan-conformance check, and the dispatcher's lessons extraction; without it they fall back to a `general-purpose` reviewer, so the loop still runs · [codegraph](https://github.com/colbymchenry/codegraph) (pre-indexed code graph — workers query it instead of grepping; falls back to grep/Read when absent) · the bundled [local-ci hook set](#installation) · `shellcheck` (this repo's own `bin/ci` runs it when installed).

## Prior art

Loops, not prompts — the discourse this design grew out of:

- [Keep Claude working toward a goal](https://code.claude.com/docs/en/goal) — Claude Code's official `/loop` pattern; the Reconcile → Dispatch → Report tick starts here.
- Boris Cherny ("write loops, not prompts") and Peter Steinberger (the maintainer pattern — humans curate the queue and judge merges): [Claude Code Creator: "Write Loops, Not Prompts" (YouTube)](https://www.youtube.com/watch?v=EH2MMQTaPEA) · [r/myclaw discussion](https://www.reddit.com/r/myclaw/comments/1u047p8/so_is_loop_engineering_the_next_ai_dev_buzzword/).
- [`bin/ci` convention](https://guides.rubyonrails.org/8_1_release_notes.html) — Rails 8.1's executable CI, generalized here to be language-agnostic.

## License

[MIT](LICENSE)
