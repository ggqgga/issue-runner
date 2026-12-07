#!/usr/bin/env bash
# deploy-wait-issue.sh 픽스처 테스트 — 네트워크 무접속(gh 는 PATH 스텁), 기대값은 손으로.
#
# #446: closeout 4단계와 full-cycle §7 이 각자 산문으로 밟던 배포 대기 이슈 발행을 한 자리로
# 접은 스크립트의 SSOT 테스트다. 이 스크립트가 내는 **제목·절 이름·`없음`·`(승격만)` 은
# deploy-cycle · hotfix 이 읽는 파싱 계약**이라, 여기 단언들이 그 계약의 회귀 가드다.
# 무는 것:
#   ⑴ 제목 형태 `배포 대기: PR #<pr> — <요약>` · 항목 0이면 ` (승격만)` 접미
#   ⑵ 본문에 `## 검증 URL` · `## 라이브/하드웨어 검증 항목` 절이 그대로 있고 placeholder
#      6개가 남김없이 치환된다
#   ⑶ 산문 항목은 **발행 전** exit 65 (gh 를 한 번도 부르지 않는다 — 잃은 것 없음)
#   ⑷ `needs:hardware` 는 레포에 라벨이 있을 때만 붙는다(없는 라벨 하나가 create 를 통째로
#      죽여 `deploy-wait` 까지 잃게 하지 않는다)
#   ⑸ 라벨 부재 3단 사다리: setup-labels 1회 + 재시도 1회 → 무라벨 발행(exit 2) + readback
#      제외(#223) + PR 마커는 그래도 남는다
#   ⑹ 발행 자체 실패는 exit 1·무출력
#
# bats 미도입 레포라 다른 scripts/tests/*.test.sh 와 같은 순수 bash assert 관행을 따른다.
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
SUT="$DIR/deploy-wait-issue.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/stub"

# gh 스텁 — 호출을 기록하고 `issue create` 의 본문을 $DW_BODY 로 떠 둔다.
#   DW_CREATE=ok|labelfail|labelfail2|allfail · DW_HWLABEL=1 이면 레포에 needs:hardware 있음
#   (정확 조회 200) · 비우면 404 · `err` 면 비-404 실패(네트워크) — #570
cat > "$tmp/stub/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DW_CALLS"
case "$*" in
  *"api repos/"*"/labels/needs:hardware"*)
    case "${DW_HWLABEL:-0}" in
      1)   echo '{"name":"needs:hardware"}'; exit 0 ;;
      err) echo "gh: error connecting to api.github.com" >&2; exit 1 ;;
      *)   echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    esac ;;
  *"issue create"*)
    prev=""
    for a in "$@"; do
      [ "$prev" = "--body-file" ] && cp "$a" "$DW_BODY"
      [ "$prev" = "--title" ] && printf '%s\n' "$a" > "$DW_TITLE"
      prev=$a
    done
    n=$(grep -c 'issue create' "$DW_CALLS")
    case "${DW_CREATE:-ok}" in
      labelfail)  [ "$n" = 1 ] && { echo "could not add label: 'deploy-wait' not found" >&2; exit 1; } ;;
      labelfail2) case "$*" in *--label*) echo "could not add label: 'deploy-wait' not found" >&2; exit 1 ;; esac ;;
      allfail)    echo "HTTP 502" >&2; exit 1 ;;
    esac
    echo "https://github.com/ggqgga/BodaT/issues/${DW_NEW:-5200}"; exit 0 ;;
  *"api repos/"*"/issues/"*"--jq .id"*) echo 987654; exit 0 ;;
  *"api -X POST repos/"*"/sub_issues"*) [ "${DW_SUBFAIL:-0}" = 1 ] && exit 1; echo '{}'; exit 0 ;;
  *"issue view"*"--json labels"*) printf '%s\n' "${DW_READBACK:-deploy-wait}"; exit 0 ;;
  *"issue view"*"--json body,labels"*) cat "$DW_PARENT"; exit 0 ;;
  *"issue edit"*"--add-label 승격 대기"*|*"issue edit"*"--add-label dev 검증 대기"*) [ "${DW_STAGEFAIL:-0}" = 1 ] && { echo "label not found" >&2; exit 1; }; exit 0 ;;
  *"issue edit"*|*"pr comment"*|*"label create"*|*"repo edit"*) exit 0 ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/stub/gh"

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }

