#!/usr/bin/env bash
# merge-gate-hook.sh 픽스처 테스트 — 네트워크 무접속(origin 을 로컬 bare 레포로 흉내낸다).
#
# BoDAT #8623: closeout 머지 직전 관문은 레포가 정한다(`script/merge-gate`). 무는 것:
#   ⑴ origin 기본 브랜치에 관문이 없는 레포는 통과(0) — 옵트인하지 않은 레포의 머지를 막지 않는다
#   ⑵ 관문 0·1 은 그대로, 1 의 막힘 줄은 stdout 으로 흘려보낸다
#   ⑶ 관문의 그 밖의 종료는 2 로 모은다 — 호출부가 "막힘" 과 "판정 못 함" 을 가른다
#   ⑷ 관문은 origin 기본 브랜치 판본에서 PR 번호 하나로 불린다 — 로컬 체크아웃이 낡아 관문 파일이 없어도 새지 않는다(PR #654 리뷰)
#   ⑷' 기본 브랜치는 원격이 지금 알리는 HEAD — 이름이 바뀌어 로컬 origin/HEAD 가 옛 브랜치를 가리켜도 새지 않는다(Codex 2차)
#   ⑸ 판정을 못 하면 0 이 아니라 2 — 체크아웃 없음 · 관문 실행 권한 없음
#
# bats 미도입 레포라 다른 scripts/tests/*.test.sh 와 같은 순수 bash assert 관행을 따른다.
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
SUT="$DIR/merge-gate-hook.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
ROOT="$tmp/projects"
mkdir -p "$ROOT"
: > "$tmp/repos.conf"

# mkrepo <name> — origin(bare) + 클론. 첫 커밋은 관문 없음.
mkrepo() {
  git init -q --bare -b main "$tmp/$1.git"
  git clone -q "$tmp/$1.git" "$ROOT/$1" 2>/dev/null
  git -C "$ROOT/$1" commit -q --allow-empty -m init
  git -C "$ROOT/$1" push -q origin HEAD:main
  git -C "$ROOT/$1" remote set-head origin main
}
mkrepo nogate
mkrepo gated
# 관문 스텁 — GATE_RC 로 종료 코드를 정하고, 불린 자리의 HEAD 와 인자를 남긴다.
mkdir -p "$ROOT/gated/script"
cat > "$ROOT/gated/script/merge-gate" <<'STUB'
#!/bin/sh
echo "$(git rev-parse HEAD) $*" > "$GATE_LOG"
[ "$GATE_RC" = 1 ] && echo "막힘 PR #$1: 건님 판단 대기 — - [ ] [dev] x"
exit "$GATE_RC"
STUB
chmod +x "$ROOT/gated/script/merge-gate"
git -C "$ROOT/gated" add -A && git -C "$ROOT/gated" commit -q -m gate && git -C "$ROOT/gated" push -q origin HEAD:main
MAIN=$(git -C "$ROOT/gated" rev-parse HEAD)
git -C "$ROOT/gated" checkout -q --detach HEAD~1      # 낡은 체크아웃 — 작업 트리에 관문 파일 없음

run() {  # run <repo> <rc> — OUT/RC 를 채운다
  OUT=$(GATE_RC="$2" GATE_LOG="$tmp/gate.log" ISSUE_RUNNER_REPOS_CONF="$tmp/repos.conf" \
    ISSUE_RUNNER_PROJECTS_ROOT="$ROOT" bash "$SUT" "$1" 42 2>/dev/null)
  RC=$?
}

