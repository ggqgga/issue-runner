#!/usr/bin/env bash
# epic-sweep.sh — leaf 가 **전부 닫힌** 에픽을 닫는다 (#258, closeout ① Reconcile).
#
# 사용: epic-sweep.sh [--repos-file <경로>] [--repo <owner/repo>]... [--dry-run]
#   스코프: `--repo` 가 있으면 그것들, 없으면 `--repos-file`(기본 `$PWD/.loop/repos`).
#           둘 다 없으면 usage exit 64 — `loop-status.sh` 와 **같은 규약**.
#   환경변수: EPIC_LIST_LIMIT(기본 100) · EPIC_SEARCH_PER_PAGE(기본 100) · EPIC_OPEN_LIMIT(기본 500)
#             — 테스트가 상한 도달 경로를 100건짜리 픽스처 없이 재현하려고 열어 둔 값이다
#               (운영에서 내리는 값이 아니다 — 내리면 그만큼 잘리고, 잘림은 warn 으로 드러난다).
#               EPIC_OPEN_LIMIT 은 두 겹 가드 ⓑ 의 열린 이슈 전체 목록 상한(gh 가 페이지를 넘겨 채운다).
#             EPIC_CLOSE_RETRIES(기본 3) · EPIC_CLOSE_RETRY_SLEEP(기본 10, 초)
#             — close 의 같은 틱 재시도(아래 "멱등" 절). 테스트는 sleep 0 으로 돌린다.
#               기본 창은 3회·간격 10초(≈20초 대기) — "코멘트 직후 close 실패" 의 가장 흔한 원인이
#               연속 쓰기 뒤 secondary rate limit 이라 2초 간격으로는 창이 닿지 않는다. 더 길게
#               잡지 않는 이유: 이 대기는 closeout 틱 전체를 세운다.
#
# 왜 있나: 에픽 이슈는 **워커가 집지 않아** 아무 루프도 닫지 않는다. leaf 를 다 닫고도
# 열린 채 남아 목록을 채운다(2026-09-11 실측: leaf 12건 중 11건 종료된 에픽이 덩그러니
# 남아 있었다). `loop-status.sh` 는 이미 그 상태를 `에픽 leaf 전부 종료` warn 으로 **보기만**
# 한다 — 이 스크립트는 그 자리에서 **닫는다**. 에픽 종료는 결정이 아니라 **정리**다.
#
# 출력(JSON lines — resume-sweep.sh 관행):
#   closed — 에픽을 닫았다. `leaves` 는 근거가 된 leaf 번호(오름차순).
#   note   — **아무것도 안 건드린** 정보 줄. 조치할 것이 없는 정상 상태다
#            (leaf 0 = 옛 에픽 · deploy-wait 에픽 · leaf 의 배포 대기 이슈 열림 · 완료 기준
#            미체크 — 아래 "두 겹 가드"). warn 의 정의를 "루프가 교정 가능한 불변식 위반" 으로
#            좁힌 #188 의 선을 그대로 따른다. 예외 하나: `완료 기준 자동 체크 K개(#a,…)` 는 본문을
#            **고친 뒤** 내는 정보 줄이다(아래 ⓐ — 조치할 것은 없다). dry-run 은 `… 자동 체크 예정 K개(…)`.
#   warn   — 판정을 **보류**했거나(조회 상한) 실패했다(조회·쓰기). 어느 쪽이든 쓰기는 0 이거나
#            중간에 멈췄고, 다음 틱이 다시 본다.
#   `--dry-run` 이면 세 이벤트 모두에 `"dry_run":true` 가 붙는다(쓰기 0).
#
# 종료코드: 0 정상 · 1 조회·쓰기 **실패**가 하나라도 있었다 · 64 스코프 없음(usage).
#   **조회 상한 도달은 rc 를 올리지 않는다** — 실패가 아니라 결정론적 보류라서, rc 1 로
#   치면 큰 에픽 하나가 매 틱 영구 실패로 보고된다(경보가 상시화되면 진짜 실패가 묻힌다).
#
# 두 겹 가드 (#343) — leaf 가 전부 CLOSED 여도 아래 둘 중 하나면 닫지 않는다(note · 쓰기 0):
#   ⓐ **에픽 본문에 미체크 체크박스(`- [ ]`)가 있다** — 완료 기준을 사람이 적어 둔 에픽은
#      leaf 만으로 끝나지 않는다(BoDAC #2: 완료 기준 5개 전부 `[ ]` 인데 leaf 로 언급된 옛
#      스파이크 하나가 CLOSED 라 닫힐 뻔했다). 체크박스가 없는 에픽은 이 겹을 그냥 지난다.
#      호출이 없는 판정이라 **먼저** 본다(다음 겹의 검색 1회를 아낀다).
#      세기 **직전에** 기계가 확인할 수 있는 줄은 체크한다(#677, `autocheck_refs`): 미체크 줄 중
#      다른 레포 참조(`owner/repo#N`)가 없고 같은 레포 `#N` 이 하나 이상인 줄은, 그 번호가 **전부
#      끝났으면**(이슈 closed·not_planned 아님 / PR merged — REST `repos/<repo>/issues/<N>`, 서로 다른
#      번호마다 1회, 404 는 안 끝남) `[ ]` → `[x]` 로 바꿔 본문을 한 번에 갱신하고 note
#      `완료 기준 자동 체크 K개(#a,…)` 를 낸 뒤 **갱신된 본문**으로 센다. 산문 완료 기준은 그대로 막는다.
#      코드펜스(```) 안 줄과 `foo#12`·`#12abc` 꼴은 대상이 아니다(#680 — 쓰기 방향이라 좁게).
#      조회·갱신 실패는 warn + rc 1 · 닫지 않음. dry-run 은 쓰지 않고 체크했다고 가정한 본문으로 판정한다.
#      대상 줄이 없으면(미체크 없음 포함) 호출 0 — leaf 가 열린 에픽은 여기까지 오지 않는다.
#      ⓑ 가 막아도 이미 친 체크는 사실이라 되돌리지 않는다.
#   ⓑ **leaf 의 하류 배포 대기 이슈가 열려 있다** — leaf 가 닫혔어도 그 PR 이 프로덕션에 안
#      올라갔으면 에픽은 끝난 게 아니다(BoDAT #4964: leaf 3건 전부 CLOSED, 배포 대기 3건 전부
#      열림). 에픽당 `gh issue list --state open`(core API — 검색이 아니라 색인 지연이 없다)
#      **1회**로 열린 이슈 전체를 받아 **후보**를 고른다: `deploy-wait` 라벨 **또는** 제목이
#      `배포 (대기|검증)` 로 시작(closeout 4단계의 라벨 부착 실패 폴백은 **무라벨** `배포 대기:`
#      이슈다 — SKILL.md 4단계 · 실측 BoDAT #5095. 제목 술어는 `loop-status.sh` 의 배포대기
#      버킷 폴백과 같은 문자열). `label:deploy-wait` 검색만 보던 판본은 그 폴백을 놓쳤다.
#      후보와 leaf 의 **연결은 PR 로 파생한다**: 발행 형식(`배포 대기: PR #<pr> — <요약>`,
#      references/deploy-check-issue.md)에는 leaf 자리표가 **없다**(실측 BoDAT #5215·#5147·#5145
#      본문에 `Closes` 없음 — 제목의 `(#leaf)` 는 PR 제목 관례가 우연히 따라온 것이라 보장이
#      아니다). 그래서 후보 제목·본문의 첫 `PR #M` 을 뽑아 `gh pr view M --json
#      closingIssuesReferences,headRefName` 으로 그 PR 이 닫은 이슈 **전부**(`[0]` 만이 아니다 —
#      #239 교훈) ∪ head 브랜치 `agent/issue-N`(숫자 접두 — `agent/issue-N-2` 같은 재발행 접미도
#      N 으로 읽는다, loop-status.sh 와 같은 술어) 을 연결 이슈 집합으로 삼고, leaf 와 교집합이
#      있으면 배포 대기 이슈로 친다. 보조로 후보의 제목+본문에 leaf 번호가 **단어 경계**(`#N`
#      앞뒤가 숫자 아님)로 있으면 PR 조회 없이 같은 판정(옛 형식·손으로 쓴 이슈 방어 — 방향이
#      "안 닫는다" 쪽이라 무해). 후보는 번호 오름차순으로 보고 첫 짝에서 멈춘다 — why 는
#      `leaf #N 의 배포 대기 이슈 #M 열림`. `PR #M` 도 leaf 언급도 없는 후보는 근거가 아니다.
#      실패·파싱 실패(목록·PR 조회)는 warn + rc 1 · 목록 상한은 warn + 보류 — leaf 검색과
#      같은 규약. 호출 수: 목록 1 + 후보마다 PR 조회 ≤ 1(텍스트로 걸리면 0, 첫 짝에서 멈춤) —
#      이 겹은 leaf 전부 CLOSED 가 확정된 에픽만 닿으므로 틱당 한 줌이다.
#   종전 가드는 `deploy-wait` 를 **에픽 라벨**에서 찾았는데, 그 라벨은 에픽이 아니라 leaf 의
#   하류 배포 대기 이슈에 붙는다 — 한 번도 발화하지 않았다(#328 dry-run 실측). 그 검사는
#   무해해서 남긴다(라벨이 잘못 겹친 에픽 방어).
#   `--dry-run` 도 두 겹의 note 를 그대로 낸다 — #328 이 dry-run 출력으로 판정한다.
#
# 상태 파일 없음 — SSOT 는 GitHub(이슈 상태·라벨·코멘트 마커). 멱등성은 에픽에 달린
# `<!-- epic-sweep -->` 코멘트 마커가 보장한다 — 마커는 코멘트뿐 아니라 **close 의 게이트**다(#377):
#   마커가 있는 에픽이 지금 **열려 있으면** "스윕이 한 번 닫았는데 사람이 되돌렸다" 는 뜻이라
#   코멘트도 close 도 하지 않는다(note). 마커가 코멘트만 막고 close 는 매 틱 그대로 실행하던
#   판본에서는 사람의 재오픈이 다음 틱에 **새 코멘트 없이** 다시 닫혀 흔적조차 안 남았다.
#   그래서 "코멘트는 됐는데 close 가 실패한" 중간 상태는 다음 틱으로 **이월할 수 없다**(다음
#   틱은 그것을 되돌림으로 읽는다) — 같은 틱 안에서 close 를 `EPIC_CLOSE_RETRIES` 번 재시도하고,
#   그래도 실패하면 warn(rc 1) 으로 "다음 틱이 재시도하지 않는다" 를 말한다. 그 에픽은 사람이
#   직접 닫거나, 마커 코멘트를 지우면 다음 틱이 처음부터(코멘트 → close) 다시 한다.
#   게이트는 "사람 되돌림" 과 "재시도를 다 쓴 close 실패 잔여" 를 **구분하지 못한다**(둘 다 마커
#   있음 + 열림) — 그래서 note 의 why 는 둘 다를 말하고 어느 쪽이라고 단정하지 않는다. 후자를
#   알리는 warn 은 실패한 그 틱에 한 번만 뜬다 — 이후는 `loop-status.sh` 의 `에픽 leaf 전부 종료`
#   warn 이 그 에픽을 계속 보여 준다.
#   (대안이던 "마커 2종 — 코멘트에 close 성공 여부를 실어 넣기" 는 close 뒤 코멘트 편집이라는
#   세 번째 쓰기가 필요하고 그 편집이 실패하는 창에서 같은 버그가 좁게 남아 택하지 않았다.)
#   같은 종류의 창이 선택안에도 남았었다 — **코멘트 쓰기의 거짓 실패**(서버엔 반영됐는데 클라이언트가
#   타임아웃 등으로 실패로 본 경우): 실패 응답을 그대로 믿으면 이 틱은 warn 으로 끝나고 다음 틱은
#   마커를 보고 note(되돌림)로 읽어 영영 닫지 않는다. 그래서 (#441) 코멘트 쓰기가 실패로 돌아오면
#   **코멘트를 되읽어** 마커가 이미 있으면 서버 반영으로 간주하고 close 로 진행한다(`marker_count`
#   — 게이트와 같은 술어). 되읽기에 마커가 없으면 진짜 실패다(warn · 다음 틱이 코멘트부터 재시도).
#   되읽기까지 실패하면 마커 유무를 모르므로 닫지 않고, warn 이 "마커가 남았으면 다음 틱은 note 로
#   굳는다 — 사람이 마커 코멘트를 지우거나 직접 닫아라" 를 말한다. `loop-status.sh` 는 "마커 있음 +
#   열림" 에픽을 `사람 몫(스윕 되돌림)` 으로 갈라 보여 준다(같은 마커 술어 · #441).
#
# 알려진 느슨함 ⑴ (숨기지 않는다): **검색 인덱싱 지연**. leaf 를 GitHub 검색으로 찾으므로,
# 방금 열린 leaf 가 아직 색인되지 않았으면 세 상한 신호(items·total_count·incomplete)가 전부
# 정상인 채 그 leaf 만 안 보인다 — 그 순간 에픽이 닫힐 수 있다. 이슈 #258 이 "검색 한 번" 을
# 설계로 지정했으므로 여기서 뒤집지 않는다(이슈 목록 전수 스캔은 레포당 비용이 전혀 다르다).
# 피해는 되돌릴 수 있다: 에픽 재오픈은 사람이 클릭 한 번이고, 위 마커 게이트가 그 재오픈을
# **지킨다**(다시 닫지 않는다). 근거 코멘트에 그때 세어진 leaf 번호가 그대로 남아 무엇을
# 못 봤는지 바로 대조된다. 되돌린 에픽은 이후 leaf 가 전부 닫혀도 스윕이 닫지 않으므로 종료는
# 사람 몫이다 — `loop-status.sh` 의 `에픽 leaf 전부 종료` warn 이 그 에픽을 계속 보여 준다.
#
# 알려진 느슨함 ⑵: 마커 탐지는 인용 구간(코드펜스·백틱)을 걷어내지 않는다
# (resume-sweep.sh 의 `JQ_UNQUOTE` 같은 장치가 없다). 누군가 코멘트에 마커를 **인용**하면
# 그 에픽은 스윕이 되돌림으로 읽어 **닫지 않는다**(note) — 방향이 "덜 쓴다" 쪽이고, 그 인용을
# 지우거나 사람이 직접 닫으면 풀린다. 반대 방향(마커를 못 봐서 코멘트가 하나 더 붙는 것)은
# close 는 한 번뿐이라 코멘트 하나가 더 붙는 데서 그친다.
set -uo pipefail

