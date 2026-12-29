#!/usr/bin/env bash
# agy-worker.sh 테스트 — 가짜 agy 를 PATH 앞에 두고 임시 폴더에만 쓴다(#727).
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
SUT="$DIR/agy-worker.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }

# 가짜 agy: FAKE_STATUS 를 JSON status 로 내고, FAKE_DENY 가 있으면 --log-file 에 거부 줄을 남긴다.
# 받은 인자는 args 파일에 한 줄씩 적는다.
mkdir -p "$tmp/bin" "$tmp/wt" "$tmp/home"
cat >"$tmp/bin/agy" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$FAKE_ARGS"
log=""
while [ "$#" -gt 0 ]; do
  case "$1" in --log-file) log="$2"; shift ;; esac
  shift
done
[ -n "${FAKE_EMPTY:-}" ] && exit 3
[ -n "${FAKE_DENY:-}" ] && echo 'Print mode: soft-denying tool confirmation "Bash" at step 7' >"$log"
printf '{"conversation_id":"c-1","status":"%s","response":"종료 보고","duration_seconds":12.7,"usage":{"total_tokens":345}}\n' "${FAKE_STATUS:-SUCCESS}"
EOF
chmod +x "$tmp/bin/agy"
printf '모델 <MODEL> 로 리뷰\n' >"$tmp/prompt.txt"

run() { PATH="$tmp/bin:$PATH" HOME="$tmp/home" FAKE_ARGS="$tmp/args" "$SUT" o/r 7 "$tmp/wt" "$tmp/prompt.txt"; }

# 인자 부족 → 64
"$SUT" o/r 7 >/dev/null 2>&1; rc=$?
[ "$rc" = 64 ] && ok || bad "인자 부족 — rc=$rc 기대 64"

# 성공 → exit 0, 종료 보고 + 결과 줄, <MODEL> 치환, 허용 규칙 파일 전달
out=$(run 2>/dev/null); rc=$?
if [ "$rc" = 0 ] && printf '%s\n' "$out" | head -1 | grep -qx '종료 보고' \
  && printf '%s\n' "$out" | grep -qE '^agy-result: .* status=SUCCESS tokens=345 sec=12 model=gemini-4-neon-high conversation=c-1$'; then
  ok
else
  bad "성공 — rc=$rc out=[$out]"
fi
grep -qx '모델 gemini-4-neon-high 로 리뷰' "$tmp/args" && ok || bad "<MODEL> 치환 안 됨"
settings=$(grep -A1 -x -- '--settings' "$tmp/args" | tail -1)
jq -e '.permissions.allow | index("command(gh)")' "$settings" >/dev/null 2>&1 && ok || bad "허용 규칙에 gh 없음 — $settings"

# 이어 가기 → --conversation 전달
PATH="$tmp/bin:$PATH" HOME="$tmp/home" FAKE_ARGS="$tmp/args" AGY_RESUME=c-1 "$SUT" o/r 7 "$tmp/wt" "$tmp/prompt.txt" >/dev/null 2>&1
grep -A1 -x -- '--conversation' "$tmp/args" | tail -1 | grep -qx 'c-1' && ok || bad "AGY_RESUME 가 --conversation 으로 안 감"

# 도구 거부 → status 는 SUCCESS 여도 DENIED · exit 1 · stderr 안내
err=$(FAKE_DENY=1 run 2>&1 >"$tmp/out"); rc=$?
if [ "$rc" = 1 ] && grep -q 'status=DENIED' "$tmp/out" && printf '%s' "$err" | grep -q '^agy-denied: '; then
  ok
else
  bad "거부 — rc=$rc out=[$(cat "$tmp/out")] err=[$err]"
fi

# SUCCESS 아닌 status → exit 1
FAKE_STATUS=ERROR run >"$tmp/out" 2>/dev/null; rc=$?
[ "$rc" = 1 ] && grep -q 'status=ERROR' "$tmp/out" && ok || bad "ERROR — rc=$rc"

# 결과 없이 끝남 → agy 종료 코드 그대로
FAKE_EMPTY=1 run >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && ok || bad "결과 없음 — rc=$rc 기대 3"

echo "agy-worker.test: pass=$pass fail=$fail"
[ "$fail" = 0 ]
