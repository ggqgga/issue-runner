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

# 가짜 agy — 부를 때마다 회차 n 을 올리고 인자를 args-<n> 에 한 줄씩 적는다.
#   FAKE_DENY=<회차 목록>     그 회차에 --log-file 로 거부 줄을 남긴다 (예 "1" · "1 2")
#   FAKE_NOREPORT=<회차 목록> 그 회차의 response 에 종료 보고가 없다
#   FAKE_EMPTY=<회차 목록>   그 회차는 결과 없이 FAKE_EMPTY_RC(기본 3)로 끝난다
#   FAKE_STATUS · FAKE_RESP(응답 본문) · FAKE_NOCONV(대화 ID 없음) · FAKE_BADJSON(깨진 JSON)
mkdir -p "$tmp/bin" "$tmp/wt" "$tmp/home"
cat >"$tmp/bin/agy" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$FAKE_DIR/n" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$FAKE_DIR/n"
printf '%s\n' "$@" >"$FAKE_DIR/args-$n"
log=""
while [ "$#" -gt 0 ]; do
  case "$1" in --log-file) log="$2"; shift ;; esac
  shift
done
case " ${FAKE_EMPTY:-} " in *" $n "*) exit "${FAKE_EMPTY_RC:-3}" ;; esac
[ -n "${FAKE_BADJSON:-}" ] && { echo '{"status":"SUCC'; exit 0; }
case " ${FAKE_DENY:-} " in *" $n "*) echo 'Print mode: soft-denying tool confirmation "Bash" at step 7' >"$log" ;; esac
resp="${FAKE_RESP:-PR #9
사전 리뷰: 통과}"
case " ${FAKE_NOREPORT:-} " in *" $n "*) resp="CI 를 기다립니다" ;; esac
conv="c-1"; [ -n "${FAKE_NOCONV:-}" ] && conv=""
jq -cn --arg c "$conv" --arg s "${FAKE_STATUS:-SUCCESS}" --arg r "$resp" --argjson t "$((n * 100))" \
  '{conversation_id: $c, status: $s, response: $r, duration_seconds: 12.7, usage: {total_tokens: $t}}'

EOF
chmod +x "$tmp/bin/agy"
printf '본문 템플릿\n' >"$tmp/prompt.txt"

# run — 회차 카운터를 비우고 SUT 를 부른다. stdout → $tmp/out, stderr → $tmp/err, RC
run() {
  rm -f "$tmp"/n "$tmp"/args-*
  RC=0
  PATH="$tmp/bin:$PATH" HOME="$tmp/home" FAKE_DIR="$tmp" "$SUT" o/r 7 "$tmp/wt" "$tmp/prompt.txt" \
    >"$tmp/out" 2>"$tmp/err" || RC=$?
}
calls() { cat "$tmp/n" 2>/dev/null || echo 0; }
arg_after() { grep -A1 -x -- "$2" "$tmp/args-$1" | tail -1; }

# 인자 부족 → 64
"$SUT" o/r 7 >/dev/null 2>&1; rc=$?
[ "$rc" = 64 ] && ok || bad "인자 부족 — rc=$rc 기대 64"

# 성공 → exit 0 · 한 번만 부름 · 종료 보고 + 결과 줄
run
if [ "$RC" = 0 ] && [ "$(calls)" = 1 ] && head -1 "$tmp/out" | grep -qx 'PR #9' \
  && grep -qE '^agy-result: .* status=SUCCESS tokens=100 sec=12 model=gemini-4-neon-high conversation=c-1 resumed=0$' "$tmp/out"; then
  ok
else
  bad "성공 — rc=$RC calls=$(calls) out=[$(cat "$tmp/out")]"
fi
# 덧씌움 블록(첫 코드블록)을 본문 앞에 붙이고 자리표시를 모두 채운다 · 허용 규칙 파일을 넘긴다
wt_line=$(grep -nF "$tmp/wt" "$tmp/args-1" | head -1 | cut -d: -f1)
body_line=$(grep -nx '본문 템플릿' "$tmp/args-1" | cut -d: -f1)
{ [ -n "$wt_line" ] && [ -n "$body_line" ] && [ "$wt_line" -lt "$body_line" ] \
  && grep -qF 'gemini-4-neon-high' "$tmp/args-1" && ! grep -qE '<WT_PATH>|<MODEL>|^```' "$tmp/args-1"; } \
  && ok || bad "프롬프트 조립 — wt_line=$wt_line body_line=$body_line"
jq -e '.permissions.allow | index("command(gh)") and any(.[]; startswith("command(regex:^") and endswith("/scripts/.*)"))' \
  "$(arg_after 1 --settings)" >/dev/null 2>&1 && ok || bad "허용 규칙에 gh·스크립트 경로 없음"

# 첫 회 거부 → 같은 대화로 한 번 이어 가 성공
FAKE_DENY=1 run
if [ "$RC" = 0 ] && [ "$(calls)" = 2 ] && [ "$(arg_after 2 --conversation)" = c-1 ] \
  && grep -qE 'status=SUCCESS tokens=200 .* resumed=1$' "$tmp/out"; then
  ok