SELF=$(basename "$0")
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/scope.sh
. "$SCRIPT_DIR/lib/scope.sh"   # scope_lines · scope_file 기본값 — 판정은 한 자리 (#427)

usage() {
  {
    echo "usage: $SELF [--repos-file <경로>] [--repo <owner/repo>]... [--dry-run]"
    echo "  스코프: --repo 가 있으면 그것들, 없으면 --repos-file (기본 \$PWD/.loop/repos)."
    echo "          둘 다 없으면 이 도움말(exit 64)."
    echo "  --dry-run : 쓰기 0. 같은 이벤트를 dry_run:true 로 낸다."
  } >&2
  exit 64
}

EPIC_LIST_LIMIT="${EPIC_LIST_LIMIT:-100}"
EPIC_SEARCH_PER_PAGE="${EPIC_SEARCH_PER_PAGE:-100}"
EPIC_OPEN_LIMIT="${EPIC_OPEN_LIMIT:-500}"
_olist_repo=""; _olist=""   # 두 겹 가드 ⓑ 의 열린 이슈 목록 — 같은 틱·같은 레포 안에서 1회만 받는다
EPIC_CLOSE_RETRIES="${EPIC_CLOSE_RETRIES:-3}"
EPIC_CLOSE_RETRY_SLEEP="${EPIC_CLOSE_RETRY_SLEEP:-10}"

