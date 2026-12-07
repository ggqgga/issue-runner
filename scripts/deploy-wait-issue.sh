#!/usr/bin/env bash
# deploy-wait-issue.sh <owner/repo> <pr> --sha <merge sha> --summary-file <f> --items-file <f|없음>
#                      [--title <요약>] [--lane closeout|full-cycle] [--hardware]
#                      [--verify-url <url>] [--deploy-cmd <cmd>] [--priority <P0|P1|P2>]
#                      [--parent-issue <N>] [--template <f>]
#
# 머지된 PR 하나당 **배포 대기 이슈 하나**를 발행한다 — closeout 4단계와 full-cycle §7 이
# 같은 형식을 각자 산문으로 밟던 것을 한 자리로 접은 것이다 (#446 · 에픽 #443 2단계).
#
# ⚠️ **여기 있는 리터럴은 파싱 계약이다 — deploy-cycle · hotfix 이 읽는다.**
#    바꾸면 그 두 스킬이 티켓을 **못 찾는다**. 하나라도 손대기 전에 그 소비자부터 고쳐라.
#      · 제목 정규식 : `배포 대기: PR #<M>`  ← hotfix 수집은 라벨이 아니라 **제목**이다
#      · 승격만 접미 : ` (승격만)`            ← 밟을 항목이 0인 티켓(배포 뒤 옮길 항목 없음)
#      · 절 이름     : `## 검증 URL` · `## 라이브/하드웨어 검증 항목`
#                      (deploy-cycle ⑤ 가 검증 항목 절을 파싱해 남은 줄을 `테스트` 이슈로 옮긴다)
#      · 항목 없음   : `없음` 한 단어           ← "없음. 주석뿐이다" 같은 서술은 `없음` 이 아니다
#      · PR 마커     : `배포 대기: #<이슈번호>`
#      · 라벨        : `deploy-wait` (deploy-cycle 이 이 티켓을 집는 **레인 표식**이자
#                      `loop-status.sh` 의 배포대기 버킷). 이 하나가 필수다.
#    본문 골격은 `skills/closeout/references/deploy-check-issue.md`(placeholder
#    `<PR> <SHA> <SUMMARY> <DEPLOY_CMD> <LIVE_CHECKS> <VERIFY_URL>`) — `--template` 로 갈아끼울 수 있다.
#    `--deploy-cmd` 값 양끝 백틱은 벗기고 템플릿이 한 번만 감싼다 — 값에 백틱을 넣지
#    않아도 되고, 넣어도 이중으로 감싸지지 않는다.
#
# ── 하는 일 ───────────────────────────────────────────────────────────────────
# ⑴ 항목 형태 강제(발행 **전**): `--items-file` 은 `없음` 한 줄이거나 **모든 줄이** `- [ ] `
#    (또는 이미 밟힌 `- [x] `) 체크박스여야 한다. 한 줄이라도 어긋나면 **아무것도 만들지 않고
#    exit 65** (#467 P2-1 — 총수만 세면 "유효 항목 1 + 산문 1" 이 통과해 그 산문 줄이 이슈에
#    실리고 체크박스 집계는 그것을 무시한다: 밟아야 할 것이 원장에서 조용히 사라진다) —
#    자유 산문이면 아래 분기(`(승격만)` 여부·deploy-cycle ⑤ 이관)가 매 틱 해석에 맡겨져 흔들린다
#    (실측 2026-08-12~13: 배포검증 이슈 186건 중 체크박스를 쓴 건 0건, 전부 산문이었다).
#    세는 일은 `smoke-tally.sh --checks` 한 자리다(#448) — 여기서 다시 세지 않는다.
#    체크박스가 0이면 제목에 ` (승격만)` 이 붙고 본문 절엔 `없음` 이 그대로 남는다.
# ⑵ 라벨: `deploy-wait` + 레인(`--lane full-cycle` 이면 `full-cycle`) + P(`--priority`,
#    없으면 `--parent-issue` 로 `spinoff-inherit.sh` 상속) + `--hardware` 이고 **레포에 그
#    라벨이 실제로 있을 때만** `needs:hardware`. 존재 판정은 REST **정확 조회**
#    `gh api repos/<repo>/labels/needs:hardware` 다(#570) — HTTP 404 만 "없음"(생략 + stderr
#    한 줄), 그 밖의 실패(네트워크·API·토큰)는 "없음" 이 아니라 **판정 불가**다: needs:hardware
#    만 빼고 발행하되 exit 3 으로 알린다(deploy-wait·마커가 어긋난 exit 2 와 복구 절차가 다르다 —
#    사람이 `gh issue edit <번호> --add-label needs:hardware` 한 번이면 끝). 종전의 `gh label list … 2>/dev/null | grep` 은 목록
#    조회(GraphQL)가 일시 실패하면 빈 출력이 "없음" 으로 읽혀 라벨이 조용히 빠졌다(BoDAT
#    #5341·#5344·#5360 — 사람이 손으로 붙였다). `needs-human` 은 붙이지 않는다(#243) —
#    발행 시점엔 사람 몫이 없다(디스패치 게이트는 `agent-ready` 를 요구하고, hotfix
#    수집은 제목 정규식이다). 그 라벨을 붙이는 주체는 deploy-cycle 이다.
# ⑶ 라벨 부재 fail-closed — 티켓을 잃지 않는다: `gh issue create` 는 레포에 없는 라벨이
#    하나라도 있으면 이슈 자체를 안 만들고 실패한다. `not found` 류면 `setup-labels.sh` 를
#    **1회** 부르고 같은 명령을 **1회만** 재시도한다. 그래도 실패하면 **`--label` 을 하나도
#    주지 않고 발행**한다(유실 방지 — `loop-status.sh` 는 제목 `배포 대기:` 폴백으로 여전히
#    배포대기로 센다) → exit 2. 그 폴백 건은 아래 ⑷ 라벨 보강에서 **제외**한다(#223: 이미
#    "이 레포에선 지금 라벨을 못 단다" 가 확정이라 또 부르면 또 실패하고, 그 실패에 걸려
#    뒤따르는 PR 마커·BLOCKED 보고가 끊긴다 — 티켓은 있는데 아무도 모르는 상태가 된다).
#    폴백 건의 복구는 사람 3단 조치가 소유한다: ⑴ `setup-labels.sh <repo>` 재실행으로 라벨
#    **정의**를 만들고 ⑵ `gh issue edit <번호> --add-label deploy-wait` 로 **그 이슈에** 붙이고
#    ⑶ `gh issue view <번호> --json labels` 로 확인한다(둘째 단을 빠뜨리면 그 티켓은 계속 무라벨이다).
# ⑷ 발행 직후 라벨 readback + 보강(`deploy-wait` 이 실제로 붙었는지 다시 읽는다 —
#    `--hardware` 로 needs:hardware 를 붙였다면 그것도 같이. 못 붙었으면 exit 3).
# ⑸ 부모 PR 에 `배포 대기: #<번호>` 마커 코멘트.
# ⑹ BoDAT 만 첫 단계 라벨(`dev 검증 대기` — 이 PR 의 통과 꼬리표가 없는 열린 `[dev]` 줄이 있을 때 · 그 밖 `승격 대기`)을 발행 뒤 붙인다(BoDAT
#    `Plans/m2-automation-redesign.md` 결정 5 — 단계를 옮기는 쪽은 BoDAT `script/stage-label`). `--parent-issue` 의
#    에픽(`spinoff-inherit.sh` 의 epic=)이 있으면 본문 첫 줄 `Epic #N` + 그 에픽의 sub-issue 로 잇는다(결정 8).
#
# ── 출력·종료코드 ─────────────────────────────────────────────────────────────
#   stdout : 새 이슈 번호 한 줄
#   exit 0 : 정상 · 1 : **이슈 미생성**(발행 실패·인자 해석 실패, 무출력)
#   exit 2 : **이슈는 생성됨**(번호는 stdout) — deploy-wait 라벨 부착·PR 마커가 어긋났다. 호출자는
#            `BLOCKED: 배포 대기 이슈 deploy-wait 라벨 부착 실패 — #<번호>` 로 보고한다(3단 복구).
#   exit 3 : **이슈는 생성됨**(번호는 stdout) · deploy-wait·마커는 정상 — 부가 표시가 빠졌다: `--hardware` 인데
#            needs:hardware 존재 판정이 실패했거나(비-404) 부착되지 않았다(#570), 또는 단계 라벨·에픽
#            sub-issue 연결이 실패했다(⑹ — stderr 가 어느 것인지 짚는다, 손으로 붙이거나 잇는다). needs:hardware 면 호출자는
#            `BLOCKED: 배포 대기 이슈 needs:hardware 누락 — #<번호>` 로 보고하고 사람이
#            `gh issue edit <번호> --repo <repo> --add-label needs:hardware` 로 붙인다. 둘 다면 2 가 이긴다.
#   exit 64: usage · 65: 항목 형태 위반(발행 전 — 고쳐서 **다시 부르면 된다**, 잃은 것 없음)
#            BoDAT 레포(`<owner>/BodaT`, 대소문자 무시)는 줄마다 담당 표식(`[dev]` `[기계]`
#            `[칸 …]` `[건님]`)도 필수 — 없으면 같은 65(결정 18). `[기계]` `[칸 …]` `[건님]`
#            줄은 `(dev 불가: <이유>)` 도 필수(`[dev]` 줄만 면제) — 없으면 같은 65.
#            담당자 표식 `[상원]`·`[지혜]` 는 배포 대기에 쓰지 않는다 — 있으면 같은 65(#643, 2026-11-26
#            건님 결정). 운영 화면 줄은 `- [ ] [기계] 배포 뒤 운영 <화면>(<경로>)에서 … (dev 불가: 운영 화면)`
#            으로 쓴다 — 배포 뒤 기계가 화면을 읽어 닫는다(BoDAT 결정 10, 사람 몫이 아니다).
#
# macOS bash 3.2 대상(연관배열·mapfile·${var^^} 금지).
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"

