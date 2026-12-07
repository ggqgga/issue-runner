#!/usr/bin/env bash
# usage: dev-lines-gate.sh <owner/repo> <pr#> <issue#|->
# BodaT 의 `[dev]` 줄 머지 관문(#693) — verify-runner 3-e(✅ 직전)와 closeout 2단계(머지 직전)가 부른다.
# PR·연결 이슈 본문의 `[dev]` 체크박스 줄이 전부 **이 PR 에서 받은** 통과 꼬리표
# `{판정 통과 · PR#<pr> <sha> · MM-DD HH:MM}` 를 줄의 마지막 꼬리표로 달고 있어야 통과한다(`[x]` 만으로는 안 된다 —
# 배포 대기 이슈로 옮긴 뒤 BodaT `script/promote-target` 이 보는 것이 이 꼬리표다). HTML 주석과 백틱 속 예시는 뺀다.
#
# 예외 하나(스스로 끝난다): 줄에 `(머지 뒤 점검: …)` 이 있고 · PR 이 워커 프로그램을 고쳤고 · BodaT 기본 브랜치의
# `script/dev-route` 에 `--code`(BodaT #8918)가 아직 없으면 그 줄은 머지 뒤에 점검한다. 실패 꼬리표 줄은 예외가 아니다.
#
# SHA 는 PR head 와 대조하지 않는다 — closeout 의 문서 커밋·rebase 가 head 를 옮긴다. head 가 바뀐 줄을 다시 밟는 것은
# verify-runner 2-b 의 일이다.
#
# stdout: 막은 줄마다 `실패: <줄>` / `미판정: <줄>`.
# 종료 코드: 0 통과(BodaT 밖 레포는 조회 없이 0) · 1 실패 줄 있음 · 3 미판정 줄만 있음 · 2 판정 불가(조회 실패) · 64 usage.
set -uo pipefail
repo="${1:-}"
pr="${2:-}"
issue="${3:-}"
if [ -z "$repo" ] || ! [[ "$pr" =~ ^[0-9]+$ ]] || ! [[ "$issue" =~ ^([0-9]+|-)$ ]]; then
  echo "usage: dev-lines-gate.sh <owner/repo> <pr#> <issue#|->" >&2
  exit 64
fi
[ "$(printf '%s' "${repo##*/}" | tr '[:upper:]' '[:lower:]')" = bodat ] || exit 0
fail() { echo "dev-lines-gate: $repo PR #$pr — $1" >&2; exit 2; }

bodies=$(gh pr view "$pr" --repo "$repo" --json body) || fail "PR 본문 조회 실패"
if [ "$issue" != - ]; then
  issue_body=$(gh issue view "$issue" --repo "$repo" --json body) || fail "이슈 #$issue 본문 조회 실패"
  bodies="$bodies
$issue_body"
fi

# 막은 줄마다 `<실패|예외|미판정>: <줄>` — `예외` 는 아래에서 조건을 확인해 통과시키거나 미판정으로 내린다.
blocked=$(printf '%s\n' "$bodies" | jq -r --arg pr "$pr" '
  (.body // "") | gsub("\r"; "") | split("\n")
  | reduce .[] as $l ({skip: false, out: []};
      if .skip then .skip = ($l | contains("-->") | not)
      elif ($l | test("^\\s*<!--")) then .skip = ($l | contains("-->") | not)
      else .out += [$l] end)
  | .out[]
  | select(test("^\\s*[-*+] \\[[ xX]\\] (\\[[^\\]]*\\] *)*\\[dev\\]"))
  | . as $line
  | (gsub("`[^`]*`"; "") | [scan("\\{판정[^}]*\\}?")] | last // "") as $tag
  | if ($tag | test("^\\{판정 통과 · PR#" + $pr + " [0-9a-f]{7,40} · [0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\\}$")) then empty
    elif ($tag | startswith("{판정 실패")) then "실패: " + $line
    elif ($line | contains("(머지 뒤 점검:")) then "예외: " + $line
    else "미판정: " + $line end
') || fail "본문 파싱 실패"

if printf '%s\n' "$blocked" | grep -q '^예외: '; then
  files=$(gh api "repos/$repo/pulls/$pr/files" --paginate --jq '.[] | .filename, (.previous_filename // empty)') || fail "PR 변경 파일 조회 실패"
  route=$(gh api "repos/$repo/contents/script/dev-route" -H 'Accept: application/vnd.github.raw') || fail "script/dev-route 조회 실패"
  if printf '%s\n' "$files" | grep -qE '^(app/services/(worker|adspower)/|script/Workers/|bin/worker$)' \
     && ! printf '%s\n' "$route" | grep -q -- '--code'; then
    blocked=$(printf '%s\n' "$blocked" | grep -v '^예외: ')
  else
    blocked=$(printf '%s\n' "$blocked" | sed 's/^예외: /미판정: /')
  fi
fi

[ -n "$blocked" ] || exit 0
printf '%s\n' "$blocked"
if printf '%s\n' "$blocked" | grep -q '^실패: '; then exit 1; fi
exit 3
