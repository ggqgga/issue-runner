#!/usr/bin/env bash
# ci-queue.sh — 박스 전역 로컬 CI 큐 (티켓 락 — P0 먼저, 같은 칸은 FIFO. 데몬 없음). 설계: Plans/ci-queue.md (#127)
#
#   ci-queue.sh run <ROOT> <SHA> [--slug <slug>] [--repo <owner/repo>] [--p0]
#   ci-queue.sh status [<SHA>]
#   ci-queue.sh result <SHA>
#   ci-queue.sh wait <SHA> [--timeout <sec>]
#   ci-queue.sh forget <SHA>          — 결과 캐시 삭제(플레이크·인프라 실패 뒤 정당한 재실행 통로)
#   ci-queue.sh busy <DIR>            — DIR 이 실행 중 bin/ci 의 ROOT(안)이면 0 + 그 SHA, 아니면 1 (#586 가드 훅용)
#   ci-queue.sh exec [--root <DIR>] [--p0] -- <명령…>   — 화면 테스트 같은 무거운 명령을 같은 줄에서 DIR(기본 cwd) 기준으로 (#694)
#
# 세 진입점(push 훅 local-ci.sh · 루프 run-local-ci.sh · 세션 직접)이 전부 이걸 거쳐
# `bin/ci` 를 **박스 전체에서 한 번에 하나만** 돌린다. 워크트리·레포 무관.
#
# 큐 = $HOME/.claude/.local-ci/.queue/ (local-ci 캐시 예외 안 — CLAUDE.md 규칙)
#   티켓  = <epoch10>.<pid10>.<sha>  파일(내용 slug=). 이름 정렬 = FIFO(같은 초는 pid 순 — 둘 다 0패딩이라 사전순=수순).
#   P0 티켓(#692)은 첫 필드만 16진수 epoch(0x…) 다 — 글롭 이름순이 곧 "P0 먼저, P0 끼리 FIFO" 가 되고("0x" < "1…"),
#   산술식이 0x 를 그대로 읽어 나이 규칙도 같다. 이름 해석·정렬이 안 바뀌므로 이미 기다리던 옛 코드 프로세스도 P0 에 양보한다.
#   P0 = `--p0` 이거나, ROOT 브랜치의 열린 PR·그 PR 이 닫는 이슈·브랜치 이름의 열린 이슈에 `P0` 라벨(조회 실패·지연이면 일반).
#   실행권 = .queue/.running/ 디렉터리(mkdir 원자 토큰) + 그 안의 pid·ticket·root(pwd -P 로 푼 ROOT —
#   슬러그는 `/`·공백을 둘 다 `_` 로 접어 되돌릴 수 없어서 따로 둔다. hooks/guard-ci-root.sh 가 busy 로 읽는다).
# 각 잡은 **자기 프로세스 안에서** 기다리다 실행한다 — 런너 데몬이 없으니 "런너가
# 죽으면 큐가 멈춤"이 없다. 죽은 pid 의 티켓·.running 은 지나가는 대기자가 치운다.
#
# 결과 = $HOME/.claude/.local-ci/<slug>/<sha>.{log,result} (기존 형식 그대로 — ci-gate·
# closeout-ci-pass 호환). **조회 키는 SHA** — 어느 슬러그(워크트리·메인)에 떨어졌든
# `result <SHA>` 가 찾는다. 실행 직전 HEAD==SHA 를 검사하므로 같은 SHA 의 결과는 같은 커밋의 결과다.
# 캐시는 run 마다 7일 prune 된다 — 그 직전 fail 로그만 $CACHE/.fail-archive/<slug>/<sha>.log 로 옮겨
# CI_FAIL_LOG_RETENTION_DAYS(기본 30, lib/constants.sh)일 보관한다(#585, 사후 원인 분석용). 판정 경로
# (`"$CACHE"/*/` glob)는 점 디렉터리를 읽지 않고 .result 는 옮기지 않으므로 캐시된 fail 이 되살아나지 않는다.
#
# 종료 코드 — run: 0=pass · 1=fail · 2=폐기(실행 시점 HEAD ≠ SHA — 새 push 가 자기 티켓을
# 냈으니 이 잡은 의미 없음 · 또는 워킹트리에 미커밋 변경 — 판정이 SHA 가 아니게 된다, #640) · 3=ROOT 부재/HEAD 못 읽음/큐 쓰기 불가 · 4=실행 시간 초과(아래) · 124=같은 SHA 의 다른 잡을
# CI_QUEUE_WAIT_TIMEOUT(기본 7200s) 동안 기다리다 포기. wait: 0=pass · 1=fail · 2=큐에 없고 결과도 없음 ·
# 124=타임아웃. result: 0=있음(`pass|fail <path>` 출력) · 1=없음(`none`). busy: 0=실행 중(SHA 출력) · 1=아님.
# run 4=실행 시간 초과 — `bin/ci` 가 CI_RUN_TIMEOUT(lib/constants.sh, 기본 1800s)을 넘기면 자식 프로세스 그룹 전체를
# TERM(10초 유예 뒤 남으면 KILL)으로 끝내고, 로그 끝 `인프라: 실행 시간 초과` 마커 · status error · result 없이 exit 4 (#611).
# 근거: 실행권은 박스에 하나라 멈춘 잡 하나가 모든 CI 를 막는다(m2 실측 32분 정지 · 뒤 잡 10건). 정상 잡은 최대 833s.
# exec: 명령의 종료 코드 그대로(결과 캐시·commit status 없음) · 3=ROOT 부재/큐 쓰기 불가 · 4=실행 시간 초과(stderr 에 `인프라: 실행 시간 초과`) ·
# 130=중단. 명령 자신이 3·4·130 을 낼 수도 있어 시간 초과는 그 stderr 줄로 가른다.
# 실행 **도중** ROOT 가 사라지면(워크트리 삭제 — #586) 판정을 버린다: 로그 끝에 `인프라: ROOT 소실` 마커,
# status error, result 없이 exit 3. 코드 실패로 캐시하면 같은 SHA 의 재실행이 그 가짜 fail 을 dedup 으로 물려받는다.
# status 출력: `status` = 줄마다 "running <sha> <slug>" / "queued <n> <sha> <slug>",
#              `status <sha>` = "running" / "queued <n>" / "none". exec 는 <sha> 자리가 exec-<HEAD>, <slug> 뒤에 명령이 붙는다.
# macOS bash 3.2 대상 — 폴 루프 안은 서브프로세스 없이 파라미터 확장만 쓴다.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/constants.sh
. "$SCRIPT_DIR/lib/constants.sh" 2>/dev/null || true   # 상수는 한 자리 (#427) — 부재여도 큐 본연 동작 무손상

