#!/usr/bin/env bash
# usage: agy-worker.sh <owner/repo> <issue-number> <worktree-path> <prompt-file>
#
# agy 레인 구현 워커를 한 번 실행한다(계획: Plans/agy-worker-lane.md).
# 디스패처가 Bash run_in_background 로 부른다 — 그래야 TaskList·TaskOutput·TaskStop·완료 알림이
# Agent 워커와 똑같이 동작한다. 프롬프트는 references/worker-template-agy.md 덧씌움 + worker-template.md 본문.
#
# stdout: agy 의 response(워커 종료 보고) 다음에 한 줄
#   `agy-result: <json 경로> status=<s> tokens=<n> sec=<n> model=<m> conversation=<id>`.
# exit: agy JSON status 가 SUCCESS 이고 도구 거부가 없으면 0, 아니면 1(거부는 status=DENIED),
#       실행 자체가 실패하면 agy 의 종료 코드.
#
# 환경변수: AGY_MODEL(기본 gemini-4-neon-high) · AGY_PRINT_TIMEOUT(기본 4h)
#           AGY_RESUME(대화 ID — 끊긴 워커를 같은 대화로 이어 간다. 이때 프롬프트 파일은 이어 갈 지시다)
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: agy-worker.sh <owner/repo> <issue-number> <worktree-path> <prompt-file>" >&2
  exit 64
fi
repo="$1"; num="$2"; wt="$3"; prompt_file="$4"
model="${AGY_MODEL:-gemini-4-neon-high}"
print_timeout="${AGY_PRINT_TIMEOUT:-4h}"

[ -d "$wt" ] || { echo "agy-worker: worktree 없음: $wt" >&2; exit 66; }
[ -s "$prompt_file" ] || { echo "agy-worker: 프롬프트 파일 없음·비어 있음: $prompt_file" >&2; exit 66; }

out_dir="$HOME/.cache/issue-runner/agy"
mkdir -p "$out_dir"
# 같은 초에 두 번 불려도(이어 가기 등) 앞 실행의 로그를 읽지 않게 PID 를 붙인다.
stamp="$(date +%Y%m%d-%H%M%S)-$$"
base="$out_dir/${repo//\//-}-${num}-${stamp}"
json="$base.json"
log="$base.stderr.log"
agy_log="$base.agy.log"
settings="$base.settings.json"
: >"$agy_log"

# 덧씌움 규칙 D 의 <MODEL> 을 워커와 같은 모델로 채운다.
prompt="$(sed "s/<MODEL>/$model/g" "$prompt_file")"

# 이 실행에만 적용하는 허용 규칙(전역 settings.json 은 건드리지 않는다).
# 무인 모드는 승인을 못 받은 도구를 거부하고 그 자리에서 실행을 끝내는데, JSON status 는 SUCCESS 로
# 남는다(2026-12-29 시험 운행: PR 을 연 직후 `gh pr comment` 거부로 10·11단계가 빠졌다).
skills_re="^$(printf '%s' "$HOME/.claude/skills/issue-runner/scripts/" | sed 's/[.]/\\./g').*"
jq -n --arg re "regex:$skills_re" '{permissions: {allow: [
  "command(cd)", "command(git)", "command(gh)", "command(jq)", "command(timeout)", "command(agy)",
  "command(bin/rails)", "command(bin/rubocop)", "command(bundle)", "command(npm)", "command(uv)",
  ("command(" + $re + ")")
]}}' >"$settings"

resume_args=()
[ -n "${AGY_RESUME:-}" ] && resume_args=(--conversation "$AGY_RESUME")

set +e
(cd "$wt" && agy -p "$prompt" \
  ${resume_args[@]+"${resume_args[@]}"} \
  --mode auto \
  --model "$model" \
  --output-format json \
  --print-timeout "$print_timeout" \
  --add-dir "$HOME/.claude/skills/issue-runner" \
  --settings "$settings" \
  --log-file "$agy_log" \
  >"$json" 2>"$log")
rc=$?
set -e

if [ ! -s "$json" ]; then
  echo "agy-worker: agy 가 결과 없이 끝남(exit $rc) — stderr: $log" >&2
  tail -n 20 "$log" >&2 || true
  exit "$(( rc == 0 ? 1 : rc ))"
fi

status="$(jq -r '.status // "UNKNOWN"' "$json")"
tokens="$(jq -r '.usage.total_tokens // "?"' "$json")"
sec="$(jq -r '(.duration_seconds // 0) | floor' "$json")"
denied="$(grep -c 'soft-denying' "$agy_log" 2>/dev/null || true)"
[ "${denied:-0}" -gt 0 ] && status="DENIED"
jq -r '.response // ""' "$json"
echo "agy-result: $json status=$status tokens=$tokens sec=$sec model=$model conversation=$(jq -r '.conversation_id // "?"' "$json")"
if [ "$status" = "DENIED" ]; then
  echo "agy-denied: $(grep 'soft-denying' "$agy_log" | tail -n 1) — 이어 가려면 AGY_RESUME=<conversation> 로 다시 부른다" >&2
fi

[ "$status" = "SUCCESS" ] || exit 1