# 값 검증은 **모든 GitHub 호출 앞**에 둔다 — `[ "$x" -ge "$y" ]` 는 정수가 아니면 bash 가
# 에러를 내고 거짓으로 떨어지는데, set -e 가 아니라 그대로 흘러 "상한에 안 닿았다" 로
# 오판한다(잘린 검색 결과를 완전한 것으로 읽어 **열린 leaf 를 못 보고 닫는** 방향이다).
_pos_int() { case "$1" in ''|*[!0-9]*) return 1 ;; 0) return 1 ;; *) return 0 ;; esac; }
if ! _pos_int "$EPIC_LIST_LIMIT"; then
  echo "$SELF: EPIC_LIST_LIMIT 은 1 이상의 정수여야 한다 (받은 값: '$EPIC_LIST_LIMIT')" >&2
  exit 64
fi
if ! _pos_int "$EPIC_SEARCH_PER_PAGE"; then
  echo "$SELF: EPIC_SEARCH_PER_PAGE 는 1 이상의 정수여야 한다 (받은 값: '$EPIC_SEARCH_PER_PAGE')" >&2
  exit 64
fi
if ! _pos_int "$EPIC_OPEN_LIMIT"; then
  echo "$SELF: EPIC_OPEN_LIMIT 은 1 이상의 정수여야 한다 (받은 값: '$EPIC_OPEN_LIMIT')" >&2
  exit 64
fi
if ! _pos_int "$EPIC_CLOSE_RETRIES"; then
  echo "$SELF: EPIC_CLOSE_RETRIES 는 1 이상의 정수여야 한다 (받은 값: '$EPIC_CLOSE_RETRIES')" >&2
  exit 64
fi
case "$EPIC_CLOSE_RETRY_SLEEP" in
  ''|*[!0-9]*)
    echo "$SELF: EPIC_CLOSE_RETRY_SLEEP 은 0 이상의 정수(초)여야 한다 (받은 값: '$EPIC_CLOSE_RETRY_SLEEP')" >&2
    exit 64 ;;
esac

repos=()
repos_file=""
repos_file_given=0
dry_run=0

while [ $# -gt 0 ]; do
  case "$1" in
    --repo)
      shift; [ $# -gt 0 ] || usage
      case "$1" in */*) ;; *) usage ;; esac
      repos+=("$1") ;;
    --repos-file)
      shift; [ $# -gt 0 ] || usage
      repos_file="$1"; repos_file_given=1 ;;
    --dry-run) dry_run=1 ;;
    -h|--help) usage ;;
    *) usage ;;
  esac
  shift
done

# ── 스코프 확정 (loop-status.sh 와 같은 규약) ──────────────────────────────
if [ "${#repos[@]}" -eq 0 ]; then
  if [ "$repos_file_given" = 1 ]; then
    # 사람이 경로를 콕 집었는데 없으면 usage 로 뭉개지 말고 그 사실만 말한다.
    if [ ! -f "$repos_file" ]; then
      echo "$SELF: repos 파일 없음: $repos_file" >&2
      exit 64
    fi
  else
    repos_file="$scope_file"
    [ -f "$repos_file" ] || usage
  fi
  # 주석·빈 줄 제거와 공백 처리는 `lib/scope.sh` 한 자리다 (#427 로 한 자리로).
  # 파이프가 아니라 프로세스 치환으로 먹인다 — `cmd | while` 은 서브셸이라
  # `repos+=(…)` 누적이 부모로 안 온다(bash 3.2).
  while IFS= read -r line; do
    # owner/repo 형식이 아닌 줄은 조용히 버리지 않는다 — 오타 한 글자가 레포 하나를
    # 스코프에서 통째로 지우고도 흔적이 없으면 "그 레포엔 닫을 에픽이 없다" 로 읽힌다.
    case "$line" in
      */*) ;;
      *) echo "$SELF: $repos_file 무시된 줄: $line" >&2; continue ;;
    esac
    repos+=("$line")
  done < <(scope_lines "$repos_file")
fi
[ "${#repos[@]}" -gt 0 ] || usage

command -v jq >/dev/null 2>&1 || { echo "$SELF: jq 없음 — 판정 불가" >&2; exit 1; }

tmp=$(mktemp -d) || tmp=""
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "$SELF: 임시 디렉터리 생성 실패 — 조회 결과를 못 받으므로 중단" >&2
  exit 1
fi
trap 'rm -rf "$tmp"' EXIT

# ── 이벤트 방출 ────────────────────────────────────────────────────────────
# JSON 은 jq 로 만든다 — `leaves` 가 배열이라 printf 조립이면 따옴표·개행이 섞인 순간
# 줄 전체가 JSON 이 아니게 되고(#193), 그러면 경보가 조용히 사라진다.
dry_field='{}'
[ "$dry_run" = 1 ] && dry_field='{"dry_run":true}'

# 방출용 번호 술어 — **정규 JSON 정수 리터럴**인가(`0` | `[1-9][0-9]*`). 선행 0 은 거절한다:
# 출처가 `jq -r '.number'` 하나뿐이라 `01` 을 낼 경로가 없으므로, 그건 특이 표기가 아니라
# 파싱이 어긋났다는 증거다(resume-sweep.sh `_json_int` 와 같은 규칙·같은 이유).
_json_int() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
    0)  return 0 ;;
    0*) return 1 ;;
    *)  return 0 ;;
  esac
}