usage() {
  echo "usage: deploy-wait-issue.sh <owner/repo> <pr> --sha <sha> --summary-file <f> --items-file <f|없음> [--title <요약>] [--lane closeout|full-cycle] [--hardware] [--verify-url <url>] [--deploy-cmd <cmd>] [--priority <P0|P1|P2>] [--parent-issue <N>] [--template <f>]" >&2
}

repo=${1:-}; pr=${2:-}
[ -n "$repo" ] && [ -n "$pr" ] || { usage; exit 64; }
shift 2
case "$pr" in ''|*[!0-9]*) echo "deploy-wait-issue: PR 번호가 숫자가 아니다: $pr" >&2; exit 64 ;; esac

sha=; summary_file=; items_arg=; title_sum=; lane=closeout; hardware=0
verify_url=; deploy_cmd=; priority=; parent=; template=
while [ $# -gt 0 ]; do
  case "$1" in
    --sha)          [ $# -ge 2 ] || { usage; exit 64; }; sha=$2; shift 2 ;;
    --summary-file) [ $# -ge 2 ] || { usage; exit 64; }; summary_file=$2; shift 2 ;;
    --items-file)   [ $# -ge 2 ] || { usage; exit 64; }; items_arg=$2; shift 2 ;;
    --title)        [ $# -ge 2 ] || { usage; exit 64; }; title_sum=$2; shift 2 ;;
    --lane)         [ $# -ge 2 ] || { usage; exit 64; }; lane=$2; shift 2 ;;
    --hardware)     hardware=1; shift ;;
    --verify-url)   [ $# -ge 2 ] || { usage; exit 64; }; verify_url=$2; shift 2 ;;
    --deploy-cmd)   [ $# -ge 2 ] || { usage; exit 64; }; deploy_cmd=$2; shift 2 ;;
    --priority)     [ $# -ge 2 ] || { usage; exit 64; }; priority=$2; shift 2 ;;
    --parent-issue) [ $# -ge 2 ] || { usage; exit 64; }; parent=$2; shift 2 ;;
    --template)     [ $# -ge 2 ] || { usage; exit 64; }; template=$2; shift 2 ;;
    *) usage; exit 64 ;;
  esac
