#!/usr/bin/env bash
# usage: merge-gate-hook.sh <owner/repo> <pr#>
# 레포별 머지 관문 훅(BoDAT #8623) — closeout 2단계·verify-runner 3-e 가 머지(✅) 직전에 부른다. 대상 레포의
# **origin 기본 브랜치**에 실행 가능한 `script/merge-gate` 가 있으면 그 판본을 `<pr#>` 로 돌리고, 없으면 통과한다
# (관문은 레포가 정한다 — 이 스크립트는 판정하지 않는다). 관문의 stdout(막힌 줄마다 한 줄)은 그대로 흘려보낸다.
#
# 종료 코드: 0 머지 가능(관문 통과 또는 관문 없음) · 1 관문 막힘 · 2 판정 불가(체크아웃 없음·fetch 실패·관문 실행 불가·
# 기본 브랜치·관문 조회 실패·예외 — 판정을 못 했으니 머지하지 않는다) · 64 usage.
#
# 왜 작업 트리가 아니라 origin 기본 브랜치인가: 로컬 체크아웃은 낡았거나 다른 브랜치일 수 있다(BoDAT 메인 체크아웃은
# detached HEAD 로 며칠 뒤처진 채 있곤 한다). 작업 트리에 관문 파일이 없다는 이유로 0 을 내면, 관문에 옵트인한 레포의
# 머지가 아무 신호 없이 통과한다(PR #654 리뷰 실측). 그래서 fetch 한 기본 브랜치를 임시 워크트리로 꺼내 그 안에서 돌린다 —
# 관문이 같은 판본의 lib 를 읽을 수 있고, 체크아웃 상태를 건드리지 않는다. 관문 판정 규칙(꼬리표 문법 등)은 그 레포 코드와
# 함께 바뀌므로 issue-runner 는 레포마다 규칙을 들고 있지 않아도 된다.
#
# 테스트용 env: ISSUE_RUNNER_REPOS_CONF · ISSUE_RUNNER_PROJECTS_ROOT (repo-dir.sh 와 같다)
set -uo pipefail
repo="${1:-}"
pr="${2:-}"
if [ -z "$repo" ] || ! [[ "$pr" =~ ^[0-9]+$ ]]; then
  echo "usage: merge-gate-hook.sh <owner/repo> <pr#>" >&2
  exit 64
fi
fail() { echo "merge-gate-hook: $repo PR #$pr — $1" >&2; exit 2; }

here="$(cd "$(dirname "$0")" && pwd)"
dir="$(bash "$here/repo-dir.sh" "$repo")" || fail "경로 해석 실패"
[ -d "$dir" ] || fail "체크아웃 없음($dir)"   # repo-dir.sh 는 없는 경로도 찍고 0 으로 끝난다
git -C "$dir" fetch -q origin 2>/dev/null || fail "git fetch origin 실패"
# 기본 브랜치는 원격이 지금 알리는 HEAD 로 정한다 — 로컬 refs/remotes/origin/HEAD 는 fetch 가 갱신하지 않아, 기본 브랜치 이름이
# 바뀌면 옛 브랜치를 가리킨 채 남는다(옛 브랜치에 관문이 없으면 옵트인 레포가 0 으로 샌다 — PR #654 Codex 2차).
head=$(git -C "$dir" ls-remote --symref origin HEAD 2>/dev/null | sed -n 's|^ref: refs/heads/\(.*\)	HEAD$|\1|p')
[ -n "$head" ] || fail "origin 기본 브랜치 조회 실패"
ref="origin/$head"
git -C "$dir" rev-parse -q --verify "$ref^{commit}" >/dev/null || fail "$ref 없음"

entry=$(git -C "$dir" ls-tree "$ref" script/merge-gate) || fail "git ls-tree $ref 실패"
[ -n "$entry" ] || exit 0                                 # 관문을 두지 않은 레포
[ "${entry%% *}" = 100755 ] || fail "$ref:script/merge-gate 실행 권한 없음(${entry%% *})"

tmp=$(mktemp -d) || fail "mktemp 실패"
trap 'git -C "$dir" worktree remove --force "$tmp/wt" >/dev/null 2>&1; rm -rf "$tmp"' EXIT
git -C "$dir" worktree add -q --detach "$tmp/wt" "$ref" >/dev/null 2>&1 || fail "$ref 임시 워크트리 생성 실패"

(cd "$tmp/wt" && ./script/merge-gate "$pr")
rc=$?
case "$rc" in
  0 | 1) exit "$rc" ;;
  *) fail "관문 실패(exit $rc)" ;;
esac