emit_closed() {  # emit_closed <repo> <num> <leaves JSON 배열> [근거 없이 지나친 배포 대기 후보 JSON 배열]
  # 넷째 인자가 비어 있지 않으면 `unlinked_deploy_wait` 로 싣는다 — `PR #M` 도 leaf 언급도 없어
  # 근거로 못 쓴 배포 대기 후보다. 닫는 판정은 그대로지만 dry-run 이 "무엇을 지나쳤는지" 를 보인다.
  jq -nc --arg r "$1" --argjson n "$2" --argjson l "$3" --argjson u "${4:-[]}" --argjson d "$dry_field" \
    '{event:"closed", repo:$r, number:$n, leaves:$l}
     + (if ($u | length) > 0 then {unlinked_deploy_wait: $u} else {} end) + $d'
}
emit_note() {  # emit_note <repo> <num> <why>
  jq -nc --arg r "$1" --argjson n "$2" --arg w "$3" --argjson d "$dry_field" \
    '{event:"note", repo:$r, number:$n, why:$w} + $d'
}
emit_warn() {  # emit_warn <repo> <num> <why>
  jq -nc --arg r "$1" --argjson n "$2" --arg w "$3" --argjson d "$dry_field" \
    '{event:"warn", repo:$r, number:$n, why:$w} + $d'
}

has_label() {  # has_label <콤마목록> <라벨>
  case ",$1," in *",$2,"*) return 0 ;; esac
  return 1
}

# close 를 같은 틱 안에서 `EPIC_CLOSE_RETRIES` 번까지 시도한다. 마커 게이트(sweep_epic 참고)
# 때문에 "코멘트만 남고 안 닫힌" 상태는 다음 틱이 이어받지 못하므로 재시도는 여기뿐이다.
close_epic() {  # close_epic <repo> <num>
  local i=1
  while :; do
    gh issue close "$2" --repo "$1" --reason completed >/dev/null 2>&1 && return 0
    [ "$i" -lt "$EPIC_CLOSE_RETRIES" ] || return 1
    i=$((i + 1))
    [ "$EPIC_CLOSE_RETRY_SLEEP" -eq 0 ] || sleep "$EPIC_CLOSE_RETRY_SLEEP"
  done
}

# 마커 개수 — 에픽 코멘트 전량에서 `<!-- epic-sweep -->` 를 센다. 출력은 개수(정수) 한 줄.
# 조회 실패 rc 1 · 파싱 실패 rc 2(출력 없음) — 둘 다 "모른다" 라 호출자는 fail-closed 로 받는다.
# 코멘트 전량은 `pr-comments.sh` 로 읽는다: `gh issue view --json comments` 는 페이지네이션 없이
# **첫 100건만** 주고, 그 상한을 넘긴 에픽은 마커를 못 봐 매 틱 코멘트를 하나씩 더 붙인다
# (PR#173 교훈, 같은 함정의 이슈 판). 마커 게이트(sweep_epic)와 코멘트 거짓 실패 되읽기(#441)가
# **같은 이 술어**를 쓴다 — 두 자리가 다른 정규식을 쓰면 되읽기가 본 마커를 다음 틱 게이트가
# 못 보거나(중복 코멘트) 그 반대(영영 안 닫힘)가 된다.
marker_count() {  # marker_count <repo> <num>
  local cjson n
  cjson=$("$SCRIPT_DIR/pr-comments.sh" "$1" "$2") || return 1
  n=$(printf '%s' "$cjson" \
    | jq -r '[.[]? | select((.body // "") | test("<!--\\s*epic-sweep\\s*-->"))] | length' 2>/dev/null) || n=""
  [ -n "$n" ] || return 2
  printf '%s\n' "$n"
}

