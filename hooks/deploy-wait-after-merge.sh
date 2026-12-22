#!/usr/bin/env bash
# deploy-wait-after-merge.sh — `gh pr merge` 직후(PostToolUse) 배포 대기 이슈 발행 요구 (#637).
#
# ci-gate-before-pr-merge.sh 는 코드 변경 + `(no-issue)` PR 의 머지를 거부하지만, 본문에 전용 줄
# `배포 대기: 머지 뒤 발행` 이 있으면 통과시킨다. 그 약속이 지켜지게 하는 쪽이 이 훅이다:
# 머지된(state MERGED) PR 본문에 그 줄이 있고 PR 에 `배포 대기: #<번호>` 마커 코멘트
# (deploy-wait-issue.sh ⑸ 가 남긴다)가 아직 없으면, additionalContext 로 발행 명령을 요구한다.
# 배포 대기 이슈가 없으면 deploy-cycle 승격이 그 커밋에서 멈춘다(BoDAT #7662).
#
# PostToolUse 는 막지 못한다 — 출력은 세션에 덧붙이는 안내뿐이다. 아직 OPEN 이면(merge queue 가
# `--auto` 없이도 PR 을 줄 세운다) 나중에 머지를 볼 PostToolUse 가 없으므로, 지금 "머지가 끝나면
# 발행하라" 고 같은 명령을 남긴다(리마인더 소실 방지). CLOSED(미머지 종료)는 조용히 끝낸다.
# PostToolUse(Bash, if: gh pr merge*). macOS bash 3.2 대상.
set -u
input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)

printf '%s' "$cmd" \
  | grep -qE '(^|[[:space:];|&])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)' \
  || exit 0

ctx() { printf '%s' "$1" | jq -Rs '{ hookSpecificOutput: { hookEventName: "PostToolUse", additionalContext: . } }'; }