CACHE="$HOME/.claude/.local-ci"
QDIR="$CACHE/.queue"
RUNNING="$QDIR/.running"
POLL="${CI_QUEUE_POLL:-10}"

usage() {
  printf 'usage: ci-queue.sh run <ROOT> <SHA> [--slug <slug>] [--repo <owner/repo>] [--p0]\n       ci-queue.sh status [<SHA>]\n       ci-queue.sh result <SHA>\n       ci-queue.sh wait <SHA> [--timeout <sec>]\n       ci-queue.sh forget <SHA>\n       ci-queue.sh busy <DIR>\n       ci-queue.sh exec [--root <DIR>] [--p0] -- <명령…>\n' >&2
  exit 64
}
# 로그 — stderr 와 함께 $CACHE/queue.log 에 append(훅이 nohup 으로 띄운 잡의 stderr 는 버려지므로,
# bin/ci 에 도달하기 전에 끝나는 경로(폐기·ROOT 부재·dedup 대기 실패)도 여기엔 남는다).
log() {
  printf 'ci-queue: %s\n' "$*" >&2
  printf '%s pid=%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$$" "$*" >> "$CACHE/queue.log" 2>/dev/null
}
# fail 로그 보관(#585) — 7일 prune 이 지울 <sha>.log 중 .result 첫 줄이 fail 인 것만
# $CACHE/.fail-archive/<slug>/ 로 옮기고, 보관소에서 CI_FAIL_LOG_RETENTION_DAYS 일 지난 파일을 지운다.
# 실패는 전부 무시(기존 prune 과 같다) — CI 실행을 막지 않는다. 보존 일수가 비면(constants 부재) 보관 전체를 건너뛴다(log 한 줄).
archive_fail_logs() {  # <out> <slug>
  local out="$1" arc="$CACHE/.fail-archive/$2" days="${CI_FAIL_LOG_RETENTION_DAYS:-}" logs f sha v n=0
  # 보존 일수를 못 읽으면 이동도 하지 않는다 — 옮기기만 하고 정리를 못 하면 보관소가 끝없이 쌓인다
  case "$days" in ''|*[!0-9]*) log "fail 로그 보관 생략 — CI_FAIL_LOG_RETENTION_DAYS 를 읽지 못함('$days', lib/constants.sh 부재?)"; return 0 ;; esac
  logs=$(find "$out" -maxdepth 1 -type f -name '*.log' -mtime +7 2>/dev/null)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    sha="${f##*/}"; sha="${sha%.log}"
    v=$(head -1 "$out/$sha.result" 2>/dev/null)
    [ "$v" = fail ] || continue
    mkdir -p "$arc" 2>/dev/null && mv -f "$f" "$arc/" 2>/dev/null && n=$((n + 1))
  done <<EOF
$logs
EOF
  [ "$n" -gt 0 ] && log "fail 로그 ${n}개 보관 → $arc"
  find "$CACHE/.fail-archive" -type f -mtime +"$days" -delete 2>/dev/null
  return 0
}

slug_of() { printf '%s' "$1" | sed 's#[/ ]#_#g; s#^_##'; }
alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }

# 티켓 이름 <epoch>.<pid>.<sha> → 필드 (프로세스 0)
ticket_pid() { local p="${1#*.}"; printf '%s' "${p%%.*}"; }
ticket_sha() { printf '%s' "${1##*.}"; }
ticket_slug() { local v; v=$(sed -n 's/^slug=//p' "$QDIR/$1" 2>/dev/null); printf '%s' "$v"; }