printf '주석 한 줄 고침. 관찰 가능한 변화 없음.\n' > "$tmp/summary.md"
printf -- '- [ ] [dev] /pcs 에 워커 카드가 렌더된다\n- [ ] [칸 ③] TEST 워커 프로필 #18 드라이런 (dev 불가: 실장비)\n' > "$tmp/items.md"
printf '없음\n' > "$tmp/none.md"
printf '없음. 주석 13줄이 전부다 — 관찰 가능한 변화가 없다.\n' > "$tmp/prose.md"
printf '{"body":"Epic #4962","labels":[{"name":"P0"}]}\n' > "$tmp/parent.json"

# run <items> [추가 인자...] — OUT/RC/CALLS/BODY/TITLE 을 채운다.
run() {
  items=$1; shift
  : > "$tmp/calls.log"; : > "$tmp/body.out"; : > "$tmp/title.out"
  OUT=$(DW_CALLS="$tmp/calls.log" DW_BODY="$tmp/body.out" DW_TITLE="$tmp/title.out" \
        DW_PARENT="${DW_PARENT_OVERRIDE:-$tmp/parent.json}" PATH="$tmp/stub:$PATH" \
        bash "$SUT" ggqgga/BodaT 5300 --sha abc1234 --title "워커 카드 렌더 수정" \
        --summary-file "$tmp/summary.md" --items-file "$items" \
        --verify-url "http://100.65.53.51:3000" "$@" 2>"$tmp/err.log")
  RC=$?
  CALLS=$(cat "$tmp/calls.log"); BODY=$(cat "$tmp/body.out"); TITLE=$(cat "$tmp/title.out")
  ERR=$(cat "$tmp/err.log")
}

echo "── 제목·본문 파싱 계약 ───────────────────────────────────────────"

# ① 항목 있음 — 제목에 `(승격만)` 이 붙지 않는다
run "$tmp/items.md"
[ "$RC" = 0 ] && [ "$OUT" = "5200" ] && ok || bad "① rc=$RC out=[$OUT] err=[$ERR]"
[ "$TITLE" = "배포 대기: PR #5300 — 워커 카드 렌더 수정" ] \
  && ok || bad "① 제목 계약 위반: [$TITLE]"

# ② 본문 — 두 절 이름이 살아 있고 placeholder 가 남김없이 치환된다
printf '%s\n' "$BODY" | grep -qx '## 검증 URL' && ok || bad "② 본문에 '## 검증 URL' 절이 없다(deploy-cycle 파싱 계약)"
printf '%s\n' "$BODY" | grep -qx '## 라이브/하드웨어 검증 항목' && ok \
  || bad "② 본문에 '## 라이브/하드웨어 검증 항목' 절이 없다(deploy-cycle 파싱 계약)"
for ph in '<PR>' '<SHA>' '<SUMMARY>' '<DEPLOY_CMD>' '<LIVE_CHECKS>' '<VERIFY_URL>'; do
  printf '%s\n' "$BODY" | grep -qF "$ph" && bad "② placeholder 미치환: $ph" || ok
done
printf '%s\n' "$BODY" | grep -qF 'PR #5300 머지됨 (HEAD abc1234)' && ok || bad "② PR·SHA 치환 실패"
printf '%s\n' "$BODY" | grep -qF -- '- [ ] [칸 ③] TEST 워커 프로필 #18 드라이런 (dev 불가: 실장비)' && ok \
  || bad "② 항목이 본문에 그대로 실리지 않았다(표식 유실 = 표식 판별 붕괴)"
printf '%s\n' "$BODY" | grep -qF '주석 한 줄 고침' && ok || bad "② 요약이 본문에 없다"

# ③ 항목 `없음` → `(승격만)` 접미 + 본문 절에 `없음`
run "$tmp/none.md"
[ "$TITLE" = "배포 대기: PR #5300 — 워커 카드 렌더 수정 (승격만)" ] \
  && ok || bad "③ (승격만) 접미 계약 위반: [$TITLE]"
printf '%s\n' "$BODY" | grep -qx '없음' && ok || bad "③ 본문 항목 절이 `없음` 이 아니다"