else
  bad "거부 뒤 이어 가기 — rc=$RC calls=$(calls) out=[$(cat "$tmp/out")]"
fi

# 첫 회 종료 보고 없음 → 이어 가기
FAKE_NOREPORT=1 run
{ [ "$RC" = 0 ] && [ "$(calls)" = 2 ] && grep -q 'resumed=1$' "$tmp/out"; } && ok \
  || bad "종료 보고 없음 뒤 이어 가기 — rc=$RC calls=$(calls)"

# 이어 간 뒤에도 거부 → DENIED · exit 1 · 세 번째는 없다 · stderr 안내
FAKE_DENY="1 2" run
if [ "$RC" = 1 ] && [ "$(calls)" = 2 ] && grep -q 'status=DENIED .* resumed=1$' "$tmp/out" \
  && grep -q '^agy-denied: ' "$tmp/err"; then
  ok
else
  bad "두 번 거부 — rc=$RC calls=$(calls) out=[$(cat "$tmp/out")]"
fi

# 이어 간 뒤에도 종료 보고 없음 → NO_REPORT · exit 1
FAKE_NOREPORT="1 2" run
{ [ "$RC" = 1 ] && grep -q 'status=NO_REPORT' "$tmp/out"; } && ok || bad "두 번 보고 없음 — rc=$RC"

# SUCCESS 아닌 status → 이어 가지 않고 exit 1
FAKE_STATUS=ERROR run
{ [ "$RC" = 1 ] && [ "$(calls)" = 1 ] && grep -q 'status=ERROR' "$tmp/out"; } && ok || bad "ERROR — rc=$RC calls=$(calls)"

# 종료 보고는 BLOCKED·no-op 줄도 된다 — 본문 중간의 낱말은 아니다
FAKE_RESP='BLOCKED: 계획-현실 불일치' run
{ [ "$RC" = 0 ] && [ "$(calls)" = 1 ]; } && ok || bad "BLOCKED 보고 — rc=$RC calls=$(calls)"
FAKE_RESP='이미 머지됨 — no-op' run
{ [ "$RC" = 0 ] && [ "$(calls)" = 1 ]; } && ok || bad "no-op 보고 — rc=$RC calls=$(calls)"
FAKE_NOREPORT="1 2" FAKE_RESP='이 변경은 no-op 이 아니다. 사전 리뷰: 를 곧 돌린다' run
{ [ "$RC" = 1 ] && grep -q 'status=NO_REPORT' "$tmp/out"; } && ok || bad "느슨한 보고 판정 — rc=$RC"

# 결과 없이 끝남 → agy 종료 코드 그대로, 0 이었으면 1
FAKE_EMPTY=1 run
[ "$RC" = 3 ] && ok || bad "결과 없음 — rc=$RC 기대 3"
FAKE_EMPTY=1 FAKE_EMPTY_RC=0 run
[ "$RC" = 1 ] && ok || bad "결과 없음(agy 0) — rc=$RC 기대 1"

# 이어 간 실행이 결과 없이 끝남 → 첫 실행 결과로 보고
FAKE_DENY=1 FAKE_EMPTY=2 run
{ [ "$RC" = 1 ] && [ "$(calls)" = 2 ] && head -1 "$tmp/out" | grep -qx 'PR #9' \
  && grep -q 'status=DENIED .* resumed=1$' "$tmp/out"; } && ok || bad "이어 간 실행 결과 없음 — rc=$RC out=[$(cat "$tmp/out")]"

# 대화 ID 가 없으면 이어 가지 않는다
FAKE_DENY=1 FAKE_NOCONV=1 run
{ [ "$RC" = 1 ] && [ "$(calls)" = 1 ] && grep -q 'conversation=? resumed=0$' "$tmp/out"; } && ok || bad "대화 ID 없음 — rc=$RC calls=$(calls)"

# 깨진 JSON → 결과 줄은 나간다(BAD_JSON) · exit 1
FAKE_BADJSON=1 run
{ [ "$RC" = 1 ] && grep -q '^agy-result: .* status=BAD_JSON ' "$tmp/out"; } && ok || bad "깨진 JSON — rc=$RC out=[$(cat "$tmp/out")]"

# 손으로 이어 가기(AGY_RESUME) → --conversation · 덧씌움 없음 · 자동 이어 가기 없음
rm -f "$tmp"/n "$tmp"/args-*
RC=0
PATH="$tmp/bin:$PATH" HOME="$tmp/home" FAKE_DIR="$tmp" FAKE_NOREPORT=1 AGY_RESUME=c-9 \
  "$SUT" o/r 7 "$tmp/wt" "$tmp/prompt.txt" >"$tmp/out" 2>/dev/null || RC=$?
{ [ "$RC" = 1 ] && grep -q 'status=NO_REPORT' "$tmp/out" && [ "$(calls)" = 1 ] && [ "$(arg_after 1 --conversation)" = c-9 ] && [ "$(arg_after 1 -p)" = '본문 템플릿' ]; } \
  && ok || bad "AGY_RESUME — calls=$(calls)"

echo "agy-worker.test: pass=$pass fail=$fail"
[ "$fail" = 0 ]