done
[ -n "$sha" ] || { usage; exit 64; }
[ -n "$title_sum" ] || { usage; exit 64; }
[ -n "$summary_file" ] && [ -r "$summary_file" ] || { echo "deploy-wait-issue: 요약 파일을 읽을 수 없다: $summary_file" >&2; exit 64; }
[ -n "$items_arg" ] || { usage; exit 64; }
case "$lane" in
  closeout)   lane_note='closeout 4단계 → deploy-cycle 레인' ;;
  full-cycle) lane_note='사람 세션 full-cycle — 사람 게이트' ;;
  *) echo "deploy-wait-issue: --lane 은 closeout|full-cycle 뿐: $lane" >&2; exit 64 ;;
esac
[ -n "$template" ] || template="$here/../skills/closeout/references/deploy-check-issue.md"
[ -r "$template" ] || { echo "deploy-wait-issue: 본문 템플릿을 읽을 수 없다: $template" >&2; exit 64; }
[ -n "$deploy_cmd" ] || deploy_cmd="레포 배포 절차"
# 양끝 백틱은 벗긴다 — 템플릿(`<DEPLOY_CMD>`)이 이미 한 번 감싸므로, 값에 백틱을 넣어도
# 이중으로 감싸이지 않는다.
case "$deploy_cmd" in
  '`'*'`') deploy_cmd=${deploy_cmd#\`}; deploy_cmd=${deploy_cmd%\`} ;;
esac

# `--verify-url` 이 `없음`(또는 `(해당 없음`으로 시작)이면 BoDAT Tailscale 안내 산문을
# 붙이지 않고 값만 남긴다 — 그 외엔 지금 그대로. 본문은 아래 tmp 생성 이후에 채운다.
show_verify_note=1
case "$verify_url" in
  없음|'(해당 없음'*) show_verify_note=0 ;;
