#!/usr/bin/env bash
# loop-beat.sh 테스트 — 네트워크 무접속, 임시 폴더에만 쓴다(#690).
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
SUT="$DIR/loop-beat.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }

# 없던 폴더를 만들고 지금 시각을 ISO8601 한 줄로 적는다 (HOME 기본 경로 = 읽는 쪽과의 계약)
f="$tmp/home/.local/state/bodat/verify-runner.last"
before=$(date -u +%FT%TZ)
HOME="$tmp/home" "$SUT" verify-runner; rc=$?
after=$(date -u +%FT%TZ)
got=$(cat "$f" 2>/dev/null)
if [ "$rc" = 0 ] && [ "$(wc -l < "$f" 2>/dev/null | tr -d ' ')" = 1 ] \
  && printf '%s\n' "$got" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
  && [[ ! "$got" < "$before" ]] && [[ ! "$got" > "$after" ]]; then
  ok
else
  bad "시각 기록 — rc=$rc got=[$got] 기대 $before ~ $after"
fi

# 적지 못해도(상태 폴더 자리에 파일이 있음) exit 0 — 틱을 멈추지 않고 stderr 로만 알린다
mkdir -p "$tmp/broken/.local"
: > "$tmp/broken/.local/state"
err=$(HOME="$tmp/broken" "$SUT" closeout 2>&1 >/dev/null); rc=$?
if [ "$rc" = 0 ] && [ -n "$err" ]; then ok; else bad "쓰기 실패 — rc=$rc err=[$err]"; fi

echo "loop-beat.test: pass=$pass fail=$fail"
[ "$fail" = 0 ]