# ④ 산문 항목 → 발행 전 exit 65, gh 호출 0회(잃은 것 없음 — 고쳐서 다시 부르면 된다)
run "$tmp/prose.md"
{ [ "$RC" = 65 ] && [ -z "$OUT" ] && [ -z "$CALLS" ]; } && ok \
  || bad "④ 산문 항목 rc=$RC out=[$OUT] calls=[$CALLS] (기대 65·무출력·gh 0회)"

# ④b BoDAT 레포 + 표식 없는 줄 → 발행 전 exit 65, gh 호출 0회, stderr 에 첫 위반 줄·허용 표식 (결정 18)
printf -- '- [ ] [dev] 표식 있는 줄\n- [ ] 표식 없는 줄\n' > "$tmp/unmarked.md"
run "$tmp/unmarked.md"
{ [ "$RC" = 65 ] && [ -z "$OUT" ] && [ -z "$CALLS" ]; } && ok \
  || bad "④b BoDAT 표식 없음 rc=$RC out=[$OUT] calls=[$CALLS] (기대 65·무출력·gh 0회)"
printf '%s\n' "$ERR" | grep -qF '표식 없는 줄' && printf '%s\n' "$ERR" | grep -qF '[건님]' && ok \
  || bad "④b stderr 에 첫 위반 줄·허용 표식이 없다: [$ERR]"
# ④c BoDAT + `[기계]` 이유 없음 → 발행 전 exit 65, gh 0회 (결정 18 — dev 불가 이유)
printf -- '- [ ] [dev] 정상\n- [ ] [기계] 운영 DB 줄 수 확인\n' > "$tmp/noreason.md"
run "$tmp/noreason.md"
{ [ "$RC" = 65 ] && [ -z "$OUT" ] && [ -z "$CALLS" ]; } && ok \
  || bad "④c [기계] 이유 없음 rc=$RC out=[$OUT] calls=[$CALLS] (기대 65·무출력·gh 0회)"
printf '%s\n' "$ERR" | grep -qF '운영 DB 줄 수 확인' && printf '%s\n' "$ERR" | grep -qF 'dev 불가' && ok \
  || bad "④c stderr 에 첫 위반 줄·규칙이 없다: [$ERR]"
# 이유 있는 [기계] · 운영 화면 줄의 새 형식(#643) · [칸 ③] [dev] 는 통과
printf -- '- [ ] [기계] 운영 DB 줄 수 (dev 불가: 운영 DB 줄 수)\n- [ ] [기계] 배포 뒤 운영 프로필 화면(/profiles)에서 카드 확인 (dev 불가: 운영 화면)\n- [ ] [칸 ③] [dev] 복합\n' > "$tmp/reason-ok.md"
run "$tmp/reason-ok.md"
[ "$RC" = 0 ] && ok || bad "④c 이유 있는 [기계]·운영 화면 줄 rc=$RC err=[$ERR]"
# ④d BoDAT + 담당자 표식 [상원] → 발행 전 exit 65, gh 0회, stderr 에 새 형식 안내 (#643 — 담당자 표식은 테스트 이슈에서만)
printf -- '- [ ] [dev] 정상\n- [ ] [상원] 배포 뒤 운영 화면 확인\n' > "$tmp/person.md"
run "$tmp/person.md"
{ [ "$RC" = 65 ] && [ -z "$OUT" ] && [ -z "$CALLS" ]; } && ok \
  || bad "④d [상원] 표식 rc=$RC out=[$OUT] calls=[$CALLS] (기대 65·무출력·gh 0회)"
printf '%s\n' "$ERR" | grep -qF '배포 뒤 운영 화면 확인' && ok \
  || bad "④d stderr 에 첫 위반 줄이 없다: [$ERR]"
# 다른 표식이 앞에 와도 통과(`[칸 ③] [dev]`) · BoDAT 아닌 레포는 표식 없어도 통과
printf -- '- [ ] [칸 ③] [dev] 복합 표식\n- [x] [dev] 밟힌 줄\n' > "$tmp/multi.md"
run "$tmp/multi.md"
[ "$RC" = 0 ] && ok || bad "④b 복합 표식 rc=$RC err=[$ERR]"
: > "$tmp/calls.log"
OUT=$(DW_CALLS="$tmp/calls.log" DW_BODY="$tmp/body.out" DW_TITLE="$tmp/title.out" DW_PARENT="$tmp/parent.json" \
      PATH="$tmp/stub:$PATH" bash "$SUT" ggqgga/BoDAC 5300 --sha abc1234 --title "x" \
      --summary-file "$tmp/summary.md" --items-file "$tmp/unmarked.md" 2>/dev/null); RC=$?