esac

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

# ⑴ 항목 형태 강제 — 세는 일은 smoke-tally.sh --checks 한 자리
items="$tmp/items.md"
if [ "$items_arg" = "없음" ]; then
  printf '없음\n' > "$items"
else
  [ -r "$items_arg" ] || { echo "deploy-wait-issue: 항목 파일을 읽을 수 없다: $items_arg" >&2; exit 64; }
  cat "$items_arg" > "$items"
fi
# **모든 줄이 형태를 지켰는지 본다** (#467 P2-1). 총수만 세면 "유효 항목 1 + 산문 1" 이
# 통과해 그 산문 줄이 이슈에 실리고, 체크박스 집계는 그 줄을 무시한다 — 밟아야 할
# 것이 원장에서 조용히 사라지는 형상이다. 빈 줄이 아닌 모든 줄은 `- [ ] `(또는 이미 밟힌
# `- [x] `) 이거나, 절 전체가 정확히 `없음` 한 줄이어야 한다.
only_none=0
if [ "$(tr -d ' \t\r' < "$items" | grep -vc '^$')" = 1 ] \
   && [ "$(tr -d ' \t\r' < "$items" | grep -v '^$')" = "없음" ]; then
  only_none=1
fi
if [ "$only_none" = 0 ]; then
  badline=$(grep -vE '^[[:space:]]*$' "$items" | grep -vE '^[[:space:]]*- \[( |x|X)\] ' | head -1)
  if [ -n "$badline" ]; then
    echo "deploy-wait-issue: 항목 형태 위반 — \`없음\` 한 줄이거나 \`- [ ] \` 목록이어야 한다(산문 금지)." >&2
    echo "  첫 위반 줄: $badline" >&2
    echo "  배경·근거·주의는 --summary-file 로 보내고, 항목 자리엔 밟을 것만 남겨 **다시 부르라**." >&2
    exit 65
  fi
  # BoDAT 만 — 줄마다 담당 표식이 필수다(BoDAT `Plans/verification-lanes.md` 결정 18, 2026-11-13).
  # 표식이 없으면 deploy-cycle ⑤ 가 그 줄을 누가 밟을지 못 정한다. 체크박스 바로 뒤 대괄호 묶음
  # 안에 `[dev]` `[기계]` `[칸 …]` `[건님]` 중 하나가 있어야 한다(다른 표식이
  # 앞에 와도 된다: `- [ ] [칸 ③] [dev] …`). 다른 레포(BoDAC·issue-runner)는 그대로다.
  repo_name=$(printf '%s' "${repo##*/}" | tr '[:upper:]' '[:lower:]')
  if [ "$repo_name" = bodat ]; then
    # #643(2026-11-26 건님 결정) — 담당자 표식 `[상원]`·`[지혜]` 는 배포 대기 이슈에 두지 않는다. 그 줄은
    # 배포 뒤 deploy-cycle ⑤ 가 `테스트` 이슈로 옮길 때만 생긴다. 표식 없음 검사보다 먼저 봐서 새 형식을 안내한다.
    person=$(grep -E '^[[:space:]]*- \[( |x|X)\] (\[[^]]*\] *)*\[(상원|지혜)\]' "$items" | head -1)
    if [ -n "$person" ]; then
      echo "deploy-wait-issue: 담당자 표식 — 배포 대기에는 담당자 표식([상원]·[지혜]) 금지다(#643)." >&2
      echo "  첫 위반 줄: $person" >&2
      echo "  운영 화면 줄은 [기계] 로 쓰고 이유를 (dev 불가: 운영 화면) 으로 달아 **다시 부르라** —" >&2
      echo "  예: - [ ] [기계] 배포 뒤 운영 <화면>(<경로>)에서 … (왜: … 면 문제) (dev 불가: 운영 화면)" >&2
      echo "  운영 화면 줄은 배포 뒤 기계가 화면을 읽어 닫는다(BoDAT 결정 10). 항목을 빼지 마라." >&2
      exit 65
    fi
    unmarked=$(grep -E '^[[:space:]]*- \[( |x|X)\] ' "$items" \
      | grep -vE '^[[:space:]]*- \[( |x|X)\] (\[[^]]*\] *)*\[(dev|기계|칸 [^]]*|건님)\]' | head -1)
    if [ -n "$unmarked" ]; then
      echo "deploy-wait-issue: 표식 없음 — BoDAT 배포 대기 항목은 줄마다 담당 표식이 필수다." >&2
      echo "  첫 위반 줄: $unmarked" >&2
      echo "  허용 표식: [dev] [기계] [칸 ③…] [건님] (체크박스 바로 뒤, 예: - [ ] [dev] …). 표식을 붙여 **다시 부르라**." >&2
      exit 65
    fi
    # 결정 18(2026-11-14) — 배포 뒤 표식 `[기계]` `[칸 …]` `[건님]` 은 `(dev 불가: <이유>)` 가 줄 안에 있어야 한다.
    # 면제: 표식 묶음에 `[dev]`(dev 에서 밟는다). `[칸 ③] [dev]` 는 통과.
    noreason=$(grep -E '^[[:space:]]*- \[( |x|X)\] ' "$items" | awk '
      { line=$0; sub(/^[[:space:]]*- \[( |x|X)\] /, "", line)
        if (!match(line, /^(\[[^]]*\] *)*/)) next
        marks=substr(line, 1, RLENGTH)
        if (marks ~ /\[dev\]/) next
        if (marks !~ /\[(기계|칸 [^]]*|건님)\]/) next
        if (line ~ /\(dev 불가: *[^) ][^)]*\)/) next
        print $0; exit }')
    if [ -n "$noreason" ]; then
      echo "deploy-wait-issue: 이유 없음 — BoDAT 배포 뒤 표식 [기계]·[칸 …]·[건님] 줄은 (dev 불가: <이유>) 가 필수다(결정 18)." >&2
      echo "  첫 위반 줄: $noreason" >&2
      echo "  구체적 이유를 줄에 적거나(예: (dev 불가: 운영 DB 줄 수)) 표식을 [dev](기본)로 바꿔 **다시 부르라**. 항목을 빼지 마라." >&2
      exit 65
    fi
  fi
