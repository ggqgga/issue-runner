#!/usr/bin/env bash
# hold-resolve.sh <owner/repo> <pr> [<issue>|-]
#
# closeout ①-c 보류 해제 방향 판정의 **결정론 부분** (#334 · #198 재발행 · #174 흡수).
# 사람이 `needs-human`·`hold:*` 를 뗐다는 것은 "머지해도 좋다" 가 아니다 — 해제의 결론은
# 기각(원안 머지)과 시정(코드 수정) 둘인데 라벨 제거는 둘 다 같은 모양이고, 시정 쪽엔 안전망이
# 없었다(bodat PR #4989: 사람이 "고쳐라" 라고 한 코드를 다음 틱이 그대로 머지할 뻔). 이 스크립트는
# 코멘트 배열 인덱스·현재 라벨·head 시각만으로 **어느 갈래인지**를 정하고, 사람 산문의 방향
# (기각/시정/모호)을 읽는 것만 SKILL(LLM)에 남긴다 — 결정론은 스크립트, 판단은 산문(#443).
#
# ── 입력 ─────────────────────────────────────────────────────────────────────
#   PR·이슈 코멘트 배열 : `pr-comments.sh`(--paginate 안에 있음 — 첫 100건 상한 회피)
#   현재 라벨          : `gh issue view --json labels` · `gh pr view --json labels`
#   head 커밋 시각      : `pr-head-at.sh`
#   테스트 주입(finish-classify 와 같은 관행 — 네트워크 무접속):
#     HR_PR_COMMENTS_JSON · HR_ISSUE_COMMENTS_JSON  (`none` = 조회 실패)
#     HR_PR_LABELS · HR_ISSUE_LABELS               (JSON 배열 `["a","b"]` · `none` = 조회 실패 — 라벨 경계는
#                                                   배열이지 쉼표가 아니다(#266, loop.jq 라벨 술어 규율))
#     HR_HEAD_AT                                   (ISO8601 · 빈 값 = 조회 실패)
#     HR_PR_CREATED_AT                             (ISO8601 · 빈 값 = 조회 실패 — 1) 의 #710 예외에서만 읽는다)
#
# ── 코멘트 분류(토큰) — 술어는 lib/loop.jq 한 자리(#426), 각 출처의 배열 안에서 **마지막 매칭 인덱스** ──
#   H 보류 경계   is_hold_boundary  (`머지 판정: ⚠`·`Merge verdict: ⚠`·`마감 검증: ⚠` ∨ `<!-- hold-note: ` 포함)
#   R 반송 마커   is_bounce         (`재디스패치`·`재검증 실패` — ①-c 시정·①-b stale_reverify·verify-runner 반송 전부)
#   F 완결 판정   is_verdict_ok ∨ is_closeout_ok  — **이 둘뿐**(🔄 는 완결 아님)
#   D 사람 결정문 is_human_decision (¬is_machine ∨ `<!-- policy-review: resumed -->`; `kept` 는 아님)
#   인덱스로 재는 이유: GitHub 코멘트 시각은 초 단위라 동초 선후를 못 가린다(loop.jq 규율 ⑴).
#   경계는 출처마다 그 출처의 배열로 따로 구하고 **배열을 넘는 비교는 하지 않는다**(#334 사람 결정 ⓐ).
#
# ── 라벨 술어 ─────────────────────────────────────────────────────────────────
#   H = 이슈∪PR 에 `needs-human` ∨ `hold:*`               (사람이 들고 있다)
#   A = 이슈에 `agent:claimed`∨`flow:verify`∨`verifying`∨`flow:ready`∨`harvesting`  (하류 활성 레인 소유 —
#       transition.sh closeout-redispatch 행의 remove 칸 중 사다리 뒤 다섯. `agent-ready` 는 넣지 않는다:
#       어느 remove 칸에도 없어 상수 참이 되면 술어가 아무것도 못 가른다, #334 BLOCKER)
#   R = 이슈에 `agent-ready` ∧ A 의 다섯·`needs-human`·`hold:*` 전부 없음  (재디스패치 목표 상태 =
#       eligible-issues.sh 의 디스패치 자격과 같은 집합 — 참이면 다음 디스패치 틱이 집는다)
#
# ── 판정 순서(계약 — 뒤집지 마라: 해소 → 착수 → 멱등 → 결정문) ─────────────────────
#   0) PR·이슈 양쪽 경계 0            → H ? keep : pick             (보류가 없었다 — 라벨만 있으면 보류 유지)
#   1) 이슈측 단독 경계(PR 경계 0)     → H ? keep : restore          (r·f 무관 — 비교하지 않고 양측 경계 복구)
#        예외(#710): 이슈 h < 이슈 D < PR 생성(엄격) ∧ ¬H → PR 배열만으로 2)~4) (반송·판정 없으면 active)
#        PR 생성 시각 조회 실패        → blocked pr_lookup
#   2) 해소: f > max(h, r) ∧ head ≤ f  → L ? active : H ? keep : pick (마커보다 이른 ✅ 는 반송 이전 코드의 판정;
#                                                                     ✅ 뒤에 커밋이 또 있으면 낡은 ✅ — #171, 3) 으로;
#                                                                     L = 아직 돌고 있는 레인 — flow:ready 는 완료라 pick)
#      F 가 `마감 검증: ✅ 기각 승계` 면 `resume: step2` 를 덧붙인다(③-1 재실행 금지 — 같은 P1 재생산)
#   3) 착수: head 시각 > max(h,r,f) 코멘트 시각(c)
#        head 조회 실패                → blocked head_lookup         (값 없이 어느 갈래도 열지 않는다 — 2) 앞에서 확인)
#        c ∧ r > h                     → active                      (이 보류의 반송 뒤 워커가 착수 — 옛 마커는 아님)
#        c ∧ r 없음 ∧ A               → active                      (그 레인이 들고 있다)
#        c ∧ r 없음 ∧ ¬A              → ambiguous new_commit        (반송 없는 새 커밋 — 사람에게)
#   4) 멱등: r > h (이 보류의 반송이 이미 나갔다)
#        연결 이슈 없음                → ambiguous no_issue
#        A                             → active                      (살아있는 레인 — 재호출 금지)
#        ¬A ∧ R                        → active                      (목표 상태 — 디스패처가 집는다)
#        ¬A ∧ ¬R                       → recall                      (마커 재발행 없이 전이만 재호출)
#   5) 결정문: D = 경계 뒤 결정문(PR ∪ 이슈, 각자 자기 경계 뒤)
#        H                             → keep                        (라벨이 남아 있다 — closeout-blocked 재호출 금지:
#                                                                     새 hold-note 가 경계를 결정문 뒤로 밀어 결정을 폐기한다)
#        D                             → direction + 후보 본문       (LLM 이 기각/시정/모호를 읽는다)
#        ¬D                            → ambiguous no_decision       (라벨만 뗐다)
#   조회 실패(코멘트·라벨)             → blocked <사유>               (상태 불변 — gh 일시 실패로 사람 게이트를 박지 않는다)
#
# ── 출력 ──────────────────────────────────────────────────────────────────────
#   stdout 1줄째: pick | keep | restore | active | recall | direction | ambiguous | blocked
#   이어지는 줄(있을 때만):
#     `reason: <토큰>`            ambiguous·blocked 의 사유
#     `note: <문구>`              restore·ambiguous 가 `closeout-blocked --note` 에 그대로 넘길 고정 문구
#                                 (사람 산문의 방향 독해와 달리 가변부가 없어 스크립트가 낸다 — SKILL 손타이핑 금지, #212)
#     `resume: step2`             pick 인데 F 가 `마감 검증: ✅ 기각 승계` — ③ 을 2단계부터
#     `pr_decision: <한 줄>` · `issue_decision: <한 줄>`   direction 의 결정문 본문(개행만 접음 — 자르지 않는다)
#   exit 0 (판정 있음) · 64 usage. 판정 실패는 exit 가 아니라 `blocked` 토큰이다 — 호출자가 ④ Report 에 올린다.
#
# macOS bash 3.2 대상(연관배열·mapfile 금지).
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"