echo "── 관문 없음·통과·막힘·실패 ─────────────────────────────"
run acme/nogate 0
[ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "관문 없는 레포 → 0 (rc=$RC out=$OUT)"

run acme/gated 0
[ "$RC" = 0 ] && ok || bad "관문 통과 → 0 (rc=$RC)"
[ "$(cat "$tmp/gate.log" 2>/dev/null)" = "$MAIN 42" ] && ok || bad "낡은 체크아웃이어도 관문은 origin main 판본에서 PR 번호로 불린다 ($(cat "$tmp/gate.log" 2>/dev/null))"

run acme/gated 1
[ "$RC" = 1 ] && [ "$OUT" = "막힘 PR #42: 건님 판단 대기 — - [ ] [dev] x" ] && ok || bad "관문 막힘 → 1 + 막힘 줄 (rc=$RC out=$OUT)"

run acme/gated 3
[ "$RC" = 2 ] && ok || bad "관문 그 밖의 종료 → 2 (rc=$RC)"

# 기본 브랜치 이름 변경 — 원격 HEAD 는 trunk(관문 있음)인데 로컬 origin/HEAD 는 옛 main(관문 없음)을 가리킨 채다
mkrepo renamed
git -C "$ROOT/renamed" checkout -q -b trunk
mkdir -p "$ROOT/renamed/script" && git -C "$ROOT/gated" show "$MAIN:script/merge-gate" > "$ROOT/renamed/script/merge-gate"
chmod +x "$ROOT/renamed/script/merge-gate"
git -C "$ROOT/renamed" add -A && git -C "$ROOT/renamed" commit -q -m gate && git -C "$ROOT/renamed" push -q origin trunk
git -C "$tmp/renamed.git" symbolic-ref HEAD refs/heads/trunk
run acme/renamed 1
[ "$RC" = 1 ] && ok || bad "기본 브랜치가 바뀌면 로컬 origin/HEAD 가 아니라 원격 HEAD 의 관문을 돌린다 (rc=$RC)"

echo "── repo-script.sh — 변경 레인(BoDAT #8659)이 같은 길을 쓴다 ─────────"
# 레인 판정은 stdout 한 단어와 임의 인자를 그대로 받아야 하고, 스크립트가 없는 레포는 빈 출력 0(호출부가 code 로 읽음)이다.
OUT=$(GATE_RC=1 GATE_LOG="$tmp/gate.log" ISSUE_RUNNER_REPOS_CONF="$tmp/repos.conf" ISSUE_RUNNER_PROJECTS_ROOT="$ROOT" \
  bash "$DIR/repo-script.sh" acme/gated script/merge-gate --pr 7 2>/dev/null); RC=$?
[ "$RC" = 1 ] && [ "$OUT" = "막힘 PR #--pr: 건님 판단 대기 — - [ ] [dev] x" ] && [ "$(cut -d' ' -f2- "$tmp/gate.log")" = "--pr 7" ] \
  && ok || bad "repo-script 는 인자·stdout·종료 코드를 그대로 넘긴다 (rc=$RC out=$OUT)"
OUT=$(ISSUE_RUNNER_REPOS_CONF="$tmp/repos.conf" ISSUE_RUNNER_PROJECTS_ROOT="$ROOT" \
  bash "$DIR/repo-script.sh" acme/nogate script/change-lane --pr 7 2>/dev/null); RC=$?
[ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "스크립트 없는 레포 → 빈 출력 0 (rc=$RC out=$OUT)"

echo "── 판정 불가는 2 ─────────────────────────────────────────"
run acme/missing 0
[ "$RC" = 2 ] && ok || bad "체크아웃 없음 → 2 (rc=$RC)"

git -C "$ROOT/gated" checkout -q main 2>/dev/null || git -C "$ROOT/gated" checkout -q -B main "$MAIN"
git -C "$ROOT/gated" update-index --chmod=-x script/merge-gate
git -C "$ROOT/gated" commit -q -m noexec && git -C "$ROOT/gated" push -q origin HEAD:main
run acme/gated 0
[ "$RC" = 2 ] && ok || bad "origin main 의 관문에 실행 권한 없음 → 2 (rc=$RC)"

[ -z "$(git -C "$ROOT/gated" worktree list --porcelain | grep -c '^worktree' | grep -v '^1$')" ] && ok || bad "임시 워크트리를 남기지 않는다"

echo "merge-gate-hook.test: pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