fi

open=$("$here/smoke-tally.sh" --checks "$items" | sed -n 's/.*"open":\([0-9][0-9]*\).*/\1/p')
case "$open" in ''|*[!0-9]*) echo "deploy-wait-issue: 항목 집계 실패(smoke-tally.sh)" >&2; exit 1 ;; esac

promo_only=0
if [ "$open" = 0 ]; then
  # 열린 체크박스가 0 = `없음` 절이거나 전부 `- [x]` — 앞의 형태 검사를 이미 통과했다.
  if [ "$only_none" = 0 ]; then
    echo "deploy-wait-issue: 항목 형태 위반 — 밟을 열린 항목이 0인데 \`없음\` 절이 아니다." >&2
    exit 65
  fi
  promo_only=1
  printf '없음\n' > "$items"
fi

# ⑵ 라벨 — P 상속(명시 > 부모 상속 > 없음) · 에픽 상속(부모의 에픽 — 본문 첫 줄 `Epic #N` + sub-issue, BoDAT 결정 8)
epic=
inherit_failed=0  # --parent-issue 상속이 실패했다 → 에픽 연결이 빠졌을 수 있어 exit 3
if [ -n "$parent" ]; then
  case "$parent" in
    ''|*[!0-9]*) echo "deploy-wait-issue: --parent-issue 가 숫자가 아니다: $parent — P·에픽 상속 생략" >&2 ;;
    *)
      given_priority=$priority
      if inh=$("$here/spinoff-inherit.sh" "$repo" "$parent" 2>/dev/null) && eval "$inh"; then
        [ -n "$given_priority" ] && priority=$given_priority
      else
        priority=$given_priority; epic=; inherit_failed=1
        if [ -n "$given_priority" ]; then lost="에픽 연결"; else lost="P 라벨·에픽 연결"; fi
        echo "deploy-wait-issue: 상속 실패(부모 #$parent) — $lost 없이 발행한다(손으로 이을 것)" >&2
      fi ;;
  esac