usage() { echo "usage: hold-resolve.sh <owner/repo> <pr> [<issue>|-]" >&2; }
repo=${1:-}; pr=${2:-}; issue=${3:--}
[ -n "$repo" ] && [ -n "$pr" ] || { usage; exit 64; }
case "$pr" in ''|*[!0-9]*) usage; exit 64 ;; esac
case "$issue" in -|'') issue=- ;; *[!0-9]*) usage; exit 64 ;; esac

blocked() { printf 'blocked\nreason: %s\n' "$1"; exit 0; }

# ── 입력 조회 ────────────────────────────────────────────────────────────────
fetch_comments() {  # fetch_comments <번호> <env 값|unset 표식>
  if [ "$2" != "__unset__" ]; then
    [ "$2" = none ] && return 1
    printf '%s' "$2"; return 0
  fi
  "$here/pr-comments.sh" "$repo" "$1"
}
pr_json=$(fetch_comments "$pr" "${HR_PR_COMMENTS_JSON-__unset__}") || blocked comments_lookup
issue_json='[]'
if [ "$issue" != - ]; then
  issue_json=$(fetch_comments "$issue" "${HR_ISSUE_COMMENTS_JSON-__unset__}") || blocked comments_lookup
fi

fetch_labels() {  # fetch_labels <issue|pr> <번호> <env 값|unset 표식> → JSON 배열
  if [ "$3" != "__unset__" ]; then
    [ "$3" = none ] && return 1
    printf '%s' "$3"; return 0
  fi
  gh "$1" view "$2" --repo "$repo" --json labels -q '[.labels[].name]' 2>/dev/null
}
pr_labels=$(fetch_labels pr "$pr" "${HR_PR_LABELS-__unset__}") || blocked labels_lookup
issue_labels='[]'
if [ "$issue" != - ]; then
  issue_labels=$(fetch_labels issue "$issue" "${HR_ISSUE_LABELS-__unset__}") || blocked labels_lookup
