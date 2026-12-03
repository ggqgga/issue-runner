#!/usr/bin/env bash
# usage: merge-gate-hook.sh <owner/repo> <pr#>
# 레포별 머지 관문 훅(BoDAT #8623) — closeout 2단계 머지 직전에 부른다. 대상 레포 체크아웃에
# 실행 가능한 `script/merge-gate` 가 있으면 그것을 `<pr#>` 로 돌리고, 없으면 통과한다(관문은 레포가
# 정한다 — 이 스크립트는 판정하지 않는다). 관문의 stdout(막힌 줄마다 한 줄)은 그대로 흘려보낸다.
#
# 종료 코드: 0 머지 가능(관문 통과 또는 관문 없음) · 1 관문 막힘 · 2 관문 실패(조회 실패·예외 —
# 판정을 못 했으니 머지하지 않는다) · 64 usage.
#
# 왜 레포 체크아웃의 판본인가: 관문 판정 규칙(꼬리표 문법 등)은 그 레포 코드와 함께 바뀐다. 레포가
# 자기 main 판본으로 판정하게 두면 issue-runner 는 레포마다 규칙을 들고 있지 않아도 된다.
#
# 테스트용 env: ISSUE_RUNNER_REPOS_CONF · ISSUE_RUNNER_PROJECTS_ROOT (repo-dir.sh 와 같다)
set -uo pipefail
repo="${1:-}"
pr="${2:-}"
if [ -z "$repo" ] || ! [[ "$pr" =~ ^[0-9]+$ ]]; then
  echo "usage: merge-gate-hook.sh <owner/repo> <pr#>" >&2
  exit 64
fi

here="$(cd "$(dirname "$0")" && pwd)"
dir="$(bash "$here/repo-dir.sh" "$repo")" || { echo "merge-gate-hook: $repo 경로 해석 실패" >&2; exit 2; }
gate="$dir/script/merge-gate"
[ -x "$gate" ] || exit 0

(cd "$dir" && "$gate" "$pr")
rc=$?
case "$rc" in
  0 | 1) exit "$rc" ;;
  *) echo "merge-gate-hook: $repo PR #$pr 관문 실패(exit $rc)" >&2; exit 2 ;;
esac