[ "$RC" = 0 ] && ok || bad "④b BoDAC 는 표식 없어도 통과해야 한다 rc=$RC"
grep -qE 'add-label (dev 검증 대기|승격 대기)' "$tmp/calls.log" && bad "④b BoDAC 에 BoDAT 단계 라벨을 붙였다" || ok
: > "$tmp/calls.log"
OUT=$(DW_CALLS="$tmp/calls.log" DW_BODY="$tmp/body.out" DW_TITLE="$tmp/title.out" DW_PARENT="$tmp/parent.json" \
      PATH="$tmp/stub:$PATH" bash "$SUT" ggqgga/BoDAC 5300 --sha abc1234 --title "x" \
      --summary-file "$tmp/summary.md" --items-file "$tmp/person.md" 2>/dev/null); RC=$?
[ "$RC" = 0 ] && ok || bad "④d BoDAC 는 [상원] 줄이 있어도 그대로 통과해야 한다 rc=$RC"

echo "── 템플릿 치환(#484) ────────────────────────────────────────────"

# ⑮ --lane closeout(기본) → 배경 절 레인 문구가 그대로 치환된다
run "$tmp/items.md"
printf '%s\n' "$BODY" | grep -qF 'closeout 4단계 → deploy-cycle 레인' && ok \
  || bad "⑮ closeout 레인 문구 치환 실패"

# ⑯ --lane full-cycle → 배경 절 레인 문구가 사람 게이트 문구로 바뀐다
run "$tmp/items.md" --lane full-cycle
printf '%s\n' "$BODY" | grep -qF '사람 세션 full-cycle — 사람 게이트' && ok \
  || bad "⑯ full-cycle 레인 문구 치환 실패"

# ⑰ --deploy-cmd 값 양끝 백틱은 벗겨지고 템플릿이 한 번만 감싼다(이중 방지)
run "$tmp/items.md" --deploy-cmd '`custom deploy`'
printf '%s\n' "$BODY" | grep -qF '`custom deploy`' && ok || bad "⑰ deploy-cmd 값이 본문에 없다"
printf '%s\n' "$BODY" | grep -qF '``custom deploy``' \
  && bad "⑰ deploy-cmd 백틱이 이중으로 감싸졌다" || ok

# ⑱ --verify-url 없음 → BoDAT 안내 산문 없이 값만 남는다
run "$tmp/items.md" --verify-url "없음"
printf '%s\n' "$BODY" | grep -qx '없음' && ok || bad "⑱ verify-url 값(없음)이 본문에 없다"
printf '%s\n' "$BODY" | grep -qF 'prod 베이스 URL' \
  && bad "⑱ verify-url 없음인데 안내 산문이 남았다" || ok

echo "── 라벨 ─────────────────────────────────────────────────────────"

# ⑤ 기본 라벨은 deploy-wait 하나
run "$tmp/items.md"
printf '%s\n' "$CALLS" | grep -q 'issue create.*--label deploy-wait' && ok || bad "⑤ deploy-wait 라벨이 없다"
printf '%s\n' "$CALLS" | grep -q 'needs-human' && bad "⑤ needs-human 을 붙였다 (#243 위반)" || ok

# ⑥ --lane full-cycle → full-cycle 라벨 · --parent-issue → P 상속(P0)
run "$tmp/items.md" --lane full-cycle --parent-issue 4979
printf '%s\n' "$CALLS" | grep -q 'issue create.*--label full-cycle' && ok || bad "⑥ 레인 라벨(full-cycle) 없음"
printf '%s\n' "$CALLS" | grep -q 'issue create.*--label P0' && ok || bad "⑥ 부모 P0 상속 실패"

# ⑦ --hardware 이고 레포에 라벨이 있을 때만 needs:hardware
DW_HWLABEL=1 run "$tmp/items.md" --hardware
printf '%s\n' "$CALLS" | grep -q 'issue create.*--label needs:hardware' && ok || bad "⑦ 라벨이 있는데 needs:hardware 미부착"
run "$tmp/items.md" --hardware
printf '%s\n' "$CALLS" | grep -q 'issue create.*needs:hardware' \
  && bad "⑦ 레포에 없는 needs:hardware 를 붙였다(create 통째 실패 위험)" || ok