fi

# ── 코멘트 분류 → 인덱스 4개(h r f d) — 술어·last_index 는 lib/loop.jq (#426) ───────────
indices() {  # indices <json> → "h r f d" (없음 = -1)
  printf '%s' "$1" | jq -L "$here/lib" -r '
    include "loop";
    if type != "array" then error("comments must be an array") else . end
    | [ .[].body // "" ] as $b
    | [ ($b | last_index(is_hold_boundary)), ($b | last_index(is_bounce)),
        ($b | last_index(is_verdict_ok or is_closeout_ok)), ($b | last_index(is_human_decision)) ]
    | map(if . == null then -1 else . end) | join(" ")' 2>/dev/null
}
pr_idx=$(indices "$pr_json"); [ -n "$pr_idx" ] || blocked comments_parse
is_idx=$(indices "$issue_json"); [ -n "$is_idx" ] || blocked comments_parse
set -- $pr_idx; h_pr=$1; r_pr=$2; f_pr=$3
set -- $is_idx; h_is=$1
# 결정문은 **그 출처 자신의** 경계 뒤에서만 센다
d_after() {  # d_after <json> <경계> → 경계 뒤 마지막 결정문 인덱스, 없으면 -1
  printf '%s' "$1" | jq -L "$here/lib" -r --argjson h "$2" '
    include "loop";
    [ .[].body // "" ] | to_entries | map(select(.key > $h and (.value | is_human_decision))) | (last | .key) // -1' 2>/dev/null
}

body_at() {  # body_at <json> <인덱스> → 본문을 한 줄로 접는다(개행·탭 → 공백). **자르지 않는다** — 결정문의 뒤쪽
  # "이렇게 고쳐라" 가 잘리면 앞쪽 "판정이 틀렸다" 만 보고 기각으로 읽힌다(codex 2회차 P1).
  printf '%s' "$1" | jq -r --argjson i "$2" '.[$i].body // ""' | tr '\n\t' '  ' | sed 's/  */ /g; s/^ //; s/ $//'
}
created_at() { printf '%s' "$1" | jq -r --argjson i "$2" '.[$i].createdAt // ""'; }
to_epoch() {  # ISO8601 Z → epoch (BSD/GNU) · 실패면 빈 값
  local s="$1"
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$s" +%s 2>/dev/null || date -u -d "$s" +%s 2>/dev/null || true
}

# 라벨 술어 — 배열 원소로 판정한다(쉼표 분해 금지, #266). 술어는 lib/loop.jq (#426).
#   H = 이슈∪PR 에 정지 라벨(is_stop_label: needs-human ∨ hold:*)
#   A = 이슈에 agent:claimed ∨ 하류 4벌(is_downstream_label: flow:verify·verifying·flow:ready·harvesting)
#   L = 이슈에 agent:claimed ∨ flow:verify ∨ verifying ∨ harvesting — **flow:ready 를 뺀** "아직 돌고 있는" 레인
#       (해소 갈래의 P1: 보류 뒤 ✅ 가 섰어도 검증자가 아직 들고 있으면 pick 이 그 레인 라벨을 걷어낸다)
#   R = 이슈에 agent-ready ∧ A 없음 ∧ 정지 라벨 없음
lab=$(jq -L "$here/lib" -n -r --argjson il "$issue_labels" --argjson pl "$pr_labels" '
  include "loop";
  def has(f): any(.[]; f);
  (($il | has(is_stop_label)) or ($pl | has(is_stop_label))) as $H
  | ($il | has(. == "agent:claimed" or is_downstream_label)) as $A
  | ($il | has(. == "agent:claimed" or . == "flow:verify" or . == "verifying" or . == "harvesting")) as $L
  | (($il | has(. == "agent-ready")) and ($A | not) and (($il | has(is_stop_label)) | not)) as $R
  | [$H, $A, $L, $R] | map(if . then 1 else 0 end) | join(" ")' 2>/dev/null) || lab=""
[ -n "$lab" ] || blocked labels_parse
set -- $lab; H=$1; A=$2; L=$3; R=$4

keep_or() { [ "$H" = 1 ] && echo keep || echo "$1"; }
NOTE_RESTORE='이슈측 단독 경계(PR 쪽 hold-note 없음) — 양측 경계를 복구했다. 기각(원안 머지)/시정(코드 수정)을 이 코멘트 뒤에 답해 주세요'
note_for() {  # note_for <ambiguous 사유> → closeout-blocked --note 고정 문구
  case "$1" in
    no_decision) echo '보류를 풀었는데 결정문이 없다 — 기각(원안 그대로 머지)/시정(코드 수정) 중 하나로 답해 주세요' ;;
    new_commit)  echo '반송 없이 새 커밋이 생겼다 — 원안 그대로 머지할지 재검증이 필요한지 한 줄로 답해 주세요' ;;
    no_issue)    echo '반송 마커는 있는데 연결 이슈가 없어 반송할 레인이 없다 — 이슈를 연결하거나 PR 을 닫아 주세요' ;;
  esac
}
ambiguous() { printf 'ambiguous\nreason: %s\nnote: %s\n' "$1" "$(note_for "$1")"; exit 0; }

