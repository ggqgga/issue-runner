#!/usr/bin/env bash
# dev-lines-gate.sh 픽스처 테스트 — gh 는 스텁(네트워크 무접속).
#
# #693: BodaT PR 은 `[dev]` 줄이 전부 이 PR 출처의 통과 꼬리표를 받아야 머지한다. 무는 것:
#   ⑴ 모두 통과면 0 — `[dev]` 아닌 줄(`(dev 불가: …)` 로 넘긴 줄)·HTML 주석 속 예시는 세지 않는다
#   ⑵ 미판정(꼬리표 없음·`[x]` 만·다른 PR 출처·형식 오류)이면 3, 실패가 하나라도 있으면 1
#   ⑶ 연결 이슈에만 있는 줄도 본다
#   ⑷ 조회 실패는 2 · BodaT 밖 레포는 조회 없이 0
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
SUT="$DIR/dev-lines-gate.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }

mkdir "$tmp/stub"
cat > "$tmp/stub/gh" <<'STUB'
#!/bin/sh
echo "$*" >> "$T/calls"
case "$*" in
  *"${GH_FAIL:-@none@}"*) echo "HTTP 502" >&2; exit 1 ;;
  "pr view 42 "*)    jq -n --rawfile b "$T/pr.md" '{body:$b}' ;;
  "issue view 41 "*) jq -n --rawfile b "$T/issue.md" '{body:$b}' ;;
  *) echo "unexpected gh call: $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$tmp/stub/gh"

OKTAG='{판정 통과 · PR#42 0123abcd · 12-07 10:00}'
: > "$tmp/issue.md"

gate() {  # gate <기대 rc> <이름> [repo] [issue] — PR 본문은 stdin
  cat > "$tmp/pr.md"
  : > "$tmp/calls"
  OUT=$(T="$tmp" GH_FAIL="${GH_FAIL:-@none@}" PATH="$tmp/stub:$PATH" bash "$SUT" "${3:-ggqgga/BodaT}" 42 "${4:-41}" 2>"$tmp/err")
  RC=$?
  [ "$RC" = "$1" ] && ok || bad "$2 → $1 (rc=$RC out=[$OUT] err=[$(cat "$tmp/err")])"
}

gate 0 "모두 통과" <<MD
- [x] \`bin/ci\`
- [x] [dev] 화면 저장 — [m2 dev] 값 3 $OKTAG
- [ ] [칸 ③] [dev] 복합 표식 {판정 실패 · PR#42 0000aaa · 12-06 10:00} $OKTAG
- [ ] [기계] 운영 줄 수 (dev 불가: 운영 DB)
<!-- 예시
- [ ] [dev] 주석 속 줄
-->
MD

gate 3 "꼬리표 없는 줄은 미판정" <<MD
- [x] [dev] 통과한 줄 $OKTAG
- [ ] [dev] 워커 회차
MD
[ "$OUT" = "미판정: - [ ] [dev] 워커 회차" ] && ok || bad "막은 줄만 출력한다: [$OUT]"

gate 3 "[x] 만 있고 꼬리표 없음" <<< '- [x] [dev] 손으로 체크'
gate 3 "다른 PR 출처의 통과" <<< '- [x] [dev] 줄 {판정 통과 · PR#7 0123abcd · 12-07 10:00}'
gate 3 "마지막 조각이 형식 오류" <<< "- [x] [dev] 줄 $OKTAG {판정 통과 · PR#42}"
gate 3 "코드 span 속 예시는 꼬리표가 아니다" <<< "- [ ] [dev] 줄 \`$OKTAG\`"

gate 1 "실패가 미판정보다 먼저" <<'MD'
- [ ] [dev] 안 밟은 줄
- [ ] [dev] 깨진 줄 {판정 실패 · PR#42 0123abcd · 12-07 10:00}
MD

printf -- '- [ ] [dev] 이슈에만 있는 줄\r\n' > "$tmp/issue.md"
gate 3 "연결 이슈 줄" <<< "- [x] [dev] 줄 $OKTAG"
gate 0 "연결 이슈 없음(-)" ggqgga/BodaT - <<< "- [x] [dev] 줄 $OKTAG"
gate 0 "BodaT 밖 레포" acme/other <<< '- [ ] [dev] 줄'
[ -s "$tmp/calls" ] && bad "BodaT 밖 레포에서 gh 를 불렀다" || ok
: > "$tmp/issue.md"

for f in "pr view" "issue view"; do
  GH_FAIL="$f" gate 2 "조회 실패($f)" <<< "- [x] [dev] 줄 $OKTAG"
done
T="$tmp" PATH="$tmp/stub:$PATH" bash "$SUT" ggqgga/BodaT x >/dev/null 2>&1
[ $? = 64 ] && ok || bad "PR 번호가 숫자가 아니면 64"

echo "dev-lines-gate.test: pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