[ "$RC" = 0 ] && ok || bad "⑦ 404(정말 없음)는 종전대로 생략 + exit 0 이어야 한다 (rc=$RC)"

# ⑦-b (#570) 존재 판정이 404 가 아닌 실패면 "없음" 이 아니다 — 이슈는 발행하되 needs:hardware
#    만 빼고 exit 3 + stderr 사유(2 는 deploy-wait·마커 실패 전용 — 복구 절차가 달라 섞지 않는다).
#    종전엔 목록 조회 실패가 2>/dev/null 에 삼켜져 exit 0 으로 조용히 빠졌다(BoDAT #5341·#5344·#5360).
DW_HWLABEL=err run "$tmp/items.md" --hardware
{ [ "$RC" = 3 ] && [ "$OUT" = "5200" ]; } && ok || bad "⑦-b 판정 실패 rc=$RC out=[$OUT] (기대 3·번호 출력)"
printf '%s\n' "$CALLS" | grep -q 'issue create.*needs:hardware' \
  && bad "⑦-b 판정 실패인데 needs:hardware 를 붙였다(create 통째 실패 위험)" || ok
printf '%s\n' "$ERR" | grep -q '존재 판정 실패' && ok || bad "⑦-b stderr 에 판정 실패 사유가 없다"
printf '%s\n' "$CALLS" | grep -q 'label list' && bad "⑦-b 목록 조회(--limit 상한)가 남아 있다" || ok

# ⑦-c (#570) 붙이려 했는데 readback 에 없으면 보강 1회, 그래도 없으면 exit 3
DW_HWLABEL=1 DW_READBACK="deploy-wait" run "$tmp/items.md" --hardware
printf '%s\n' "$CALLS" | grep -q 'issue edit 5200 .*--add-label needs:hardware' && ok \
  || bad "⑦-c 라벨 보강(--add-label needs:hardware) 없음"
[ "$RC" = 3 ] && ok || bad "⑦-c 보강 뒤에도 없는데 rc=$RC (기대 3)"

# ⑦-d (#570) deploy-wait 도 needs:hardware 도 못 붙었으면 2 가 이긴다(3단 복구가 라벨을 다시 읽는다)
DW_HWLABEL=1 DW_READBACK="P1" run "$tmp/items.md" --hardware
[ "$RC" = 2 ] && ok || bad "⑦-d 둘 다 실패인데 rc=$RC (기대 2)"

# ⑲ BoDAT 첫 단계 라벨(발행 뒤 따로) · 부모 에픽이면 본문 첫 줄 `Epic #N` + sub-issue — 연결 실패는 exit 3
run "$tmp/items.md" --parent-issue 4979
printf '%s\n' "$CALLS" | grep -q 'issue create.*dev 검증 대기' && bad "⑲ 단계 라벨을 create 에 섞었다(없는 라벨이 사다리를 태운다)" || ok
printf '%s\n' "$CALLS" | grep -qF 'issue edit 5200 --repo ggqgga/BodaT --add-label dev 검증 대기' && ok || bad "⑲ 열린 [dev] 줄인데 dev 검증 대기 없음"
[ "$(printf '%s\n' "$BODY" | head -1)" = "Epic #4962" ] && ok || bad "⑲ 본문 첫 줄이 Epic #4962 가 아니다: [$(printf '%s\n' "$BODY" | head -1)]"
printf '%s\n' "$CALLS" | grep -qF 'api -X POST repos/ggqgga/BodaT/issues/4962/sub_issues -F sub_issue_id=987654' && ok || bad "⑲ sub-issue 연결 없음"
[ "$RC" = 0 ] && ok || bad "⑲ rc=$RC err=[$ERR]"
run "$tmp/none.md"
printf '%s\n' "$CALLS" | grep -qF -- '--add-label 승격 대기' && ok || bad "⑲ [dev] 줄이 없는데 승격 대기 없음"
# #693 PR 에서 통과 꼬리표를 받은 [dev] 줄뿐이면 승격 대기(꼬리표는 본문에 그대로) · 다른 PR 꼬리표가 섞이면 dev 검증 대기
TAGGED='- [ ] [dev] 워커 회차 {판정 통과 · PR#5300 0123abcd · 12-07 10:00}'
printf '%s\n' "$TAGGED" > "$tmp/tagged.md"
run "$tmp/tagged.md"
{ printf '%s\n' "$CALLS" | grep -qF -- '--add-label 승격 대기' && printf '%s\n' "$BODY" | grep -qxF -- "$TAGGED"; } && ok \
  || bad "⑲ 통과 꼬리표 줄뿐인데 승격 대기·꼬리표 이관이 아니다: [$CALLS]"