# 대상·레포·명령 안 cd 해석은 scripts/lib/merge-target.sh 한 자리 — ci-gate-before-pr-merge.sh 와 같은 읽기(#718:
# 각자 복사한 해석이 갈라져 -R 줄임형·cd 를 놓치고 세션 폴더 레포의 같은 번호를 읽었다). 이 훅은 명령이 끝난
# **뒤**에 돌아 입력 cwd 가 cd 전인지 뒤인지 모른다 — anchor=1 로 첫 cd 가 상대 경로면 해석 불가로 본다.
# scripts/ 위치는 아래 변경 레인 판정과 같은 순서(ISSUE_RUNNER_SCRIPTS → 훅의 ../scripts → 설치 경로).
src="$0"
while [ -L "$src" ]; do
  d=$(cd "$(dirname "$src")" && pwd); src=$(readlink "$src")
  case "$src" in /*) ;; *) src="$d/$src" ;; esac
done
mt_lib=""
for cand in "${ISSUE_RUNNER_SCRIPTS:-}" "$(cd "$(dirname "$src")/.." && pwd)/scripts" "$HOME/.claude/skills/issue-runner/scripts"; do
  [ -n "$cand" ] && [ -f "$cand/lib/merge-target.sh" ] && { mt_lib="$cand/lib/merge-target.sh"; break; }
done
unsure="본문에 \`배포 대기: 머지 뒤 발행\` 줄이 있었다면 deploy-wait-issue.sh 로 배포 대기 이슈를 지금 발행하라 — 없으면 deploy-cycle 승격이 그 커밋에서 멈춘다."
if [ -z "$mt_lib" ]; then
  ctx "머지한 PR 의 레포를 판정하지 못했다(scripts/lib/merge-target.sh 없음 — issue-runner 설치 확인). $unsure"
  exit 0
fi
# shellcheck source=scripts/lib/merge-target.sh
. "$mt_lib"
base=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
[ -z "$base" ] && base=$(pwd)
if ! merge_target_parse "$cmd" "$base" 1; then
  ctx "머지한 PR 의 레포를 확정하지 못했다(${MT_ERR%%$'\n'*}). $unsure"
  exit 0
fi
flag_repo=$MT_REPO target=$MT_TARGET
if [ -n "$MT_DIR" ] && ! cd "$MT_DIR"; then
  ctx "머지한 PR 의 레포를 확정하지 못했다(cd 도착 폴더 $MT_DIR 로 옮기지 못함). $unsure"
  exit 0
fi
set -- pr view
[ -n "$target" ] && set -- "$@" "$target"
[ -n "$flag_repo" ] && set -- "$@" --repo "$flag_repo"
if ! pr=$(gh "$@" --json number,state,url,mergeCommit,body,comments 2>/dev/null) || [ -z "$pr" ]; then
  ctx "머지한 PR(${target:-현재 브랜치}${flag_repo:+ · $flag_repo})을 다시 읽지 못했다(gh pr view 실패). $unsure"
  exit 0
fi

state=$(printf '%s' "$pr" | jq -r '.state // empty')
case "$state" in MERGED|OPEN) ;; *) exit 0 ;; esac
printf '%s' "$pr" | jq -r '.body // empty' | tr -d '\r' \
  | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -qxF '배포 대기: 머지 뒤 발행' || exit 0
# 이미 발행됐으면(마커 코멘트 실재) 조용히 끝낸다. 번호까지 요구해 인용된 문구와 가른다.
printf '%s' "$pr" | jq -r '.comments[].body // empty' | tr -d '\r' \
  | grep -qE '^배포 대기: #[0-9]+' && exit 0

num=$(printf '%s' "$pr" | jq -r '.number // empty')
sha=$(printf '%s' "$pr" | jq -r '.mergeCommit.oid // empty')
repo=${flag_repo:-$(printf '%s' "$pr" | jq -r '.url // empty' \
  | sed -n -E 's#^https://[^/]+/([^/]+/[^/]+)/pull/[0-9]+.*#\1#p')}

# 레포의 변경 레인(#661)이 docs·ops 면 배포 대기 이슈가 필요 없다 — closeout 4단계·ci-gate 와 같은 판정
# (repo-script.sh → script/change-lane). 판정 실패·빈 출력·code 는 아래처럼 발행을 요구한다.
# scripts/ 위치는 ci-gate-before-pr-merge.sh 의 find_script 와 같은 순서(ISSUE_RUNNER_SCRIPTS → 훅의 ../scripts → 설치 경로) —
# 한쪽을 고치면 다른 쪽도 같이 고칠 것(두 훅이 다른 repo-script.sh 를 집지 않게).
if [ -n "$repo" ] && [ -n "$num" ]; then
  for cand in "${ISSUE_RUNNER_SCRIPTS:-}" "$(cd "$(dirname "$src")/.." && pwd)/scripts" "$HOME/.claude/skills/issue-runner/scripts"; do
    [ -n "$cand" ] && [ -x "$cand/repo-script.sh" ] || continue
    lane=$("$cand/repo-script.sh" "$repo" script/change-lane --pr "$num" 2>/dev/null) \
      && { [ "$lane" = docs ] || [ "$lane" = ops ]; } && exit 0
    break
  done
fi

issue_cmd="~/.claude/skills/issue-runner/scripts/deploy-wait-issue.sh ${repo:-<owner/repo>} $num --sha ${sha:-<머지 SHA>} --title <한 줄 요약> --summary-file <변경요약 파일> --items-file <항목 파일|없음>"
if [ "$state" = OPEN ]; then
  ctx "PR #$num 은 \`배포 대기: 머지 뒤 발행\` 통로인데 아직 MERGED 가 아니다(merge queue 대기 또는 머지 실패). 이 훅은 나중의 머지를 보지 못한다 — 머지가 끝나는 것을 확인(\`gh pr view $num${repo:+ --repo $repo} --json state,mergeCommit\`)한 뒤 바로 발행하라. 없으면 deploy-cycle 승격이 그 커밋에서 멈춘다:
  $issue_cmd
(\`<머지 SHA>\` 는 머지 뒤 mergeCommit.oid. 항목 형태·표식 규칙은 deploy-wait-issue.sh 머리 주석.)"
  exit 0
fi
ctx "PR #$num 은 \`배포 대기: 머지 뒤 발행\` 으로 머지됐는데 배포 대기 이슈 마커(\`배포 대기: #N\`)가 아직 없다. 지금 발행하라 — 없으면 deploy-cycle 승격이 이 커밋에서 멈추고 뒤 커밋까지 묶인다:
  $issue_cmd
(항목 형태·표식 규칙은 deploy-wait-issue.sh 머리 주석. 발행이 PR 에 마커를 남긴다.)"
exit 0
