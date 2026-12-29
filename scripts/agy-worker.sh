#!/usr/bin/env bash
# usage: agy-worker.sh <owner/repo> <issue-number> <worktree-path> <prompt-file>
#
# agy 레인 구현 워커를 실행한다(계획: Plans/agy-worker-lane.md · #727).
# 디스패처가 Bash run_in_background 로 부른다 — 그래야 TaskList·TaskOutput·TaskStop·완료 알림이
# Agent 워커와 똑같이 동작한다. <prompt-file> 은 placeholder 를 채운 worker-template.md 본문(+ 인라인 지시)이고,
# 이 스크립트가 references/worker-template-agy.md 의 덧씌움 블록을 꺼내 앞에 붙인다.
#
# 끊기면 한 번 이어 간다: 무인 모드는 승인 못 받은 도구를 거부하고 그 자리에서 실행을 끝내는데 JSON status 는
# SUCCESS 로 남는다(2026-12-29 시험 운행: PR 을 연 직후 `gh pr comment` 거부로 10·11단계가 빠졌다). 그래서
# agy 로그에 거부 줄이 있거나 응답에 종료 보고가 없으면 같은 대화(--conversation)로 한 번 더 부른다.
#
# stdout: 마지막 실행의 response(워커 종료 보고) 다음에 한 줄
#   `agy-result: <json 경로> status=<s> tokens=<n> sec=<n> model=<m> conversation=<id> resumed=<0|1>`
#   status 는 agy 의 status, 다만 마지막 실행에 거부가 있으면 DENIED · 종료 보고가 없으면 NO_REPORT.
#   tokens 는 대화 누적값이다(이어 간 실행의 usage 가 대화 전체를 센다 — 시험 운행 275,091 → 290,199).
# exit: status=SUCCESS 면 0, 아니면 1. agy 가 결과 JSON 없이 끝나면 agy 의 종료 코드(0이었으면 1).
#
# 환경변수: AGY_MODEL(기본 gemini-4-neon-high) · AGY_PRINT_TIMEOUT(기본 4h)
#           AGY_RESUME(대화 ID — 사람이 끊긴 워커를 손으로 이어 갈 때. 이때 프롬프트 파일은 이어 갈 지시이고
#           덧씌움 블록을 붙이지 않는다)
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: agy-worker.sh <owner/repo> <issue-number> <worktree-path> <prompt-file>" >&2
  exit 64
fi
repo="$1"; num="$2"; wt="$3"; prompt_file="$4"
model="${AGY_MODEL:-gemini-4-neon-high}"
print_timeout="${AGY_PRINT_TIMEOUT:-4h}"
skill_dir="$(cd "$(dirname "$0")/.." && pwd)"

[ -d "$wt" ] || { echo "agy-worker: worktree 없음: $wt" >&2; exit 66; }
[ -s "$prompt_file" ] || { echo "agy-worker: 프롬프트 파일 없음·비어 있음: $prompt_file" >&2; exit 66; }

out_dir="$HOME/.cache/issue-runner/agy"
mkdir -p "$out_dir"
# 같은 초에 두 번 불려도 앞 실행의 로그를 읽지 않게 PID 를 붙인다.
base="$out_dir/${repo//\//-}-${num}-$(date +%Y%m%d-%H%M%S)-$$"
settings="$base.settings.json"

# 이 실행에만 적용하는 허용 규칙(전역 settings.json 은 건드리지 않는다).
skills_re="^$(printf '%s' "$skill_dir/scripts/" | sed 's/[.]/\\./g').*"
jq -n --arg re "regex:$skills_re" '{permissions: {allow: [
  "command(cd)", "command(git)", "command(gh)", "command(jq)", "command(timeout)", "command(agy)",
  "command(bin/rails)", "command(bin/rubocop)", "command(bundle)", "command(npm)", "command(uv)",
  ("command(" + $re + ")")
]}}' >"$settings"

if [ -n "${AGY_RESUME:-}" ]; then
  prompt="$(cat "$prompt_file")"