# 유령 회수 — pid 가 죽은 티켓, pid 가 죽은(또는 pid 없이 2분 넘은) .running.
# 나이 백스톱(CI_QUEUE_TICKET_MAX_AGE, 기본 6h): 비정상 종료 뒤 pid 가 장수 프로세스에 재사용되면
# kill -0 만으로는 영원히 "살아 있는" 티켓이 큐 머리를 막는다 — 정상 대기는 N×수분이라 6h 면 유령.
MAX_AGE="${CI_QUEUE_TICKET_MAX_AGE:-21600}"
reap() {
  local t name now run_t
  now=$(date +%s)
  run_t=$(running_ticket)
  for t in "$QDIR"/*; do
    [ -f "$t" ] || continue
    name="${t##*/}"
    if ! alive "$(ticket_pid "$name")"; then
      rm -f "$t"; log "유령 티켓 회수(pid 사망) $name"
    elif [ "$name" != "${TICKET:-}" ] && [ "$name" != "$run_t" ] && [ $((now - ${name%%.*})) -gt "$MAX_AGE" ]; then
      # 나이 규칙은 남의 대기 티켓에만 — 자기 티켓·실행 중 티켓을 지우면 그 잡이 영원히 스핀한다
      rm -f "$t"; log "유령 티켓 회수(나이 ${MAX_AGE}s 초과) $name"
    fi
  done
  if [ -d "$RUNNING" ]; then
    # 실행권엔 나이 규칙을 두지 않는다 — pid 가 살아 있는 실행 중 잡의 실행권을 뺏으면 다음 잡이 겹쳐
    # 돈다(11c2 테스트가 잡은 결함). pid 재사용으로 굳은 .running 은 그 pid 가 끝나면 풀린다.
    if [ -f "$RUNNING/pid" ]; then
      # 부모가 SIGKILL 로 죽었어도 감시자가 남은 자식을 끝내는 동안(≤11초)은 풀지 않는다 — 다음 잡이 겹쳐 돈다(#694)
      alive "$(cat "$RUNNING/pid" 2>/dev/null)" || alive "$(cat "$RUNNING/watchdog" 2>/dev/null)" || rm -rf "$RUNNING"
    elif [ -n "$(find "$RUNNING" -maxdepth 0 -mmin +2 2>/dev/null)" ]; then
      rm -rf "$RUNNING"
    fi
  fi
}

# 티켓 이름을 실행 순으로(P0 먼저 — 머리 주석) — 글롭이 이미 이름순이고 이름은 ASCII(숫자·점·hex)라 sort 불필요
tickets() {
  local t
  for t in "$QDIR"/*; do [ -f "$t" ] && printf '%s\n' "${t##*/}"; done
}
head_ticket() { local t; for t in "$QDIR"/*; do [ -f "$t" ] && { printf '%s' "${t##*/}"; return; }; done; }
running_ticket() { cat "$RUNNING/ticket" 2>/dev/null; }