# 0) 양쪽 경계 0 — 보류가 없었다
if [ "$h_pr" -lt 0 ] && [ "$h_is" -lt 0 ]; then keep_or pick; exit 0; fi
# 1) 이슈측 단독 경계 — 원칙은 비교하지 않고 복구(사람 결정 ⓐ). 예외 하나(#710): 이슈의 마지막 경계 뒤에 결정문이 서고
#    **그 뒤에야 PR 이 생성됐다** — 보류가 풀려 재디스패치된 워커가 연 PR 이라 PR 쪽 경계가 있을 수 없다. 이 PR 은
#    해소된 보류 뒤의 새 코드이므로 PR 배열만으로 2)~4) 를 판정한다. 시각 순서 h < D < PR 생성 이 엄격해야 한다 —
#    PR 생성 뒤의 후발 이슈 보류(PR 쪽 코멘트만 실패한 부분 실패, rationale attempt 3)는 h 가 PR 생성보다 늦어 여전히 복구다.
resumed=0
if [ "$h_pr" -lt 0 ]; then
  [ "$H" = 1 ] && { echo keep; exit 0; }
  d_is=$(d_after "$issue_json" "$h_is")
  if [ "${d_is:--1}" -ge 0 ]; then
    if [ "${HR_PR_CREATED_AT+set}" = set ]; then pr_created="$HR_PR_CREATED_AT"
    else pr_created=$(gh pr view "$pr" --repo "$repo" --json createdAt -q .createdAt 2>/dev/null) || pr_created=""; fi
    [ -n "$pr_created" ] || blocked pr_lookup
    pc_ep=$(to_epoch "$pr_created"); h_ep=$(to_epoch "$(created_at "$issue_json" "$h_is")"); d_ep=$(to_epoch "$(created_at "$issue_json" "$d_is")")
    [ -n "$pc_ep" ] && [ -n "$h_ep" ] && [ -n "$d_ep" ] || blocked pr_lookup
    [ "$h_ep" -lt "$d_ep" ] && [ "$d_ep" -lt "$pc_ep" ] && resumed=1
  fi
  [ "$resumed" = 1 ] || { echo restore; printf 'note: %s\n' "$NOTE_RESTORE"; exit 0; }
fi