printf -- '- [ ] [dev] 다른 줄 {판정 통과 · PR#530 0123abcd · 12-07 10:00}\n' >> "$tmp/tagged.md"
run "$tmp/tagged.md"
printf '%s\n' "$CALLS" | grep -qF -- '--add-label dev 검증 대기' && ok || bad "⑲ 다른 PR 의 통과인데 dev 검증 대기가 아니다"
printf '{"body":"x","labels":[{"name":"P0"}]}\n' > "$tmp/parent-noepic.json"
DW_PARENT_OVERRIDE="$tmp/parent-noepic.json" run "$tmp/items.md" --parent-issue 4979 --priority P1
{ [ "$RC" = 0 ] && [ "$(printf '%s\n' "$BODY" | head -1)" != "Epic #-" ] && ! printf '%s\n' "$CALLS" | grep -q 'sub_issues'; } && ok \
  || bad "⑲ 에픽 없는 부모 rc=$RC 첫 줄=[$(printf '%s\n' "$BODY" | head -1)]"
{ printf '%s\n' "$CALLS" | grep -q 'issue create.*--label P1' && ! printf '%s\n' "$CALLS" | grep -q 'issue create.*--label P0'; } && ok \
  || bad "⑲ 명시한 --priority P1 이 부모 P0 에 덮였다"
printf '{"body":"x","labels":[]}\n' > "$tmp/parent-p2.json"
DW_PARENT_OVERRIDE="$tmp/parent-p2.json" run "$tmp/items.md" --parent-issue 4979
printf '%s\n' "$CALLS" | grep -q 'issue create.*--label P2' && ok || bad "⑲ 상속한 기본 P2 가 라벨에서 빠졌다(#686)"
DW_SUBFAIL=1 run "$tmp/items.md" --parent-issue 4979
{ [ "$RC" = 3 ] && [ "$OUT" = 5200 ] && printf '%s\n' "$ERR" | grep -q 'sub-issue 연결 실패'; } && ok || bad "⑲ 연결 실패 rc=$RC out=[$OUT] (기대 3·번호) err=[$ERR]"
DW_STAGEFAIL=1 run "$tmp/items.md"
{ [ "$RC" = 3 ] && printf '%s\n' "$ERR" | grep -q '단계 라벨'; } && ok || bad "⑲ 단계 라벨 실패 rc=$RC (기대 3) err=[$ERR]"
DW_PARENT_OVERRIDE="$tmp/nonexistent.json" run "$tmp/items.md" --parent-issue 4979
{ [ "$RC" = 3 ] && ! printf '%s\n' "$CALLS" | grep -q 'sub_issues' && printf '%s\n' "$ERR" | grep -q '상속 실패'; } && ok \
  || bad "⑲ 상속 실패 rc=$RC (기대 3) err=[$ERR]"

echo "── 라벨 부재 3단 사다리 ──────────────────────────────────────────"

# ⑧ 1회차 not found → setup-labels 1회 + 재시도 1회로 복구
DW_CREATE=labelfail run "$tmp/items.md"
[ "$RC" = 0 ] && [ "$OUT" = "5200" ] && ok || bad "⑧ rc=$RC out=[$OUT] (기대 0·5200)"
[ "$(printf '%s\n' "$CALLS" | grep -c 'issue create')" = 2 ] \
  && ok || bad "⑧ create 호출 $(printf '%s\n' "$CALLS" | grep -c 'issue create')회 (기대 2)"
printf '%s\n' "$CALLS" | grep -q 'label create' && ok || bad "⑧ setup-labels.sh 미호출"