# 결과 조회(키=SHA, 슬러그 무관) — 게이트·wait·dedup·closeout-ci-pass 가 전부 이걸 쓴다
cmd_result() {
  [ $# -ge 1 ] || usage
  local r
  for r in "$CACHE"/*/"$1.result"; do
    [ -f "$r" ] || continue
    printf '%s %s\n' "$(cat "$r")" "$r"
    return 0
  done
  echo none; return 1
}

# forget — 결과 캐시 삭제. 규약상 결과 파일을 손으로 지우지 않으므로 이게 재실행 통로다.
cmd_forget() {
  [ $# -ge 1 ] || usage
  local r n=0
  for r in "$CACHE"/*/"$1.result" "$CACHE"/*/"$1.log"; do
    [ -f "$r" ] && { rm -f "$r"; n=$((n + 1)); }
  done
  log "${1:0:8} forget — 파일 ${n}개 삭제(다음 run/push 가 다시 돈다)"
  return 0
}

# status — 한 루프로 전체를 찍고, <sha> 지정 시 그 줄만 골라 running / queued n / none 으로
cmd_status() {
  local want="${1:-}" run_t n t sha line
  mkdir -p "$QDIR" 2>/dev/null
  reap
  run_t=$(running_ticket)
  n=0
  for t in $(tickets); do
    sha=$(ticket_sha "$t")
    if [ "$t" = "$run_t" ]; then line="running $sha $(ticket_slug "$t")"
    else n=$((n + 1)); line="queued $n $sha $(ticket_slug "$t")"; fi
    if [ -z "$want" ]; then printf '%s\n' "$line"
    elif [ "$sha" = "$want" ]; then
      case "$line" in running*) echo running ;; *) echo "queued $n" ;; esac
      return 0
    fi
  done
  [ -n "$want" ] && echo none
  return 0
}

# busy <DIR> — DIR 이 실행 중 bin/ci 의 ROOT 거나 그 안이면 SHA 를 내고 0, 아니면 1. 세션 가드 훅
# (hooks/guard-ci-root.sh, #586)이 "지금 이 워크트리에서 테스트·커밋·삭제를 해도 되나"를 묻는 자리.
# 양쪽 다 pwd -P 로 푼 경로를 비교한다(/tmp ↔ /private/tmp·심링크 경로가 갈리지 않게). 죽은 pid 의
# .running 은 실행 중이 아니다 — reap 과 같은 기준이되, 읽기 전용이라 여기서 치우지는 않는다.
cmd_busy() {
  [ $# -ge 1 ] || usage
  local dir root t
  [ -f "$RUNNING/root" ] && alive "$(cat "$RUNNING/pid" 2>/dev/null)" || return 1
  dir=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  root=$(cat "$RUNNING/root" 2>/dev/null)
  [ -n "$root" ] || return 1
  case "$dir/" in
    "$root"/*) t=$(running_ticket); printf '%s\n' "$(ticket_sha "$t")"; return 0 ;;
  esac
  return 1
}

# commit status 게시 — 실패는 무시(gh 미설치·미인증·원격 부재여도 큐 본연 동작 무손상).
# 머지 게이트는 로컬 캐시로 판정하므로 status 는 표시용.
post_status() {  # <state> <description>
  command -v gh >/dev/null 2>&1 || return 0
  if [ -n "$REPO" ]; then
    gh api "repos/$REPO/statuses/$SHA" -f state="$1" -f context="local-ci" -f description="$2" >/dev/null 2>&1
  else
    # ROOT 가 사라졌으면(워크트리 삭제) 살아남는 공용 git 디렉터리에서 원격을 푼다
    (cd "$ROOT" 2>/dev/null || { [ -n "${GITDIR:-}" ] && cd "$GITDIR" 2>/dev/null; } || exit 0
     gh api "repos/{owner}/{repo}/statuses/$SHA" -f state="$1" -f context="local-ci" -f description="$2") >/dev/null 2>&1
  fi
  return 0
}

# wait — 세션이 "멍하게" 폴링하지 않게 하는 통로. 세션은 이 명령을 **백그라운드 Bash**
# (run_in_background) 로 띄운다 — 결과가 나오면 명령이 끝나고 Claude Code 가 세션을 깨운다.
# CI_QUEUE_WAIT_GRACE: 큐에도 결과도 없는 상태를 몇 초 보고 2 로 끝낼지(훅의 nohup 등록 지연 흡수).
# discard_reason <short> — queue.log 에 남은 그 SHA 의 마지막 폐기 기록(시각 포함 — 같은 SHA 의 옛 폐기일 수 있어
# 시각을 남긴다 · 없으면 빈 문자열). wait 의 "큐 부재" 출력용.
discard_reason() {
  grep -F "$1 폐기" "$CACHE/queue.log" 2>/dev/null | tail -1 | sed 's/ pid=[0-9]* / /'
}
cmd_wait() {
  [ $# -ge 1 ] || usage
  local sha="$1"; shift
  local timeout="${CI_QUEUE_WAIT_TIMEOUT:-7200}" grace="${CI_QUEUE_WAIT_GRACE:-60}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --timeout) timeout="${2:-}"; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$timeout" in ''|*[!0-9]*) log "--timeout 은 정수(초)여야 합니다: '$timeout'"; usage ;; esac
  local short="${sha:0:8}" res st last="" waited=0 none_for=0 verdict path
  while :; do
    if res=$(cmd_result "$sha"); then
      verdict="${res%% *}"; path="${res#* }"
      printf 'ci-queue: %s %s — %s\n' "$short" "$verdict" "$path"
      [ "$verdict" = pass ] && return 0
      printf -- '--- bin/ci 마지막 출력 ---\n%s\n----------------------------\n플레이크·인프라 실패였다면: ci-queue.sh forget %s 뒤 다시 push/run.\n' "$(tail -25 "${path%.result}.log" 2>/dev/null)" "$sha"
      return 1
    fi
    st=$(cmd_status "$sha")
    if [ "$st" != "$last" ]; then
      case "$st" in
        running) printf 'ci-queue: %s 실행 중\n' "$short" ;;
        queued*) printf 'ci-queue: %s 대기열 %s번째\n' "$short" "${st#queued }" ;;
      esac
      last="$st"
    fi
    if [ "$st" = none ]; then
      none_for=$((none_for + POLL))
      if [ "$none_for" -ge "$grace" ]; then
        printf 'ci-queue: %s 큐에 없고 결과도 없음(%s초 관찰) — push 훅이 안 떴거나 HEAD 이동으로 폐기됨.\n재등록: ci-queue.sh run <ROOT> %s\n' "$short" "$grace" "$sha"
        st=$(discard_reason "$short"); [ -n "$st" ] && printf '마지막 폐기 기록: %s\n' "$st"
        return 2
      fi
    else
      none_for=0
    fi
    if [ "$waited" -ge "$timeout" ]; then
      # 타임아웃 시점에 큐에도 없으면 "큐 부재"(2)가 맞다 — 124 는 실행/대기 중인데 시간이 다한 경우만
      if [ "$st" = none ]; then
        printf 'ci-queue: %s 큐에 없고 결과도 없음(타임아웃 %s초) — push 훅이 안 떴거나 HEAD 이동으로 폐기됨.\n재등록: ci-queue.sh run <ROOT> %s\n' "$short" "$timeout" "$sha"
        st=$(discard_reason "$short"); [ -n "$st" ] && printf '마지막 폐기 기록: %s\n' "$st"
        return 2
      fi
      printf 'ci-queue: %s 타임아웃(%s초) — 큐 상태: %s\n' "$short" "$timeout" "$st"
      return 124
    fi
    sleep "$POLL"; waited=$((waited + POLL))
  done
}

# branch_issue <브랜치> — 이름에 든 이슈 번호(없으면 빈 문자열): `…issue-N…` · `…/N` · `…/N-설명` · `…-N`.
branch_issue() {
  printf '%s\n' "$1" | sed -nE \
    -e 's#^(.*[/_-])?issue-([1-9][0-9]{0,6})([^0-9].*)?$#\2#p;t' \
    -e 's#^(.*/)?([1-9][0-9]{0,6})([-_].*)?$#\2#p;t' \
    -e 's#^.*[-_]([1-9][0-9]{0,6})$#\1#p'
}
# p0_query — 0=P0 · 1=아님 · 2=조회 실패. GraphQL 한 번(PR 라벨 · PR 이 닫는 이슈 · 브랜치 이름의 이슈).
# 브랜치 이름의 번호는 추정이라 열린 이슈일 때만 친다. 없는 번호면 gh 가 비0 이어도 나머지 data 는 오므로 본문을 먼저 읽는다.
p0_query() {
  local br num iss="" json rc=0 owner='{owner}' name='{repo}'
  br=$(git -C "$ROOT" symbolic-ref --short -q HEAD) && [ -n "$br" ] || return 2   # detached HEAD — 판정 불가
  num=$(branch_issue "$br")
  [ -n "$num" ] && iss="issue(number:$num){state labels(first:50){nodes{name}}}"
  [ -n "$REPO" ] && { owner="${REPO%%/*}"; name="${REPO#*/}"; }
  cd "$ROOT" || return 2
  # shellcheck disable=SC2016  # $owner 등은 GraphQL 변수
  json=$(gh api graphql -F owner="$owner" -F name="$name" -f branch="$br" -f query='query($owner:String!,$name:String!,$branch:String!){repository(owner:$owner,name:$name){pullRequests(headRefName:$branch,states:OPEN,first:5){nodes{labels(first:50){nodes{name}} closingIssuesReferences(first:20){nodes{labels(first:50){nodes{name}}}}}} '"$iss"'}}') || rc=$?
  printf '%s' "$json" | jq -e '.data.repository | [.pullRequests, (.issue | select(.state? == "OPEN"))] | any(.. | objects; .name? == "P0")' >/dev/null && return 0
  [ "$rc" = 0 ] && return 1
  return 2
}
# p0_lookup — p0_query 를 CI_P0_LOOKUP_TIMEOUT 초 안에서만. 실패·지연은 일반 티켓(비0) — 조회가 CI 를 막지 않는다.
p0_lookup() {
  local limit="${CI_P0_LOOKUP_TIMEOUT:-}" pid deadline rc=0
  case "$limit" in ''|0|*[!0-9]*) return 1 ;; esac
  command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 1
  set -m   # 자기 프로세스 그룹 — 시간 초과 때 gh 까지 한 번에 끝낸다
  ( p0_query ) >/dev/null 2>&1 </dev/null &
  pid=$!
  set +m
  deadline=$((SECONDS + limit))
  while alive "$pid"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      kill -KILL -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null
      log "${SHA:0:8} P0 조회 ${limit}s 초과 — 일반 티켓으로"
      return 1
    fi
    sleep 0.2
  done
  wait "$pid" 2>/dev/null || rc=$?
  [ "$rc" -gt 1 ] && log "${SHA:0:8} P0 조회 실패(exit $rc) — 일반 티켓으로"
  return "$rc"
}
# only_normal_waiting <SHA> — 그 SHA 가 일반 티켓으로만 **대기** 중인가(실행 중·P0 티켓·부재면 거짓)
only_normal_waiting() {
  local t run_t found=1
  run_t=$(running_ticket)
  for t in $(tickets); do
    [ "$(ticket_sha "$t")" = "$1" ] || continue
    [ "$t" = "$run_t" ] && return 1
    case "$t" in 0x*) return 1 ;; esac
    found=0
  done
  return "$found"
}

