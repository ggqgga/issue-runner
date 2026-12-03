#!/usr/bin/env bash
# merge-gate-hook.sh 픽스처 테스트 — 네트워크 무접속(레포 체크아웃을 임시 디렉터리로 흉내낸다).
#
# BoDAT #8623: closeout 머지 직전 관문은 레포가 정한다(`script/merge-gate`). 무는 것:
#   ⑴ 관문이 없는 레포는 통과(0) — 옵트인하지 않은 레포의 머지를 막지 않는다
#   ⑵ 관문 0·1 은 그대로, 1 의 막힘 줄은 stdout 으로 흘려보낸다
#   ⑶ 관문의 그 밖의 종료(조회 실패 2·예외)는 2 로 모은다 — 호출부가 "막힘" 과 "판정 못 함" 을 가른다
#   ⑷ 관문은 그 레포 디렉터리에서 PR 번호 하나로 불린다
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

ROOT="$tmp/projects"
mkdir -p "$ROOT/nogate" "$ROOT/gated/script"
: > "$tmp/repos.conf"

# 관문 스텁 — GATE_RC 로 종료 코드를 정하고, 불린 자리(cwd)와 인자를 남긴다.
cat > "$ROOT/gated/script/merge-gate" <<'STUB'
#!/bin/sh
echo "$(pwd -P) $*" > "$GATE_LOG"
[ "$GATE_RC" = 1 ] && echo "막힘 PR #$1: 건님 판단 대기 — - [ ] [dev] x"
exit "$GATE_RC"
STUB
chmod +x "$ROOT/gated/script/merge-gate"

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
[ "$(cat "$tmp/gate.log")" = "$(cd "$ROOT/gated" && pwd -P) 42" ] && ok || bad "관문은 레포 디렉터리에서 PR 번호로 불린다 ($(cat "$tmp/gate.log"))"

run acme/gated 1
[ "$RC" = 1 ] && [ "$OUT" = "막힘 PR #42: 건님 판단 대기 — - [ ] [dev] x" ] && ok || bad "관문 막힘 → 1 + 막힘 줄 (rc=$RC out=$OUT)"

run acme/gated 2
[ "$RC" = 2 ] && ok || bad "관문 조회 실패 → 2 (rc=$RC)"
run acme/gated 3
[ "$RC" = 2 ] && ok || bad "관문 그 밖의 종료 → 2 (rc=$RC)"

echo "merge-gate-hook.test: pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