# leaf 판정 — `loop-status.sh` 의 `epic_of`(#260)와 **같은 술어**다. 본문의 **전용 줄**
# (줄 시작의 `epic\s+#N` 뒤가 줄 끝까지 공백뿐, 대소문자 무시)의 **첫 매치**만 취한다:
# 한 이슈 = 최대 한 에픽.
# 검색(`in:body`)은 산문 매치도 돌려주므로 이 재확인이 없으면 `… epic #100 …` 을 지나가며
# 언급한 이슈가 leaf 로 잡혀 **남의 진척으로 에픽이 닫힌다**. 번호는 문자열 비교가 아니라
# **추출 후 수 비교**라 `Epic #1000` 이 `Epic #100` 의 leaf 로 새지 않는다.
# 끝 앵커(`[[:space:]]*$`)는 #327 에서 `loop-status.sh` 와 **같은 커밋에서** 넣었다 —
# 줄 시작은 전용 줄 모양이나 뒤에 산문이 이어지는 `Epic #100 의 후속 논의` 류가 앵커 없이는
# leaf 로 새고, 그런 언급만 달린 옛 에픽은 leaf ≥1·전부 CLOSED 로 읽혀 **잘못 닫힌다**
# (전용 줄 규약 #259 는 `Epic #N` 단독 줄을 요구한다). 허용하는 잉여는 줄 끝 공백뿐이고
# CRLF 본문의 `\r` 도 `[[:space:]]` 라 그대로 통과한다.
# 이 capture 문자열이 loop-status.sh 와 갈라지면 두 계산기가 다른 leaf 를 센다 —
# scripts/tests/epic-sweep.test.sh ⑪ 이 두 파일에서 뽑아 대조한다(끝 앵커 유무도 ⑪-b 가 문다).
JQ_EPIC_OF='def epic_of($body):
  ([($body // "") | split("\n")[]
      | capture("^[[:space:]]*epic[[:space:]]+#(?<n>[0-9]+)[[:space:]]*$"; "i") | .n]
   | if length > 0 then (.[0] | tonumber) else null end);'

# 완료 기준 자동 체크(#677)의 줄 술어 — ⓐ 의 미체크 정규식과 **같은** 체크 줄 중, 다른 레포 참조
# (`owner/repo#N`)가 없고 같은 레포 참조 `#N`(앞이 단어 문자·`/` 아님, 뒤가 단어 문자 아님 — `foo#12`·
# `#12abc` 는 참조가 아니다, #680)이 하나 이상인 줄. 반환은 그 번호들.
# `ref_rows` 는 본문을 줄마다 {l: 줄, r: 번호들} 로 낸다 — 코드펜스(```) 안 줄은 r 이 빈 배열(문서 예시
# 줄을 고치지 않는다, #680). 쓰기 방향이라 좁게 본다 — ⓐ 의 세기(안 닫는 쪽)는 펜스를 걷어내지 않는다.
JQ_REF_LINE='def unchecked_line: test("^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]+\\[ \\]");
  def line_refs: if unchecked_line and (test("[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+") | not)
    then [match("(?<![0-9A-Za-z_/])#(?<n>[0-9]+)(?![0-9A-Za-z_])"; "g").captures[0].string | tonumber]
    else [] end;
  def ref_rows: reduce ((.body // "") | split("\n")[]) as $l ({f: false, o: []};
    if ($l | test("^[[:space:]]*```")) then .f = (.f | not) | .o += [{l: $l, r: []}]
    elif .f then .o += [{l: $l, r: []}]
    else .o += [{l: $l, r: ($l | line_refs)}] end) | .o;'

# 완료 기준 자동 체크 (#677) — 미체크 체크 줄 중 `#N` 이 **전부 끝난** 줄을 `[x]` 로 바꾼다.
# 끝남 = REST `repos/<repo>/issues/<N>` 이 이슈면 closed·state_reason≠not_planned, PR 이면 merged_at≠null.
# 404·410(없는·삭제된 번호)은 끝나지 않음 — 실패가 아니다. 번호는 에픽당 서로 다른 것마다 1회 조회한다.
# 반환: 0 = 계속(바꿀 줄 없음 또는 갱신/예정 note 냄 — `row` 의 본문은 체크한 판본) · 1 = 이 에픽 중단
# (조회·파싱·갱신 실패 — warn + rc 1 을 이미 냈다). dry-run 은 쓰지 않고 체크했다고 가정한 본문으로 잇는다.
# 산문형 완료 기준은 대상이 아니다 — ⓐ 가 계속 막는다(#343 BoDAC #2 사례).
autocheck_refs() {  # autocheck_refs <repo> <num> — 전역 row 를 읽고 고친다
  local repo="$1" num="$2" nums n res verdict done_json="" upd k txt
  if ! nums=$(printf '%s' "$row" | jq -r "$JQ_REF_LINE"'
        [ref_rows[].r[]] | unique | .[]' 2>/dev/null); then
    emit_warn "$repo" "$num" "에픽 본문 파싱 실패(참조 줄) — 완료 기준 자동 체크를 몰라 닫지 않는다"
    rc=1
    return 1
  fi
  [ -n "$nums" ] || return 0   # 대상 줄 없음 — 조회 0
  for n in $nums; do
    if ! res=$(gh api "repos/$repo/issues/$n" 2>"$tmp/ref.err"); then
      if grep -qE 'HTTP (404|410)' "$tmp/ref.err"; then
        continue   # 없는·삭제된 번호 — 끝나지 않음(410 을 실패로 치면 매 틱 warn 이 영구 반복된다)
      fi
      emit_warn "$repo" "$num" "완료 기준 참조 #$n 조회 실패 — 닫지 않는다(다음 틱 재시도)"
      rc=1
      return 1
    fi
    if ! verdict=$(printf '%s' "$res" | jq -er '
          if type != "object" then error("not object")
          elif (.pull_request | type) == "object" then (if .pull_request.merged_at != null then "done" else "no" end)
          elif .state == "closed" and .state_reason != "not_planned" then "done"
          else "no" end' 2>/dev/null); then
      emit_warn "$repo" "$num" "완료 기준 참조 #$n 응답 파싱 실패 — 닫지 않는다"
      rc=1
      return 1
    fi
    [ "$verdict" = done ] && done_json="${done_json:+$done_json,}$n"
  done
  # 바꾼 줄 수 · 바뀐 줄의 번호 · 새 본문. 바뀐 줄 외의 바이트는 split/join 으로 그대로 둔다.
  if ! upd=$(printf '%s' "$row" | jq -c --argjson d "[$done_json]" "$JQ_REF_LINE"'
        [ref_rows[]
          | .r as $r
          | if ($r | length) > 0 and all($r[]; . as $x | $d | index($x) != null)
            then {l: (.l | sub("^(?<p>[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]+)\\[ \\]"; "\(.p)[x]")), r: $r, c: true}
            else {l: .l, r: [], c: false} end] as $ls
        | {k: ([$ls[] | select(.c)] | length), refs: ([$ls[].r[]] | unique),
           body: ([$ls[].l] | join("\n"))}' 2>/dev/null) \
     || ! k=$(printf '%s' "$upd" | jq -r '.k' 2>/dev/null) || ! _json_int "$k"; then
    emit_warn "$repo" "$num" "완료 기준 자동 체크 본문 생성 실패 — 닫지 않는다"
    rc=1
    return 1
  fi
  [ "$k" -gt 0 ] || return 0
  txt="${k}개($(printf '%s' "$upd" | jq -r '.refs | map("#" + tostring) | join(",")'))"
  if [ "$dry_run" = 1 ]; then
    emit_note "$repo" "$num" "완료 기준 자동 체크 예정 $txt"
  else
    # `--body-file` 로 쓴다 — `--body "$(…)"` 는 명령 치환이 끝 개행을 깎아 바뀐 줄 밖의 바이트가 변한다.
    if ! printf '%s' "$upd" | jq -j '.body' > "$tmp/body.$num" 2>/dev/null || [ ! -s "$tmp/body.$num" ]; then
      emit_warn "$repo" "$num" "완료 기준 자동 체크 본문 파일 생성 실패 — 닫지 않는다"
      rc=1
      return 1
    fi
    if ! gh issue edit "$num" --repo "$repo" --body-file "$tmp/body.$num" >/dev/null 2>&1; then
      emit_warn "$repo" "$num" "완료 기준 자동 체크 본문 갱신 실패 — 닫지 않는다(다음 틱 재시도)"
      rc=1
      return 1
    fi
    emit_note "$repo" "$num" "완료 기준 자동 체크 $txt"
  fi
  row=$(printf '%s' "$row" | jq -c --argjson u "$upd" '.body = $u.body')
}

rc=0

# ── 에픽 1건 처리 ──────────────────────────────────────────────────────────
sweep_epic() {  # sweep_epic <repo> <에픽 JSON 한 줄>
  local repo="$1" row="$2"
  local num labels sres stats total open_n leaves_json items_n total_count inc ctext cjson marker
  local unchecked olist ocount cands c_num c_pr c_txt pres linked d_hit d_unlinked unlinked_json

  num=$(printf '%s' "$row" | jq -r '.number // "" | tostring' 2>/dev/null) || num=""
  if ! _json_int "$num"; then
    emit_warn "$repo" 0 "에픽 번호 파싱 실패 — 이 행은 건너뛴다"
    rc=1
    return 0
  fi

  # 라벨 파싱 실패는 **fail-closed** — 빈 값으로 떨어뜨리면 `deploy-wait` 가드가 "라벨이
  # 없다" 로 읽혀 배포 게이트 에픽을 닫는 방향으로 샌다(하필 §되돌리지 마라 의 "절대 닫지
  # 마라" 조항의 가드다). 빈 결과(라벨 0개)와 실패를 rc 로 가른다.
  # 필터 첫 줄의 `# epic-labels` 는 스위트가 **이 한 호출만** 실패시켜 fail-closed 를
  # 실증하기 위한 표식이다 — row 는 이미 유효 JSON 이라 데이터로는 이 경로에 못 닿는다.
  if ! labels=$(printf '%s' "$row" | jq -r '# epic-labels (#258)
        [.labels[]?.name] | join(",")' 2>/dev/null); then
    emit_warn "$repo" "$num" "라벨 파싱 실패 — deploy-wait 여부를 몰라 건드리지 않는다"
    rc=1
    return 0
  fi
  # 배포 대기 이슈는 에픽이 **아니어야** 하지만(라벨이 잘못 겹칠 수 있다) 방어한다 —
  # 사람이 답해야 풀리는 게이트를 루프가 닫아 버리면 그 배포가 통째로 증발한다.
  if has_label "$labels" "deploy-wait"; then
    emit_note "$repo" "$num" "deploy-wait 라벨 — 배포 게이트라 건드리지 않는다"
    return 0
  fi
  # `full-cycle`·`needs-human` 은 **닫는다** — 에픽 종료는 결정이 아니라 정리다(#258).
  # leaf 를 다 닫은 에픽에 남은 사람 게이트는 실체가 없다(leaf 쪽에서 이미 해소됐다).

  # ── leaf 검색 — 에픽당 gh 호출 **1회** ──────────────────────────────────
  if ! sres=$(gh api -X GET search/issues \
        -f q="repo:$repo is:issue \"Epic #$num\" in:body" \
        -f per_page="$EPIC_SEARCH_PER_PAGE" 2>/dev/null); then
    emit_warn "$repo" "$num" "leaf 검색 실패 — 판정 보류(다음 틱 재시도)"
    rc=1
    return 0
  fi
  if ! printf '%s' "$sres" | jq -e 'type=="object" and (.items|type=="array")' >/dev/null 2>&1; then
    emit_warn "$repo" "$num" "leaf 검색 응답 파싱 실패 — 판정 보류"
    rc=1
    return 0
  fi

  # 한 번의 jq 로 전부 뽑는다(에픽 수만큼 도는 함수라 필드마다 프로세스를 띄우면
  # 조회보다 파싱이 더 비싸진다). @tsv 라 필드에 탭이 못 들어온다.
  stats=$(printf '%s' "$sres" | jq -r --argjson n "$num" "$JQ_EPIC_OF"'
    ([ .items[]?
       | select((.number // -1) != $n)          # 에픽 자신은 자기 leaf 가 아니다
       | select(epic_of(.body) == $n) ]) as $leaves
    | [ ($leaves | length),
        ([$leaves[] | select((.state // "") != "closed")] | length),
        (.items | length),
        (.total_count // 0),
        (if (.incomplete_results // false) then 1 else 0 end),
        ($leaves | map(.number) | sort | tojson) ] | @tsv' 2>/dev/null) || stats=""
  if [ -z "$stats" ]; then
    emit_warn "$repo" "$num" "leaf 집계 실패 — 판정 보류"
    rc=1
    return 0
  fi
  IFS=$'\t' read -r total open_n items_n total_count inc leaves_json <<EOF
$stats
EOF

  # ── 조회가 잘렸는가 — **판정보다 먼저** ─────────────────────────────────
  # 잘린 결과로 판정하면 "열린 leaf 는 잘린 쪽에 있었다" 를 못 보고 닫는다(조용한 오판).
  # 세 신호 모두 "이 목록이 전부라고 말할 수 없다" 는 같은 뜻이다.
  if [ "${items_n:-0}" -ge "$EPIC_SEARCH_PER_PAGE" ] \
     || [ "${total_count:-0}" -gt "${items_n:-0}" ] \
     || [ "${inc:-0}" -ne 0 ]; then
    emit_warn "$repo" "$num" "leaf 조회 상한($EPIC_SEARCH_PER_PAGE, total=$total_count) — 판정 보류"
    return 0
  fi

  if [ "${total:-0}" -eq 0 ]; then
    # 옛 에픽 — `Epic #N` 줄이 없는 leaf 는 기계가 볼 수 없다. 닫지 않는다.
    emit_note "$repo" "$num" "연결된 leaf 없음"
    return 0
  fi
  if [ "${open_n:-0}" -gt 0 ]; then
    return 0   # 열린 leaf 가 있다 — 아무것도 안 한다(조용히)
  fi

  # ── 완료 기준 자동 체크 (#677) — ⓐ 가 세기 **직전**, `#N` 참조 줄만 ─────────
  # 실패·보류면 이 에픽은 여기서 끝난다(쓰기·닫기 없음). 성공하면 `row` 의 본문이 갱신본으로 바뀐다.
  autocheck_refs "$repo" "$num" || return 0

  # ── 두 겹 가드 ⓐ — 에픽 본문의 미체크 체크박스 (#343, 호출 없음) ──────────
  # 마크다운 task list: 불릿(`-`·`*`·`+`) 또는 번호(`1.`·`1)`) 뒤 `[ ]`. 들여쓴 하위 항목도
  # 센다. 코드펜스·백틱 인용 안의 `- [ ]` 는 걷어내지 않는다 — 방향이 "안 닫는다" 쪽이라
  # 해가 없고, 사람이 그 인용을 지우면 풀린다(알려진 느슨함 ⑵ 와 같은 선).
  # 필터 첫 줄의 `# epic-unchecked` 는 스위트가 이 한 호출만 실패시키는 표식(`# epic-labels` 와 같다).
  if ! unchecked=$(printf '%s' "$row" | jq -r '# epic-unchecked (#343)
        [(.body // "") | split("\n")[]
          | select(test("^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]+\\[ \\]"))] | length' 2>/dev/null) \
     || ! _json_int "$unchecked"; then
    emit_warn "$repo" "$num" "에픽 본문 파싱 실패 — 완료 기준 미체크 여부를 몰라 닫지 않는다"
    rc=1
    return 0
  fi
  if [ "$unchecked" -gt 0 ]; then
    emit_note "$repo" "$num" "완료 기준 미체크 ${unchecked}개"
    return 0
  fi

  # ── 두 겹 가드 ⓑ — leaf 의 배포 대기 이슈 (#343, 레포당 목록 1회 + 후보마다 PR 조회 ≤ 1) ──
  # 열린 이슈 **전체**를 받는다(라벨 필터 없음) — 후보 술어(라벨 ∪ 제목)는 jq 로 건다. 검색이
  # 아니라 core API 라 방금 발행된 배포 대기 이슈도 색인 지연 없이 보인다(헤더 ⓑ).
  # 같은 틱·같은 레포의 에픽들은 한 목록을 나눠 쓴다(`_olist_repo` 캐시) — 에픽마다 다시 받으면
  # 에픽 수만큼 왕복이 늘 뿐 판정은 같다. 조회 실패는 캐시하지 않는다(다음 에픽이 다시 시도).
  if [ "$_olist_repo" = "$repo" ]; then
    olist=$_olist
  elif olist=$(gh issue list --repo "$repo" --state open --limit "$EPIC_OPEN_LIMIT" \
        --json number,title,body,labels 2>/dev/null); then
    _olist_repo=$repo; _olist=$olist
  else
    emit_warn "$repo" "$num" "배포 대기 후보 조회 실패(열린 이슈 목록) — 닫지 않는다(다음 틱 재시도)"
    rc=1
    return 0
  fi
  if ! printf '%s' "$olist" | jq -e 'type=="array"' >/dev/null 2>&1; then
    emit_warn "$repo" "$num" "배포 대기 후보 조회 응답 파싱 실패 — 닫지 않는다"
    rc=1
    return 0
  fi
  ocount=$(printf '%s' "$olist" | jq 'length' 2>/dev/null) || ocount=""
  if ! _json_int "$ocount"; then
    emit_warn "$repo" "$num" "배포 대기 후보 집계 실패 — 닫지 않는다"
    rc=1
    return 0
  fi
  # 잘린 목록으로 판정하면 "배포 대기 이슈는 잘린 쪽에 있었다" 를 못 보고 닫는다 — leaf 조회 상한과 같은 보류.
  if [ "$ocount" -ge "$EPIC_OPEN_LIMIT" ]; then
    emit_warn "$repo" "$num" "배포 대기 후보 조회 상한($EPIC_OPEN_LIMIT) — 판정 보류(열린 이슈가 상한 이상인 레포는 EPIC_OPEN_LIMIT 을 올려라)"
    return 0
  fi
  # 후보 한 줄 = `번호<TAB>PR번호<TAB>텍스트로 걸린 leaf`, 번호 오름차순. 빈 칸은 `-` 로 채운다 —
  # 탭은 IFS 공백류라 `read` 가 연속 탭을 **하나로 접어** 빈 가운데 칸이 뒤 칸을 당겨 온다
  # (`903<TAB><TAB>101` → PR=101). 그러면 손으로 쓴(PR 없는) 이슈의 leaf 언급이 PR 번호로 읽힌다.
  # 제목 술어 `^배포 (대기|검증)` 은 loop-status.sh 배포대기 버킷의 폴백과 같은 문자열이다.
  # `PR #M` 은 제목+본문의 **첫** 매치(제목이 앞이라 발행 형식의 `배포 대기: PR #<pr>` 이 이긴다).
  if ! cands=$(printf '%s' "$olist" | jq -r --argjson leaves "$leaves_json" '
      [ .[] | select((.number // -1) != -1)
        | select(([.labels[]?.name] | index("deploy-wait")) != null
                 or ((.title // "") | test("^배포 (대기|검증)")))
        | . as $it
        | (($it.title // "") + "\n" + ($it.body // "")) as $txt
        | [ $it.number,
            (($txt | [match("PR #([0-9]+)").captures[0].string] | first) // "-"),
            ((first($leaves[] | . as $n
                | select($txt | test("(^|[^0-9])#" + ($n|tostring) + "([^0-9]|$)")))) // "-") ] ]
      | sort_by(.[0]) | .[] | map(tostring) | @tsv' 2>/dev/null); then
    emit_warn "$repo" "$num" "배포 대기 후보 집계 실패 — 닫지 않는다"
    rc=1
    return 0
  fi
  d_hit=""
  d_unlinked=""   # 근거 없이 지나친 후보 번호(콤마 구분) — closed 이벤트의 `unlinked_deploy_wait`
  # fd 4 로 읽는다 — 아래 에픽 루프(fd 3)와 같은 이유: 안에서 부르는 gh 가 stdin 을 건드리면
  # 뒤 후보가 조용히 사라져 그 후보에만 걸리는 배포 대기 이슈를 놓친다(닫는 방향).
  while IFS=$'\t' read -r c_num c_pr c_txt <&4; do
    [ -n "$c_num" ] || continue
    if [ "$c_txt" != "-" ]; then
      d_hit="$c_txt $c_num"
      break
    fi
    if [ "$c_pr" = "-" ]; then   # PR 도 leaf 언급도 없는 후보 — 근거가 아니다(닫힘 이벤트에 번호만 남긴다)
      d_unlinked="${d_unlinked:+$d_unlinked,}$c_num"
      continue
    fi
    if ! pres=$(gh pr view "$c_pr" --repo "$repo" --json closingIssuesReferences,headRefName 2>/dev/null); then
      emit_warn "$repo" "$num" "배포 대기 이슈 #$c_num 의 PR #$c_pr 조회 실패 — 연결 leaf 를 몰라 닫지 않는다(다음 틱 재시도)"
      rc=1
      return 0
    fi
    # exit 0 인데 본문이 객체가 아니면(빈 출력·null·배열) 아래 jq 가 빈 입력에 0 으로 빠져 `linked`
    # 가 빈 채 "연결 없음" 으로 접힌다 — 닫는 방향이라 객체 형태를 먼저 묻는다(fail-closed).
    if ! printf '%s' "$pres" | jq -e 'type == "object"' >/dev/null 2>&1; then
      emit_warn "$repo" "$num" "배포 대기 이슈 #$c_num 의 PR #$c_pr 응답이 비었다 — 연결 leaf 를 몰라 닫지 않는다(다음 틱 재시도)"
      rc=1
      return 0
    fi
    # 연결 이슈 = closingIssuesReferences **전부** ∪ head 브랜치 `agent/issue-N`. leaf 와의 첫 교집합.
    # head 매치는 **숫자 접두**다(loop-status.sh `linked` 와 같은 술어) — 재발행 PR 의 접미 브랜치
    # `agent/issue-N-2` 를 `$` 정확 일치로 놓치면 refs 가 빈 PR 에서 연결이 사라져 닫는 방향이다.
    if ! linked=$(printf '%s' "$pres" | jq -r --argjson leaves "$leaves_json" '
        ([.closingIssuesReferences[]?.number | select(type=="number")]
         + [(.headRefName // "") | select(test("^agent/issue-[0-9]+"))
            | capture("^agent/issue-(?<n>[0-9]+)").n | tonumber]) as $l
        | (first($leaves[] | select(. as $n | $l | index($n) != null))) // ""' 2>/dev/null); then
      emit_warn "$repo" "$num" "배포 대기 이슈 #$c_num 의 PR #$c_pr 응답 파싱 실패 — 닫지 않는다"
      rc=1
      return 0
    fi
    if [ -n "$linked" ]; then
      d_hit="$linked $c_num"
      break
    fi
  done 4<<EOF
$cands
EOF
  if [ -n "$d_hit" ]; then
    emit_note "$repo" "$num" "leaf #${d_hit%% *} 의 배포 대기 이슈 #${d_hit#* } 열림"
    return 0
  fi
  # 후보 번호는 위 jq 가 `.number` 로 낸 정수라 tonumber 가 안전하다. 조립 실패는 관측 필드가 빠질
  # 뿐 판정에 안 닿으므로 빈 배열로 접는다(닫는 방향을 바꾸지 않는다).
  unlinked_json=$(printf '%s' "$d_unlinked" \
    | jq -Rc 'split(",") | map(select(length > 0)) | map(tonumber)' 2>/dev/null) || unlinked_json='[]'

  # ── leaf ≥ 1 · 전부 CLOSED → 코멘트 + close ────────────────────────────
  # 근거 목록 — 빈 값으로 떨어뜨리지 않는다. 이 스크립트는 "왜 닫혔는지" 를 남기려고
  # 코멘트를 close **앞에** 다는데(아래), `leaf ` 뒤가 빈 코멘트를 남기고 닫으면 그 설계가
  # 바로 그 자리에서 무너진다. 표식 `# leaf-list` 의 이유는 위 `# epic-labels` 와 같다.
  local leaves_txt
  if ! leaves_txt=$(printf '%s' "$leaves_json" | jq -r '# leaf-list (#258)
        map("#" + tostring) | join(" ")' 2>/dev/null) || [ -z "$leaves_txt" ]; then
    emit_warn "$repo" "$num" "leaf 번호 목록 생성 실패 — 근거 없는 종료를 만들지 않는다"
    rc=1
    return 0
  fi

  # ── 마커 게이트 — dry-run **앞**에서 본다(읽기라 쓰기 0 규약과 무관) ──────────
  # 마커(`<!-- epic-sweep -->`)가 있는데 이 에픽이 열려 있다 = 스윕이 한 번 닫았고 사람이
  # 되돌렸다. 코멘트도 close 도 하지 않는다. dry-run 도 같은 판정을 내야 한다 — #377 의 실측이
  # `--dry-run` 으로 "다시 닫겠다" 는 거짓 예측을 봤다. 마커 술어는 `marker_count` 한 자리다
  # (코멘트 전량 · 100건 상한 함정은 그 주석 참조).
  marker=$(marker_count "$repo" "$num")
  case $? in
    0) ;;
    1) emit_warn "$repo" "$num" "코멘트 조회 실패 — 마커 유무를 몰라 쓰지 않는다(중복 코멘트 방지)"
       rc=1
       return 0 ;;
    *) emit_warn "$repo" "$num" "코멘트 파싱 실패 — 마커 유무를 몰라 쓰지 않는다"
       rc=1
       return 0 ;;
  esac
  if [ "$marker" -gt 0 ]; then
    emit_note "$repo" "$num" "스윕 마커가 있는데 열려 있다 — 다시 닫지 않는다(사람 되돌림 또는 이전 close 실패 잔여 — 종료는 사람 몫)"
    return 0
  fi

  if [ "$dry_run" = 1 ]; then
    emit_closed "$repo" "$num" "$leaves_json" "$unlinked_json"
    return 0
  fi

  # 마커 둘: `epic-sweep` 는 이 스크립트의 **멱등 판정 축**이고, `bodat:worker` 는 이
  # 레포의 기계 코멘트 표식이다(resume-sweep.sh 의 재개·승격 코멘트와 같은 관행).
  # 멱등은 `epic-sweep` 만 본다 — 표식이 바뀌어도 판정이 흔들리지 않게.
  ctext="leaf 전부 종료로 자동 종료 — leaf $leaves_txt <!-- epic-sweep --><!-- bodat:worker -->"
  # 코멘트를 **먼저**, close 는 그다음. 반대로 하면 close 가 성공하고 코멘트가 실패했을 때
  # 닫힌 에픽에 근거가 없다(사람이 왜 닫혔는지 못 읽고, 다음 틱은 열린 에픽만 보므로
  # 영영 안 고친다). 이 순서의 실패(코멘트만 남고 안 닫힘)는 위 마커 게이트 때문에 다음 틱이
  # 이어받지 못한다 — 그래서 close 는 `close_epic` 이 같은 틱에서 재시도한다.
  # 실패 응답은 **되읽고 나서** 믿는다(#441): 서버엔 붙었는데 클라이언트만 실패로 본 거짓
  # 실패를 warn 으로 끝내면, 다음 틱이 그 마커를 되돌림으로 읽어(위 게이트) 영영 닫지 않는다.
  # 되읽기에 마커가 있으면 서버 반영으로 간주하고 close 로 간다 — 코멘트를 다시 쓰지 않는다.
  if ! gh issue comment "$num" --repo "$repo" --body "$ctext" >/dev/null 2>&1; then
    marker=$(marker_count "$repo" "$num")
    case $? in
      0) ;;
      *) emit_warn "$repo" "$num" "종료 근거 코멘트 실패 + 되읽기 실패 — 마커 유무를 몰라 닫지 않는다: 마커가 남았으면 다음 틱은 되돌림(note)으로 굳는다 — 사람이 마커 코멘트를 지우거나 직접 닫아라"
         rc=1
         return 0 ;;
    esac
    if [ "$marker" -eq 0 ]; then
      emit_warn "$repo" "$num" "종료 근거 코멘트 실패 — 닫지 않는다(다음 틱 재시도)"
      rc=1
      return 0
    fi
  fi

  if ! close_epic "$repo" "$num"; then
    emit_warn "$repo" "$num" "에픽 close 실패(${EPIC_CLOSE_RETRIES}회 시도) — 근거 코멘트는 남았고 다음 틱은 그 마커를 되돌림으로 읽어 재시도하지 않는다: 사람이 직접 닫거나 마커 코멘트를 지워라"
    rc=1
    return 0
  fi
  emit_closed "$repo" "$num" "$leaves_json" "$unlinked_json"
}

# ── 레포별 스윕 ───────────────────────────────────────────────────────────
for repo in "${repos[@]}"; do
  [ -n "$repo" ] || continue

  # `labels` 는 `deploy-wait` 방어(§되돌리지 마라)에 필요하다 — 같은 호출에 실어 오므로
  # gh 왕복은 늘지 않는다. `title` 은 이슈 #258 이 지정한 필드라 함께 받는다. `body` 는
  # 두 겹 가드 ⓐ(완료 기준 미체크, #343)의 입력 — 빠지면 그 가드가 영영 0개로 읽혀 조용히 지난다.
  if ! elist=$(gh issue list --repo "$repo" --label epic --state open \
        --limit "$EPIC_LIST_LIMIT" --json number,title,labels,body 2>/dev/null); then
    emit_warn "$repo" 0 "열린 epic 이슈 목록 조회 실패 — 이 레포는 건너뛴다"
    rc=1
    continue
  fi
  # 조회 실패를 "에픽 없음" 과 구분 못 하면 닫을 에픽이 조용히 영영 안 닫힌다.
  if ! printf '%s' "$elist" | jq -e 'type=="array"' >/dev/null 2>&1; then
    emit_warn "$repo" 0 "열린 epic 이슈 목록 파싱 실패 — 이 레포는 건너뛴다"
    rc=1
    continue
  fi
  ecount=$(printf '%s' "$elist" | jq 'length' 2>/dev/null) || ecount=0
  if [ "${ecount:-0}" -ge "$EPIC_LIST_LIMIT" ]; then
    # 상한에 닿았으면 잘렸을 수 있다 — 조용히 지나가면 "그 레포엔 닫을 에픽이 없다" 로
    # 위장된다. number 는 특정 이슈가 아니라는 뜻의 0.
    emit_warn "$repo" 0 "에픽 목록 상한 도달($EPIC_LIST_LIMIT) — 잘린 에픽은 이번 틱에 안 보인다"
  fi
  printf '%s' "$elist" | jq -c '.[]' > "$tmp/epics" 2>/dev/null || : > "$tmp/epics"

  # fd 3 으로 읽는다 — 안에서 부르는 gh 가 stdin 을 건드리면 목록이 통째로 먹힌다.
  while IFS= read -r erow <&3; do
    [ -n "$erow" ] || continue
    sweep_epic "$repo" "$erow"
  done 3< "$tmp/epics"
done

exit "$rc"
