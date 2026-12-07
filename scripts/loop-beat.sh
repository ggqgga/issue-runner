#!/usr/bin/env bash
# usage: loop-beat.sh <issue-runner|verify-runner|closeout>
#
# 루프가 살아 있다는 시각을 ~/.local/state/bodat/<스킬 이름>.last 에 ISO8601(UTC) 한 줄로 적는다(#690).
# 읽는 쪽은 BodaT 의 정지 감시(ggqgga/BodaT#8914) — 3시간 넘게 낡으면 Slack 으로 알린다.
# 루프 자신은 이 파일을 읽지 않는다(상태의 진실 원천은 여전히 GitHub).
# 적기에 실패해도 틱을 막지 않는다 — stderr 한 줄 + exit 0.
set -uo pipefail

case "${1:-}" in
  issue-runner|verify-runner|closeout) ;;
  *) echo "loop-beat: 모르는 루프 이름 '${1:-}' — 기록 안 함" >&2; exit 0 ;;
esac

dir="$HOME/.local/state/bodat"
tmp="$dir/.$1.last.$$"
# 임시 파일 → mv: 감시가 쓰는 도중의 빈 파일을 읽지 않게 한다
if ! { mkdir -p "$dir" && date -u +%FT%TZ > "$tmp" && mv -f "$tmp" "$dir/$1.last"; }; then
  rm -f "$tmp" 2>/dev/null
  echo "loop-beat: $dir/$1.last 기록 실패 — 틱은 계속한다" >&2
fi
exit 0