# mise toolchain — shim 을 PATH 앞에(시스템 ruby 로 Gemfile 파싱이 깨지는 것 방지). 부재 시 무해.
use_mise() {
  if [ -d "$HOME/.local/share/mise/shims" ]; then
    PATH="$HOME/.local/share/mise/shims:$PATH"; export PATH
  fi
}

# ── 차례(티켓 → 실행권 → 자식) — run 과 exec 가 함께 쓴다. 전역: ROOT SLUG LABEL(로그 머리) TICKET CHILD WATCHDOG TIMED_OUT
CHILD=""; WATCHDOG=""

# descendants <pid> — 그 pid 와 자손 전부. selenium 은 chromedriver 를 따로 프로세스 그룹으로 띄워 그룹 신호만으론 크롬이 남는다(#694)
descendants() {
  ps -axo pid=,ppid= | awk -v r="$1" '{ p[$1] = $2 } END { for (x in p) { q = x; n = 0; while (q != r && (q in p) && n++ < 64) q = p[q]; if (q == r) print x } }'
}
# stop_child — 자식 그룹을 TERM(10초 유예 뒤 남으면 KILL)하고, 그룹 밖으로 나간 자손까지 끝낸다.
# 끝날 때까지 기다린다 — 먼저 실행권이 풀리면 다음 잡이 남은 자식과 겹쳐 돈다(큐가 막으려던 바로 그 동시 실행).
stop_child() {
  local pids p i=0
  pids=$(descendants "$CHILD")
  kill -TERM -- "-$CHILD" 2>/dev/null
  while [ "$i" -lt 50 ] && kill -0 -- "-$CHILD" 2>/dev/null; do sleep 0.2; i=$((i + 1)); done
  kill -KILL -- "-$CHILD" 2>/dev/null
  for p in $pids; do kill -KILL "$p" 2>/dev/null; done
}
cleanup() {
  if [ -n "$CHILD" ] && alive "$CHILD"; then stop_child; fi
  [ -n "$WATCHDOG" ] && kill -TERM -- "-$WATCHDOG" 2>/dev/null
  rm -f "$QDIR/$TICKET"
  [ "$(cat "$RUNNING/pid" 2>/dev/null)" = "$$" ] && rm -rf "$RUNNING"
}

# open_ticket <키> <p0|""> [명령 표시] — 티켓을 내고 정리 trap 을 건다. 1=쓸 수 없음
open_ticket() {
  if [ -n "$2" ]; then TICKET=$(printf '0x%08x.%010d.%s' "$(date +%s)" "$$" "$1")
  else TICKET=$(printf '%010d.%010d.%s' "$(date +%s)" "$$" "$1"); fi
  if ! printf 'slug=%s\n' "$SLUG${3:+ $3}" > "$QDIR/$TICKET" 2>/dev/null; then
    log "$LABEL 티켓을 쓸 수 없음($QDIR — 권한/디스크?)"; return 1
  fi
  trap cleanup EXIT
  trap 'log "$LABEL 중단(INT/TERM)"; cleanup; exit 130' INT TERM
}

