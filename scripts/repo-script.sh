#!/usr/bin/env bash
# usage: repo-script.sh <owner/repo> <script 경로> [인자…]
# 대상 레포의 **origin 기본 브랜치** 판본의 스크립트를 임시 워크트리에서 돌린다(merge-gate-hook.sh 에서 떼어 냄 — BoDAT #8659).
# 레포가 정한 판정(머지 관문 `script/merge-gate` · 변경 레인 `script/change-lane`)을 issue-runner 가 규칙 없이 빌려 쓰는 한 자리다.
# 스크립트의 stdout·stderr 는 그대로 흘려보낸다.
#
# 종료 코드: 스크립트의 종료 코드 그대로 · 그 레포 기본 브랜치에 스크립트가 없으면 아무것도 출력하지 않고 0(옵트인 안 한 레포 —
# 머지 관문은 통과로, 변경 레인은 빈 출력 = code 로 읽는다. 별도 코드를 두면 스크립트 자신의 종료 코드와 겹쳐 막힘이 통과로 샌다) ·
# 125 실행 전 실패(체크아웃 없음·fetch 실패·기본 브랜치 조회 실패·실행 권한 없음·워크트리 생성 실패) · 64 usage.
#
# 왜 작업 트리가 아니라 origin 기본 브랜치인가: 로컬 체크아웃은 낡았거나 다른 브랜치일 수 있다(BoDAT 메인 체크아웃은
# detached HEAD 로 며칠 뒤처진 채 있곤 한다). 작업 트리에 스크립트가 없다는 이유로 "없음" 을 내면, 옵트인한 레포의
# 판정이 아무 신호 없이 빠진다(PR #654 리뷰 실측). 그래서 fetch 한 기본 브랜치를 임시 워크트리로 꺼내 그 안에서 돌린다 —
# 스크립트가 같은 판본의 lib 를 읽을 수 있고, 체크아웃 상태를 건드리지 않는다.
#
# 테스트용 env: ISSUE_RUNNER_REPOS_CONF · ISSUE_RUNNER_PROJECTS_ROOT (repo-dir.sh 와 같다)
set -uo pipefail
repo="${1:-}"
script="${2:-}"
if [ -z "$repo" ] || [ -z "$script" ]; then
  echo "usage: repo-script.sh <owner/repo> <script 경로> [인자…]" >&2
  exit 64
fi
shift 2
fail() { echo "repo-script: $repo $script — $1" >&2; exit 125; }

here="$(cd "$(dirname "$0")" && pwd)"
dir="$(bash "$here/repo-dir.sh" "$repo")" || fail "경로 해석 실패"
[ -d "$dir" ] || fail "체크아웃 없음($dir)"   # repo-dir.sh 는 없는 경로도 찍고 0 으로 끝난다
git -C "$dir" fetch -q origin 2>/dev/null || fail "git fetch origin 실패"
# 기본 브랜치는 원격이 지금 알리는 HEAD 로 정한다 — 로컬 refs/remotes/origin/HEAD 는 fetch 가 갱신하지 않아, 기본 브랜치 이름이
# 바뀌면 옛 브랜치를 가리킨 채 남는다(옛 브랜치에 스크립트가 없으면 옵트인 레포가 "없음" 으로 샌다 — PR #654 Codex 2차).
head=$(git -C "$dir" ls-remote --symref origin HEAD 2>/dev/null | sed -n 's|^ref: refs/heads/\(.*\)	HEAD$|\1|p')
[ -n "$head" ] || fail "origin 기본 브랜치 조회 실패"
ref="origin/$head"
git -C "$dir" rev-parse -q --verify "$ref^{commit}" >/dev/null || fail "$ref 없음"

entry=$(git -C "$dir" ls-tree "$ref" "$script") || fail "git ls-tree $ref 실패"
[ -n "$entry" ] || exit 0                                 # 그 스크립트를 두지 않은 레포
[ "${entry%% *}" = 100755 ] || fail "$ref:$script 실행 권한 없음(${entry%% *})"

tmp=$(mktemp -d) || fail "mktemp 실패"
trap 'git -C "$dir" worktree remove --force "$tmp/wt" >/dev/null 2>&1; rm -rf "$tmp"' EXIT
git -C "$dir" worktree add -q --detach "$tmp/wt" "$ref" >/dev/null 2>&1 || fail "$ref 임시 워크트리 생성 실패"

(cd "$tmp/wt" && "./$script" "$@")