else
  # 덧씌움 블록 = 첫 코드블록(펜스 줄 사이). <WT_PATH>·<MODEL> 을 채운다.
  overlay="$(awk '/^```/{n++; next} n==1' "$skill_dir/references/worker-template-agy.md")"
  overlay="${overlay//<WT_PATH>/$wt}"
  overlay="${overlay//<MODEL>/$model}"
  prompt="$overlay

$(cat "$prompt_file")"
fi

# run_agy <회차> <프롬프트> [대화 ID] — 결과는 $base-<회차>.json / .agy.log / .stderr.log
run_agy() {
  local conv_args=()
  [ -n "${3:-}" ] && conv_args=(--conversation "$3")
  (cd "$wt" && agy -p "$2" \
    ${conv_args[@]+"${conv_args[@]}"} \
    --mode auto \
    --model "$model" \
    --output-format json \
    --print-timeout "$print_timeout" \
    --add-dir "$skill_dir" \
    --settings "$settings" \
    --log-file "$base-$1.agy.log" \
    >"$base-$1.json" 2>"$base-$1.stderr.log")
}

# judge <회차> — status·tokens·sec·conv·deny 를 채운다. 거부·보고 없음 판정은 agy 가 SUCCESS 로 끝났을 때만 덮는다
# (ERROR 등 agy 자신의 실패는 그 값 그대로 남긴다).
judge() {
  local json="$base-$1.json" fields
  deny=""
  if ! fields="$(jq -r '[.status // "UNKNOWN", (.usage.total_tokens // "?"),
      ((.duration_seconds // 0) | floor), .conversation_id // ""] | @tsv' "$json" 2>/dev/null)"; then
    status="BAD_JSON"; tokens="?"; sec=0; conv=""
    return 0
  fi
  IFS=$'\t' read -r status tokens sec conv <<<"$fields"
  [ "$status" = "SUCCESS" ] || return 0
  deny="$(grep 'soft-denying' "$base-$1.agy.log" 2>/dev/null | tail -n 1 || true)"
  if [ -n "$deny" ]; then
    status="DENIED"
  # 종료 보고(worker-template 11c 의 `사전 리뷰:` 줄 · `BLOCKED:` 줄 · `— no-op`)가 없으면 중간에 턴을 끝낸 것이다.
  elif ! jq -r '.response // ""' "$json" | grep -qE '^[[:space:]]*(BLOCKED:|사전 리뷰:)|— no-op'; then
    status="NO_REPORT"
  fi
}

attempt=1
set +e
run_agy "$attempt" "$prompt" "${AGY_RESUME:-}"
rc=$?
set -e
if [ ! -s "$base-$attempt.json" ]; then
  echo "agy-worker: agy 가 결과 없이 끝남(exit $rc) — stderr: $base-$attempt.stderr.log" >&2
  tail -n 20 "$base-$attempt.stderr.log" >&2 || true
  exit "$(( rc == 0 ? 1 : rc ))"
fi
judge "$attempt"

resumed=0
if [ -z "${AGY_RESUME:-}" ] && { [ "$status" = "DENIED" ] || [ "$status" = "NO_REPORT" ]; } && [ -n "$conv" ]; then
  echo "agy-worker: $status — 같은 대화로 한 번 이어 간다${deny:+ ($deny)}" >&2
  resumed=1
  attempt=2
  set +e
  run_agy "$attempt" "직전 실행이 도구 거부로 끊겼거나 종료 보고 없이 끝났다. 거부된 명령이 있으면 다시 실행하고, 아직 하지 않은 단계부터 종료 보고까지 이어 가라." "$conv"
  set -e
  if [ -s "$base-$attempt.json" ]; then
    judge "$attempt"
  else
    echo "agy-worker: 이어 간 실행이 결과 없이 끝남 — 첫 실행 결과로 보고한다. stderr: $base-$attempt.stderr.log" >&2
    attempt=1
  fi
fi

jq -r '.response // ""' "$base-$attempt.json" 2>/dev/null || true   # BAD_JSON 이어도 결과 줄은 낸다
echo "agy-result: $base-$attempt.json status=$status tokens=$tokens sec=$sec model=$model conversation=${conv:-?} resumed=$resumed"
[ -n "$deny" ] && echo "agy-denied: $deny" >&2

[ "$status" = "SUCCESS" ] || exit 1