# wait_turn — 내 티켓이 맨 앞이고 .running 을 내가 만들 때까지 기다린다. 1=티켓 소실
wait_turn() {
  while :; do
    reap
    if [ ! -f "$QDIR/$TICKET" ]; then log "$LABEL 내 티켓이 사라짐(외부 삭제?) — 포기"; return 1; fi
    if [ "$(head_ticket)" = "$TICKET" ] && mkdir "$RUNNING" 2>/dev/null; then
      # ticket·root 를 먼저, pid 를 마지막에 — busy 는 pid 생존으로 "실행 중"을 읽으므로 반쯤 쓴 기록을 못 본다.
      # (pid 없는 .running 은 reap 이 2분 뒤에야 치우므로 이 몇 ms 의 틈은 안전하다.)
      printf '%s' "$TICKET" > "$RUNNING/ticket"
      printf '%s' "$ROOT" > "$RUNNING/root.$$" && mv "$RUNNING/root.$$" "$RUNNING/root"
      # pid 는 임시 파일 → mv 로 원자 기록(O_TRUNC 직후 빈 파일을 남의 reap 이 "죽음"으로 읽는 창 제거)
      echo "$$" > "$RUNNING/pid.$$" && mv "$RUNNING/pid.$$" "$RUNNING/pid"
      return 0
    fi
    sleep "$POLL"
  done
}

# run_child <명령…> — ROOT 에서 실행 상한(#611) 안에 돌리고 그 종료 코드를 돌려준다. 상한을 넘겼으면 TIMED_OUT=1.
# CI_QUEUE_HELD = 내 티켓 — 자식이 다시 부른 exec 가 "차례를 이미 쥐었다" 를 안다(cmd_exec).
run_child() {
  local limit="${CI_RUN_TIMEOUT:-}" rc=0 tmark="$RUNNING/timeout.$$"   # pid 붙임 — 다음 잡의 .running 에 잘못 써도 그 잡은 자기 이름만 본다
  TIMED_OUT=""; WATCHDOG=""
  # 자식은 자기 프로세스 그룹(set -m)으로 — TERM 시 아래 ruby/rails 손자까지 한 번에 죽인다
  set -m
  (cd "$ROOT" && CI_QUEUE_HELD="$TICKET" exec "$@") </dev/null &
  CHILD=$!
  # 감시자도 자기 그룹이라 정상 종료 시 그룹째 걷어 그 sleep 까지 지운다. 부모가 SIGKILL 로 죽으면(정리 trap 이 안 돈다)
  # 감시자가 자식을 끝낸다. 상한을 못 읽으면(constants 부재) 상한 없이 돈다(종전 동작).
  case "$limit" in
    ''|0|*[!0-9]*) log "$LABEL 실행 상한 없음 — CI_RUN_TIMEOUT 을 읽지 못함('$limit', lib/constants.sh 부재?)" ;;
    *)
      ( deadline=$((SECONDS + limit))
        while [ "$SECONDS" -lt "$deadline" ] && alive "$$"; do sleep 1; done
        alive "$$" && : > "$tmark"
        stop_child
      ) >/dev/null 2>&1 </dev/null &
      WATCHDOG=$!
      echo "$WATCHDOG" > "$RUNNING/watchdog" ;;
  esac
  set +m
  wait "$CHILD" || rc=$?
  CHILD=""
  if [ -n "$WATCHDOG" ]; then
    # 초과였으면 감시자가 유예·KILL 을 마칠 때까지(≤10초) 기다려 손자까지 정리되게, 아니면 감시자를 걷는다
    if [ -f "$tmark" ]; then TIMED_OUT=1; wait "$WATCHDOG" 2>/dev/null; else kill -TERM -- "-$WATCHDOG" 2>/dev/null; fi
    WATCHDOG=""
  fi
  return "$rc"
}

# exec [--root <DIR>] [--p0] -- <명령…> (#694) — bin/ci 가 아닌 무거운 명령(화면 테스트)도 같은 줄에서 돌린다.
# 티켓 키는 `exec-<HEAD>` 다 — 맨 SHA 를 쓰면 같은 커밋의 run·wait 이 이 티켓을 자기 bin/ci 로 알고 기다린다.
cmd_exec() {
  local p0="" rc=0 start
  ROOT="$PWD"; REPO=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --root) [ $# -ge 2 ] || usage; ROOT="$2"; shift 2 ;;
      --p0)   p0=1; shift ;;
      --)     shift; break ;;
      *)      usage ;;
    esac
  done
  [ $# -ge 1 ] || usage
  ROOT=$(cd "$ROOT" 2>/dev/null && pwd -P) || { log "exec ROOT 없음"; return 3; }
  use_mise
  # 차례를 쥔 실행의 안쪽이면 바로 — 기다리면 바깥이 끝나지 않아 교착한다. 티켓까지 맞춰 봐서, 바깥이 이미 끝난 뒤
  # 남은 프로세스(데몬)의 환경변수로는 줄을 건너뛰지 못한다. 상한·정리는 바깥 실행의 것.
  if [ -n "${CI_QUEUE_HELD:-}" ] && [ "$CI_QUEUE_HELD" = "$(running_ticket)" ] && alive "$(cat "$RUNNING/pid" 2>/dev/null)"; then
    cd "$ROOT" || return 3
    exec "$@"
  fi
  mkdir -p "$QDIR" 2>/dev/null
  SLUG=$(slug_of "$ROOT")
  SHA=$(git -C "$ROOT" rev-parse -q --verify HEAD 2>/dev/null) || SHA=none
  LABEL="exec-${SHA:0:8}"
  if [ -z "$p0" ]; then p0_lookup && p0=1; fi
  open_ticket "exec-$SHA" "$p0" "$(printf '%s' "$*" | tr '\n' ' ')" || return 3
  log "$LABEL 대기열 등록${p0:+ (P0)}: $(printf '%s' "$*" | tr '\n' ' ') @ $ROOT"
  wait_turn || return 3
  [ -d "$ROOT" ] || { log "$LABEL ROOT 사라짐: $ROOT"; return 3; }
  start=$SECONDS
  run_child "$@" || rc=$?
  if [ -n "$TIMED_OUT" ]; then
    log "$LABEL 인프라: 실행 시간 초과 — ${CI_RUN_TIMEOUT}s 상한(CI_RUN_TIMEOUT) 을 넘겨 종료, 코드 판정이 아니다"
    return 4
  fi
  log "$LABEL 끝 exit $rc ($((SECONDS - start))s)"
  return "$rc"
}