# head 시각 — 해소(✅ 신선도, #171)와 착수(새 커밋) 둘 다 쓴다. 못 얻으면 어느 갈래도 열지 않는다(fail-closed).
if [ "${HR_HEAD_AT+set}" = set ]; then head_at="$HR_HEAD_AT"; else head_at=$("$here/pr-head-at.sh" "$repo" "$pr" 2>/dev/null) || head_at=""; fi
[ -n "$head_at" ] || blocked head_lookup
head_ep=$(to_epoch "$head_at"); [ -n "$head_ep" ] || blocked head_lookup
after_head() {  # after_head <인덱스> → 0 = head 커밋이 그 코멘트보다 **늦다**(코멘트가 낡았다) · 시각 파싱 실패는 blocked
  local ep; ep=$(to_epoch "$(created_at "$pr_json" "$1")"); [ -n "$ep" ] || blocked head_lookup
  [ "$head_ep" -gt "$ep" ]
}

# 2) 해소 — PR 배열 안에서만. ✅ 는 **현재 head 이후**여야 한다(#171 — 그 뒤에 커밋이 또 있으면 낡은 ✅).
base=$h_pr; [ "$r_pr" -gt "$base" ] && base=$r_pr
if [ "$f_pr" -gt "$base" ] && ! after_head "$f_pr"; then
  # 해소여도 아직 돌고 있는 레인(L)이 들고 있으면 무접촉 — 새 ✅ 를 방금 찍은 검증자가 flow:ready 로 넘기기 전
  # 창에서 pick 하면 closeout-pick 이 그 레인의 라벨을 걷어낸다(codex 1회차 P1). flow:ready 는 완료 상태라 pick.
  if [ "$H" = 0 ] && [ "$L" = 1 ]; then echo active; exit 0; fi
  out=$(keep_or pick); echo "$out"
  if [ "$out" = pick ]; then
    case "$(body_at "$pr_json" "$f_pr")" in "마감 검증: ✅ 기각 승계"*) echo "resume: step2" ;; esac
  fi
  exit 0
fi

# 3) 착수 — head 시각 vs max(h, r, f) 코멘트 시각 (✅ 뒤의 새 커밋도 착수다 — 그 ✅ 는 위에서 낡은 것으로 판정됐다)
[ "$f_pr" -gt "$base" ] && base=$f_pr
# 해소된 이슈 보류 뒤 열린 PR(#710)에 아직 반송도 판정도 없다 — 워커·검증 레인이 판정을 만드는 중이다.
if [ "$resumed" = 1 ] && [ "$base" -lt 0 ]; then echo active; exit 0; fi
if after_head "$base"; then
  # "반송 뒤 착수" 는 **이 보류 뒤의** 마커(r > h)만이다 — 옛 회차의 마커가 남은 PR 에서 사람이 직접 push 한
  # 형상을 active 로 두면 아무 레인도 없이 영구 정체한다(보조 리뷰 실측). 4) 멱등 분기와 같은 기준.
  if [ "$r_pr" -gt "$h_pr" ]; then echo active; exit 0; fi
  if [ "$issue" != - ] && [ "$A" = 1 ]; then echo active; exit 0; fi
  ambiguous new_commit
fi

# 4) 멱등 — 이 보류의 반송이 이미 나갔다
if [ "$r_pr" -gt "$h_pr" ]; then
  [ "$issue" != - ] || ambiguous no_issue
  if [ "$A" = 1 ] || [ "$R" = 1 ]; then echo active; exit 0; fi
  echo recall; exit 0
fi

[ "$resumed" = 1 ] && { echo active; exit 0; }  # 도달 불가 방어 — PR 경계가 없어 5) 의 결정문 비교 대상이 없다

# 5) 결정문 ∧ 라벨 부재
d_pr=$(d_after "$pr_json" "$h_pr")
d_is=-1; [ "$h_is" -ge 0 ] && d_is=$(d_after "$issue_json" "$h_is")
[ "$H" = 1 ] && { echo keep; exit 0; }
if [ "$d_pr" -ge 0 ] || [ "$d_is" -ge 0 ]; then
  echo direction
  [ "$d_pr" -ge 0 ] && printf 'pr_decision: %s\n' "$(body_at "$pr_json" "$d_pr")"
  [ "$d_is" -ge 0 ] && printf 'issue_decision: %s\n' "$(body_at "$issue_json" "$d_is")"
  exit 0
fi
ambiguous no_decision