fi
case "${priority:-}" in P0|P1|P2) ;; *) priority= ;; esac
case "${epic:-}" in ''|*[!0-9]*) epic= ;; esac

labels=(--label deploy-wait)
[ "$lane" = full-cycle ] && { labels[${#labels[@]}]=--label; labels[${#labels[@]}]=full-cycle; }
[ -n "$priority" ] && { labels[${#labels[@]}]=--label; labels[${#labels[@]}]=$priority; }
hw_expected=0   # needs:hardware 를 붙이려 했다 → ⑷ readback 이 확인한다
hw_missing=0    # 존재 판정이 실패했거나(비-404) 붙이려 했는데 안 붙었다 → exit 3
if [ "$hardware" = 1 ]; then
  # **레포에 정의가 있을 때만** 붙인다 — 없는 라벨 하나가 create 를 통째로 실패시키고,
  # 그 실패가 아래 3단 사다리를 태워 `deploy-wait` 까지 잃게 만든다(필수 라벨이 아니다).
  # 정확 조회(REST) 한 건 — 404 만 "없음" 이고 다른 실패는 "없음" 으로 읽지 않는다(#570).
  hw_err=$(gh api "repos/$repo/labels/needs:hardware" 2>&1 >/dev/null); hw_rc=$?
  if [ "$hw_rc" = 0 ]; then
    labels[${#labels[@]}]=--label; labels[${#labels[@]}]='needs:hardware'
    hw_expected=1
  elif printf '%s\n' "$hw_err" | grep -q 'HTTP 404'; then
    echo "deploy-wait-issue: needs:hardware 라벨이 레포에 없어 생략한다" >&2
  else
    echo "deploy-wait-issue: needs:hardware 존재 판정 실패 — 라벨 없이 발행한다(손으로 붙일 것): ${hw_err:-exit $hw_rc}" >&2
    hw_missing=1
  fi
fi

# 첫 단계 라벨 — BoDAT 만(그 레포의 `lib/stage_labels.rb` 가 SSOT, 결정 5). 열린 `[dev]` 줄이 있으면 `dev 검증 대기`,
# 없거나 전부 머지 전에 이 PR 에서 통과 꼬리표를 받았으면(#693) `승격 대기`. create 에 섞지 않고 발행 뒤 따로 붙인다 — 없는 라벨 하나가 create 를 실패시켜 3단 사다리로
# `deploy-wait` 까지 잃게 하지 않는다(needs:hardware 와 같은 이유). 다른 레포는 단계 라벨이 없다.
stage=
if [ "$(printf '%s' "${repo##*/}" | tr '[:upper:]' '[:lower:]')" = bodat ]; then
  if grep -E '^[[:space:]]*- \[ \] (\[[^]]*\] *)*\[dev\]' "$items" \
     | grep -qvE "\{판정 통과 · PR#$pr [0-9a-f]{7,40} · [0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\}[[:space:]]*\$"; then stage='dev 검증 대기'; else stage='승격 대기'; fi
fi
extra_missing=0 # 단계 라벨·에픽 sub-issue 연결 실패 → exit 3

# `<VERIFY_URL_NOTE>` 값(BoDAT Tailscale 안내 산문, 2줄) — 파일로 넘겨야 awk -v 가
# 개행을 그대로 받는다(-v 인자에 리터럴 개행을 직접 넣으면 "newline in string" 파싱 실패).
verify_note_file="$tmp/verify-note.md"
if [ "$show_verify_note" = 1 ]; then
  cat > "$verify_note_file" <<'EOF'
 (prod 베이스 URL — 담당자·e2e-test 참고용. **크롬이 실제로 여는 주소를 적어라** — BoDAT 은 `http://100.65.53.51:3000`(Tailscale)이고 `bodat.local`·LAN IP 는 크롬에서만 안 열린다: BoDAT `hotfix` 5절.)
레포가 dev 스테이지를 두는 경우 상세 검증은 배포 전에 그쪽에서 먼저 수행된다.
EOF
else
  : > "$verify_note_file"
fi

# 본문 — 템플릿 placeholder 치환(줄 전체 placeholder 는 파일 내용으로, 인라인은 문자열로)
body="$tmp/body.md"
awk -v pr="$pr" -v sha="$sha" -v url="$verify_url" -v notef="$verify_note_file" -v cmd="$deploy_cmd" \
    -v lane_note="$lane_note" -v sumf="$summary_file" -v itemf="$items" '
  function rep(s, from, to,   i) {
    while ((i = index(s, from)) > 0) s = substr(s, 1, i - 1) to substr(s, i + length(from))
    return s
  }
  function dump(f,   l) { while ((getline l < f) > 0) print l; close(f) }
  function slurp(f,   l, s) {
    while ((getline l < f) > 0) s = (s == "" ? l : s "\n" l)
    close(f); return s
  }
  BEGIN { vnote = slurp(notef) }
  {
    if ($0 == "<SUMMARY>")     { dump(sumf);  next }
    if ($0 == "<LIVE_CHECKS>") { dump(itemf); next }
    line = $0
    line = rep(line, "<PR>", pr)
    line = rep(line, "<SHA>", sha)
    line = rep(line, "<VERIFY_URL_NOTE>", vnote)
    line = rep(line, "<VERIFY_URL>", url)
    line = rep(line, "<DEPLOY_CMD>", cmd)
    line = rep(line, "<LANE_NOTE>", lane_note)
    line = rep(line, "<SUMMARY>", "")
    line = rep(line, "<LIVE_CHECKS>", "")
    print line
  }
' "$template" > "$body"
if [ -n "$epic" ]; then
  { printf 'Epic #%s\n\n' "$epic"; cat "$body"; } > "$tmp/body-epic.md" && mv "$tmp/body-epic.md" "$body"
fi

title="배포 대기: PR #$pr — $title_sum"
[ "$promo_only" = 1 ] && title="$title (승격만)"

create() {
  if [ "$1" = with-labels ]; then
    gh issue create --repo "$repo" --title "$title" --body-file "$body" "${labels[@]}" 2>"$tmp/err"
  else
    gh issue create --repo "$repo" --title "$title" --body-file "$body" 2>"$tmp/err"
  fi
}

# ⑶ 발행 + 라벨 부재 3단 사다리
labels_ok=1
out=$(create with-labels) || {
  if grep -qi 'not found' "$tmp/err"; then
    "$here/setup-labels.sh" "$repo" >/dev/null 2>&1
    out=$(create with-labels) || out=
  else
    out=
  fi
  if [ -z "$out" ]; then
    labels_ok=0
    out=$(create no-labels) || {
      echo "deploy-wait-issue: 이슈 발행 실패 — $(tail -1 "$tmp/err")" >&2
      exit 1
    }
  fi
}

num=$(printf '%s\n' "$out" | tr -d ' ' | sed -n 's#.*/issues/\([0-9][0-9]*\)$#\1#p' | tail -1)
case "$num" in
  ''|*[!0-9]*) echo "deploy-wait-issue: 발행 결과에서 이슈 번호를 못 읽었다: $out" >&2; exit 1 ;;
esac

rc=0
# ⑷ 라벨 readback — 폴백 건은 제외(#223)
if [ "$labels_ok" = 1 ]; then
  got=$(gh issue view "$num" --repo "$repo" --json labels -q '.labels[].name' 2>/dev/null)
  if ! printf '%s\n' "$got" | grep -qx 'deploy-wait'; then
    gh issue edit "$num" --repo "$repo" --add-label deploy-wait >/dev/null 2>&1 || true
    got=$(gh issue view "$num" --repo "$repo" --json labels -q '.labels[].name' 2>/dev/null)
    printf '%s\n' "$got" | grep -qx 'deploy-wait' \
      || { echo "deploy-wait-issue: deploy-wait 라벨 부착 실패 — #$num" >&2; rc=2; }
  fi
  # needs:hardware 도 같은 보강 1회 — 붙이려 했는데 안 붙었으면 조용히 넘기지 않는다(#570)
  if [ "$hw_expected" = 1 ] && ! printf '%s\n' "$got" | grep -qx 'needs:hardware'; then
    gh issue edit "$num" --repo "$repo" --add-label needs:hardware >/dev/null 2>&1 || true
    got=$(gh issue view "$num" --repo "$repo" --json labels -q '.labels[].name' 2>/dev/null)
    printf '%s\n' "$got" | grep -qx 'needs:hardware' \
      || { echo "deploy-wait-issue: needs:hardware 라벨 부착 실패 — #$num (손으로 붙일 것)" >&2; hw_missing=1; }
  fi
  if [ -n "$stage" ]; then
    st_err=$(gh issue edit "$num" --repo "$repo" --add-label "$stage" 2>&1 >/dev/null) \
      || { echo "deploy-wait-issue: 단계 라벨 '$stage' 부착 실패 — #$num (손으로 붙일 것): $(printf '%s\n' "$st_err" | tail -1)" >&2; extra_missing=1; }
  fi
else
  echo "deploy-wait-issue: 라벨 없이 발행됨(재시도 소진) — #$num" >&2
  [ -n "$stage" ] && echo "deploy-wait-issue: 단계 라벨 '$stage' 도 없다 — deploy-wait 복구 때 함께 붙일 것 — #$num" >&2
  rc=2
fi

# 에픽 sub-issue 연결 — 본문 첫 줄 `Epic #N` 은 루프가 읽는 규약, sub-issue 는 에픽 화면의 진행 표시다(BoDAT 결정 8)
if [ -n "$epic" ]; then
  iid=$(gh api "repos/$repo/issues/$num" --jq .id 2>/dev/null)
  case "$iid" in
    ''|*[!0-9]*) false ;;
    *) sub_err=$(gh api -X POST "repos/$repo/issues/$epic/sub_issues" -F "sub_issue_id=$iid" 2>&1 >/dev/null) ;;
  esac || { echo "deploy-wait-issue: 에픽 #$epic sub-issue 연결 실패 — #$num (손으로 이을 것): $(printf '%s\n' "${sub_err:-}" | tail -1)" >&2; extra_missing=1; }
fi

# ⑸ PR 마커 — 폴백 건에서도 반드시 남긴다(티켓은 있는데 아무도 모르는 상태 방지)
gh pr comment "$pr" --repo "$repo" --body "배포 대기: #$num" >/dev/null 2>&1 || {
  echo "deploy-wait-issue: PR 마커 실패 — PR #$pr (배포 대기: #$num)" >&2
  rc=2
}

# needs:hardware 만 빠진 건은 exit 3 — deploy-wait·마커 실패(2)와 복구 절차가 달라 섞지 않는다(#570).
# 둘 다면 2 가 이긴다(3단 복구가 더 무겁고, 그 안에서 라벨을 다시 읽는다).
[ "$rc" = 0 ] && { [ "$hw_missing" = 1 ] || [ "$extra_missing" = 1 ] || [ "$inherit_failed" = 1 ]; } && rc=3

printf '%s\n' "$num"
exit "$rc"