cmd_run() {
  [ $# -ge 2 ] || usage
  ROOT="$1"; SHA="$2"; shift 2
  SLUG=""; REPO=""
  local p0=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --slug) SLUG="${2:-}"; shift 2 ;;
      --repo) REPO="${2:-}"; shift 2 ;;
      --p0)   p0=1; shift ;;
      *) usage ;;
    esac
  done
  [ -d "$ROOT" ] || { log "ROOT 없음: $ROOT"; return 3; }
  ROOT=$(cd "$ROOT" && pwd -P)
  [ -n "$SLUG" ] || SLUG=$(slug_of "$ROOT")
  local out="$CACHE/$SLUG" short="${SHA:0:8}" rc res
  RESULT="$out/$SHA.result"
  mkdir -p "$out" "$QDIR" 2>/dev/null
  archive_fail_logs "$out" "$SLUG"                      # prune 전에 fail 로그만 보관소로 (#585)
  find "$out" -type f -mtime +7 -delete 2>/dev/null   # 7일 지난 캐시 prune

  use_mise

  # dedup — 이미 검사됐거나(어느 슬러그든) 같은 SHA 가 큐에 있으면 그 결과를 기다린다(bin/ci 1회).
  # wait 가 2(큐에도 결과도 없음)로 돌아올 때만 내 티켓으로 진행한다.
  # 예외(#692): 내가 P0 인데 같은 SHA 가 일반 티켓으로만 줄 서 있으면 기다리지 않고 P0 티켓을 낸다(남의 티켓은 개명하지
  # 않는다 — 주인이 "티켓 소실" 로 죽는다). 뒤의 일반 티켓은 차례가 오면 아래 결과 재확인에서 재실행 없이 끝난다.
  if [ -z "$p0" ] && ! cmd_result "$SHA" >/dev/null; then p0_lookup && p0=1; fi
  reap
  rc=2
  if [ -z "$p0" ] || cmd_result "$SHA" >/dev/null || ! only_normal_waiting "$SHA"; then
    rc=0; CI_QUEUE_WAIT_GRACE="$POLL" cmd_wait "$SHA" >/dev/null || rc=$?
  fi
  case "$rc" in
    0|1) log "$short 이미 검사됨"; return "$rc" ;;
    2) ;;
    *) log "$short 같은 SHA 의 다른 잡을 기다리다 실패(exit $rc)"; return "$rc" ;;
  esac

  LABEL="$short"
  open_ticket "$SHA" "$p0" || return 3

  local pos
  pos=$(cmd_status "$SHA"); pos="${pos#queued }"
  post_status pending "로컬 CI 대기열 ${pos}번째"
  log "$short 대기열 ${pos}번째${p0:+ (P0)}"

  if ! wait_turn; then post_status error "로컬 CI 대기 중단 — 큐 티켓 소실"; return 3; fi

  # 실행권을 쥔 뒤 결과 재확인 — 같은 SHA 를 서브초 간격으로 두 프로세스가 run 하면 dedup 을 둘 다
  # 통과해 티켓이 둘 생긴다. 앞 잡이 끝났으면 그 결과를 쓰고 bin/ci 를 다시 돌리지 않는다.
  if res=$(cmd_result "$SHA"); then
    log "$short 실행권 획득 시점에 결과가 이미 있음(${res%% *}) — 재실행 생략"
    [ "${res%% *}" = pass ]; return $?
  fi
  # 실행 직전 검사 — 큐가 push↔실행 간격을 늘리므로 "워킹트리 ≠ SHA" 를 여기서 닫는다
  if [ ! -d "$ROOT" ]; then log "$short ROOT 사라짐: $ROOT"; return 3; fi
  local head
  if ! head=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null) || [ -z "$head" ]; then
    log "$short ROOT 에서 HEAD 를 읽지 못함(git 손상·잠금?): $ROOT"
    post_status error "로컬 CI 실행 불가 — ROOT 에서 HEAD 를 읽지 못함"
    return 3
  fi
  if [ "$head" != "$SHA" ]; then
    # 새 push 가 자기 티켓을 냈거나, push 뒤 로컬에서만 커밋/amend 한 경우(그땐 PR head 가 여전히 이
    # SHA 인데 결과가 안 생긴다 — 다시 push 하거나 그 커밋을 체크아웃하고 run). 어느 쪽인지 여기선 모른다.
    log "$short 폐기 — 실행 시점 HEAD 가 ${head:0:8} ≠ $short (새 push 가 있었거나 로컬 HEAD 만 움직임)"
    post_status error "로컬 CI 폐기 — 실행 시점 HEAD ≠ $short (다시 push 하거나 ci-queue.sh run)"
    return 2
  fi
  # 워킹트리 청결 — bin/ci 는 커밋이 아니라 워킹트리 파일을 돌린다. 미커밋 변경(추적 수정·gitignore 밖 새 파일)이
  # 있으면 판정 대상이 "SHA + 그 변경" 인데 결과는 SHA 이름으로 남아 머지 게이트를 속인다(#640 — 커밋에서 빠진
  # 두 줄이 워킹트리에만 있어 pass 로 머지된 BoDAT #8207). HEAD 이동과 같은 폐기다.
  # --untracked-files=all · --ignore-submodules=none: 설정(showUntrackedFiles=no · 서브모듈 ignore=dirty)이 검사를 끄지 못하게 · --no-optional-locks: 읽기만(index.lock 안 잡음).
  # status 자체가 실패하면(index 손상·잠금) 빈 출력을 "깨끗함"으로 읽지 않는다 — HEAD 못 읽음과 같은 실행 불가(3).
  local dirty
  if ! dirty=$(git --no-optional-locks -C "$ROOT" status --porcelain --untracked-files=all --ignore-submodules=none 2>/dev/null); then
    log "$short ROOT 에서 git status 실패(index 손상·잠금?): $ROOT — $(git -C "$ROOT" status --porcelain 2>&1 >/dev/null | head -1)"
    post_status error "로컬 CI 실행 불가 — 워킹트리 상태를 읽지 못함"
    return 3
  fi
  if [ -n "$dirty" ]; then
    local n
    n=$(printf '%s\n' "$dirty" | wc -l | tr -d ' ')
    log "$short 폐기 — 워킹트리에 커밋하지 않은 변경 ${n}개: $(printf '%s\n' "$dirty" | head -3 | tr '\n' ' ')"
    post_status error "로컬 CI 폐기 — 워킹트리에 커밋하지 않은 변경 ${n}개 (커밋하거나 gitignore 뒤 다시 push)"
    return 2
  fi

  # 워크트리면 공용 git 디렉터리(메인 .git)는 워크트리 삭제 뒤에도 남는다 — ROOT 소실 시 status 게시용
  GITDIR=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  post_status pending "bin/ci 실행 중 (로컬)"
  local start verdict dur
  start=$SECONDS
  if run_child bin/ci >"$out/$SHA.log" 2>&1; then verdict=pass; else verdict=fail; fi
  dur=$(( SECONDS - start ))
  if [ -n "$TIMED_OUT" ]; then
    # 시간 초과 — 원인(무한 재귀·교착 등)과 무관하게 코드 판정이 아니다. ROOT 소실과 같게 결과를 남기지 않는다
    # (같은 SHA 의 재실행이 가짜 fail 을 dedup 으로 물려받지 않게).
    printf '\n인프라: 실행 시간 초과 — %ss 상한(CI_RUN_TIMEOUT) 을 넘겨 종료, 이 판정은 코드 판정이 아니다(결과 미기록)\n' "$CI_RUN_TIMEOUT" >> "$out/$SHA.log"
    log "$short 실행 시간 초과(${dur}s, 상한 ${CI_RUN_TIMEOUT}s) — 프로세스 그룹 종료, 결과 미기록"
    post_status error "로컬 CI 무효 — 실행 시간 초과"
    return 4
  fi
  if [ ! -d "$ROOT" ]; then
    # 실행 중 ROOT 삭제(#586) — pass 든 fail 이든 코드 판정이 아니다(마지막 파일 접근 뒤 삭제면 pass 로도 끝난다).
    # 로그 파일은 캐시 쪽이라 남아 있다.
    printf '\n인프라: ROOT 소실 — bin/ci 실행 중 %s 가 사라져 이 판정(%s)은 코드 판정이 아니다(결과 미기록)\n' "$ROOT" "$verdict" >> "$out/$SHA.log"
    log "$short ROOT 소실(실행 중 삭제, ${dur}s) — 결과 미기록: $ROOT"
    [ -n "$REPO" ] || [ -n "$GITDIR" ] || log "$short ROOT 소실 — 원격을 풀 git 디렉터리가 없어 commit status 를 게시하지 못함(pending 이 남는다)"
    post_status error "로컬 CI 무효 — 실행 중 ROOT(워크트리) 소실"
    return 3
  fi
  printf '%s\n' "$verdict" > "$RESULT"
  if [ "$verdict" = pass ]; then
    post_status success "bin/ci 통과 (로컬, ${dur}s)"
  else
    post_status failure "bin/ci 실패 (로컬, ${dur}s) — 로그: ~/.claude/.local-ci/$SLUG"
  fi
  log "$short $verdict (${dur}s) → $RESULT"
  if command -v osascript >/dev/null 2>&1; then
    local name="${ROOT##*/}"
    if [ "$verdict" = pass ]; then
      osascript -e "display notification \"로컬 CI 통과 $short\" with title \"✅ $name\"" >/dev/null 2>&1
    else
      osascript -e "display notification \"로컬 CI 실패 $short — bin/ci 로그 확인\" with title \"❌ $name\"" >/dev/null 2>&1
    fi
  fi
  [ "$verdict" = pass ]
}

[ $# -ge 1 ] || usage
case "$1" in
  run)    shift; cmd_run "$@" ;;
  status) shift; cmd_status "$@" ;;
  result) shift; cmd_result "$@" ;;
  wait)   shift; cmd_wait "$@" ;;
  forget) shift; cmd_forget "$@" ;;
  busy)   shift; cmd_busy "$@" ;;
  exec)   shift; cmd_exec "$@" ;;
  *)      usage ;;
esac