# ⑨ 재시도도 실패 → 무라벨 발행 + exit 2 + readback 제외(#223) + PR 마커 유지
DW_CREATE=labelfail2 run "$tmp/items.md"
{ [ "$RC" = 2 ] && [ "$OUT" = "5200" ]; } && ok || bad "⑨ rc=$RC out=[$OUT] (기대 2·번호 출력)"
printf '%s\n' "$CALLS" | grep -q 'issue create --repo ggqgga/BodaT --title [^-]*--body-file [^ ]*$' \
  && ok || bad "⑨ 무라벨 create 가 없다"
printf '%s\n' "$CALLS" | grep -q 'issue view.*--json labels' \
  && bad "⑨ 폴백 건인데 라벨 readback 을 불렀다 (#223)" || ok
printf '%s\n' "$CALLS" | grep -qF -- '--body 배포 대기: #5200' && ok \
  || bad "⑨ 폴백 건에 PR 마커가 없다(티켓은 있는데 아무도 모르는 상태)"

# ⑩ readback 에 deploy-wait 이 없으면 보강한다
DW_READBACK="P1" run "$tmp/items.md"
printf '%s\n' "$CALLS" | grep -q 'issue edit 5200 .*--add-label deploy-wait' && ok \
  || bad "⑩ 라벨 보강(--add-label deploy-wait) 없음"

# ⑪ 발행 자체 실패 → exit 1·무출력
DW_CREATE=allfail run "$tmp/items.md"
{ [ "$RC" = 1 ] && [ -z "$OUT" ]; } && ok || bad "⑪ rc=$RC out=[$OUT] (기대 1·무출력)"

# ⑫ 유효 항목 + 산문 한 줄이 섞이면 발행하지 않는다 (#467 P2-1). 총수만 세던 검사는
#    이걸 통과시켜 그 산문 줄이 이슈에 실렸고, 5단계 집계는 체크박스가 아니라 무시했다 —
#    밟아야 할 것이 원장에서 조용히 사라지는 형상.
printf -- '- [ ] /pcs 렌더 확인\n주석 13줄이 전부라 관찰 가능한 변화가 없다.\n' > "$tmp/mixed.md"
run "$tmp/mixed.md"
{ [ "$RC" = 65 ] && [ -z "$CALLS" ]; } && ok \
  || bad "⑫ 혼합(항목+산문) rc=$RC calls=[$CALLS] (기대 65·gh 0회)"
printf '%s\n' "$ERR" | grep -q '첫 위반 줄' && ok || bad "⑫ 위반 줄이 stderr 에 없다"

# ⑬ 전부 유효한 체크박스면 통과한다(위 검사가 정상 항목을 막지 않는다).
printf -- '- [ ] [dev] a\n- [x] [기계] 이미 밟음 (dev 불가: prod 줄 수)\n- [ ] [칸 ③] 실장비 (dev 불가: 실장비)\n' > "$tmp/allbox.md"
run "$tmp/allbox.md"
[ "$RC" = 0 ] && ok || bad "⑬ 정상 체크박스 목록 rc=$RC err=[$ERR]"

# ⑭ 값 옵션이 마지막에 오면 무한루프가 아니라 즉시 usage 64 (#467 P2-3)
for flag in --sha --summary-file --items-file --title --lane --verify-url --priority --template; do
  PATH="$tmp/stub:$PATH" bash "$SUT" ggqgga/BodaT 5300 "$flag" >/dev/null 2>&1
  rc=$?
  [ "$rc" = 64 ] && ok || bad "⑭ $flag 값 누락 exit $rc (기대 64)"
done

echo "── 계약(usage·실행비트) ──────────────────────────────────────────"

# ⑫ 필수 인자 누락 → usage exit 64
PATH="$tmp/stub:$PATH" bash "$SUT" ggqgga/BodaT 5300 --sha abc >/dev/null 2>&1; rc=$?
[ "$rc" = 64 ] && ok || bad "⑫ 인자 누락 exit $rc (기대 64)"

# ⑬ 실행 비트 — closeout 4단계·full-cycle §7 이 직접 exec 한다(PR#173 함정)
[ -x "$SUT" ] && ok || bad "⑬ deploy-wait-issue.sh 실행 비트 없음"

echo "deploy-wait-issue.test: pass=$pass fail=$fail"
[ "$fail" = 0 ]
