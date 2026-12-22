#!/usr/bin/env bash
# ci-gate-before-pr-merge.sh — `gh pr merge` 직전 게이트.
#
#  • 로컬 CI 세팅된 레포(실행 가능한 bin/ci 보유 — 언어 무관.
#    예: BoDAT=Rails 8 네이티브, Temphra=폴리글롯 스크립트):
#      local-ci.sh 가 push 때 캐시한 PR head SHA 의 결과로 판정.
#      pass=통과 / fail=차단(실패 스텝) / 진행중=차단 / 없음=차단. GitHub Actions 미사용.
#  • 그 외 레포:
#      기존 동작 — GitHub statusCheckRollup(Actions/commit status)으로 판정.
#
# 차단은 exit 2 + stderr(다음 턴에 Claude/사용자가 즉시 인지). PreToolUse(Bash, if: gh pr merge*).
set -u
input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null)
[ -z "$cmd" ] && cmd=$(printf '%s' "$input" \
  | sed -n 's/.*"command"[[:space:]]*:[[:space:]]*"\(.*\)".*/\1/p' | head -1)
# 줄 연속(\ + 줄바꿈)은 셸이 지우고 잇는다 — 이은 글자로 판정해야 `c\<줄바꿈>d` 같은 cd 가 숨지 않는다.
cmd=${cmd//$'\\\n'/}

# self-filter — settings 의 if 매칭이 빠진 경로에서도 안전하게 패스스루.
printf '%s' "$cmd" \
  | grep -qE '(^|[[:space:];|&])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)' \
  || exit 0

# --repo 플래그 (#47) — closeout 등 계정 전체 머저는 cwd 밖 레포 PR을 머지한다.
# 있으면 조회·캐시 경로를 그 레포 기준으로 잡고, 없으면 cwd 기준(기존 동작 100% 보존).
# gh 의 줄임형 -R 도 같은 플래그다(-R o/r · -R=o/r).
# 머지 명령 자신의 조각(머지 글자부터 다음 ; & | 줄바꿈 앞까지)에서만 읽는다 — 앞 명령의 -R(`gh pr view 1 -R a;
# gh pr merge 5`)을 머지의 것으로 읽으면 다른 레포를 판정한다. 그 조각에서 # 뒤에 레포 플래그가 오면 주석 속
# 가짜와 진짜를 가를 수 없어 차단한다. 명령 안의 GH_REPO 는 -R 없이 레포를 바꾸므로 -R 을 요구한다.
# 머지 명령은 조각 맨 앞이어야 한다 — 앞에 낱말이 붙으면(`env -C d`·`bash -c '…`·`git -C d … alias`·`x=$(`)
# 다른 폴더·레포에서 돌 수 있어 판정할 수 없다(fail-closed).
merge_seg=$(printf '%s\n' "$cmd" \
  | awk '{ s = s $0 "\n" } END { if (match(s, /(^|[^[:alnum:]_.-])gh[[:space:]]+pr[[:space:]]+merge/)) print substr(s, RSTART) }' \
  | awk '{ print; exit }' | sed -E 's/[;&|].*//')
merge_lead=$(printf '%s\n' "$cmd" | awk '{ s = s $0 "\n" } END {
  if (!match(s, /(^|[^[:alnum:]_.-])gh[[:space:]]+pr[[:space:]]+merge/)) exit
  p = substr(s, 1, RSTART); if (substr(s, RSTART, 2) == "gh") p = substr(s, 1, RSTART - 1)
  l = ""; for (i = length(p); i > 0; i--) { c = substr(p, i, 1); if (index(";&|(\n", c)) break; l = c l }
  print l }')
case "$merge_lead" in
  *[![:space:]]*)
    printf 'gh pr merge 앞에 다른 낱말(%s)이 붙어 있어 어느 폴더·레포에서 실행될지 확정할 수 없습니다 — 차단합니다.\ngh pr merge 를 단독 명령(필요하면 -R owner/repo)으로 다시 시도하세요.\n' "$merge_lead" >&2
    exit 2 ;;
esac
if printf '%s\n' "$merge_seg" | grep -qE '(^|[[:space:]])#.*(--repo|-R)'; then
  printf 'gh pr merge 명령의 주석(#) 뒤에 레포 플래그가 있어 진짜 대상 레포를 확정할 수 없습니다 — 차단합니다.\n주석을 빼고 다시 시도하세요.\n' >&2
  exit 2
fi
flag_repo=$(printf '%s' "$merge_seg" | sed -n -E 's/(^|.*[[:space:]])(--repo|-R)[ =]+([^ ]+).*/\3/p' | head -1)
if [ -z "$flag_repo" ] && printf '%s\n' "$cmd" | grep -q 'GH_REPO'; then
  printf 'gh pr merge 와 같은 명령에 GH_REPO 가 있어 PR 의 레포를 확정할 수 없습니다 — 차단합니다.\ngh pr merge 에 -R owner/repo 를 붙여 다시 시도하세요.\n' >&2
  exit 2
fi
gh_pr_view() {  # $1=대상, 이후=추가 인자. flag_repo 있으면 --repo 주입.
  if [ -n "$flag_repo" ]; then gh pr view "$1" --repo "$flag_repo" "${@:2}"
  else gh pr view "$1" "${@:2}"; fi
}

# 명령 안의 cd — 훅은 셸보다 먼저, 세션 폴더에서 돈다. `cd <다른 레포> && gh pr merge N` 의 cd 를
# 무시하면 세션 레포의 같은 번호를 판정한다(그게 CI 초록 PR 이면 게이트 우회). -R 이 없고 명령에
# cd·pushd·popd 낱말이 있으면: 셸 의미를 흉내 내지 않고 **단순한 형태만** 따른다 — 머지 명령이 하나이고,
# 머지 앞이 `;`·`&&`·줄바꿈으로만 이어지며, cd 낱말이 든 조각이 전부 `cd <폴더>` 꼴일 때. 그 cd 들을
# 차례로 따라가 도착한 폴더로 옮기면 아래 gh·git 조회가 전부 그 폴더 기준이 된다. 그 밖(||·파이프·
# 서브셸·$(...)·백틱·& 배경·builtin cd·변수·따옴표·cd -·없는 폴더·머지 여러 번)은 -R 을 요구하며
# 차단한다(fail-closed — 잘못 통과는 치명적, 헛차단은 -R 한 번이면 풀린다). 낱말이 없으면 기존 동작.
if [ -z "$flag_repo" ]; then
  cd_word='(^|[^[:alnum:]_.-])(cd|pushd|popd)([^[:alnum:]_.-]|$)'
  if printf '%s\n' "$cmd" | tr -d "\"'\\\\" | grep -qE "$cd_word"; then
    deny_cd() {
      printf 'gh pr merge 와 같은 명령에 cd 가 있는데 형태(%s)를 확정할 수 없어 PR 의 레포를 알 수 없습니다 — 차단합니다.\ngh pr merge 에 -R owner/repo 를 붙여 다시 시도하세요.\n' "$1" >&2
      exit 2
    }
    merges=$(printf '%s\n' "$cmd" | grep -oE '(^|[^[:alnum:]_.-])gh[[:space:]]+pr[[:space:]]+merge' | wc -l | tr -d ' ')
    [ "$merges" = 1 ] || deny_cd "gh pr merge ${merges}번"
    prefix=$(printf '%s\n' "$cmd" \
      | awk '{ s = s $0 "\n" } END { if (match(s, /(^|[^[:alnum:]_.-])gh[[:space:]]+pr[[:space:]]+merge/)) {
          p = substr(s, 1, RSTART); if (substr(s, RSTART, 2) == "gh") p = substr(s, 1, RSTART - 1); print p } }')
    if printf '%s\n' "$prefix" | tr -d "\"'\\\\" | grep -qE "$cd_word"; then
      # 따옴표·백슬래시(셸이 지우고 잇는다)·here-doc(<)·CDPATH 도 셸과 같게 해석할 수 없어 차단한다.
      printf '%s\n' "$prefix" | grep -qE '\|\||[|(){}`#<"'\''\\]|\$\(|(^|[^&])&([^&]|$)|CDPATH' \
        && deny_cd '||·파이프·서브셸·$(...)·백틱·&·주석·따옴표·백슬래시·here-doc·CDPATH 중 하나'
      # && 뒤의 cd 는 앞 명령이 성공해야 실행된다 — 앞도 cd(폴더 확인됨)일 때만 따르고, 아니면 차단
      # (`false && cd x` 를 따르면 셸이 안 간 폴더를 판정한다). && 뒤 줄바꿈도 이어진 것으로 본다.
      cd_targets=$(printf '%s\n' "$prefix" \
        | awk '{ gsub(/&&/, "\n\001"); gsub(/;/, "\n"); print }' \
        | awk -v re="$cd_word" '{
            line = $0; and_ = 0
            if (substr(line, 1, 1) == "\001") { and_ = 1; line = substr(line, 2) }
            sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line)
            if (line == "") { if (and_) pend = 1; next }
            if (pend) { and_ = 1; pend = 0 }
            n = split(line, f, /[[:space:]]+/)
            iscd = (f[1] == "cd" && n <= 2)
            if (line ~ re && !iscd) { print "!" line; prev = 0; next }
            if (iscd && and_ && !prev) { print "!&& " line; prev = 0; next }
            if (iscd) { print (n < 2 ? "~" : f[2]); prev = 1 } else prev = 0
          }')
      d=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
      [ -z "$d" ] && d=$(pwd)
      while IFS= read -r t; do
        case "$t" in
          "!"*) deny_cd "${t#!}" ;;
          *[\$\`\"\'\\*?]* | -*) deny_cd "cd $t" ;;
          "~") t=$HOME ;;
          "~/"*) t="$HOME/${t#\~/}" ;;
        esac
        d=$(cd "$d" 2>/dev/null && cd "$t" >/dev/null 2>&1 && pwd) || deny_cd "cd $t"
      done <<EOF
$cd_targets
EOF
      cd "$d" || deny_cd "cd $d"
    fi
  fi
fi

# PR 대상 추출 — `gh pr merge` 는 <번호>·<URL>·<브랜치명> 을 모두 받는다.
# "gh pr merge" 뒤 첫 비플래그 토큰이 대상 (플래그만 있으면 현재 브랜치 PR).
# 띄어 쓴 레포 플래그(-R o/r · --repo o/r)는 값까지 건너뛴다 — 값을 대상으로 읽으면 차단된다.
target=$(printf '%s' "$cmd" | awk '{
  for (i = 1; i <= NF - 2; i++)
    if ($i ~ /(^|[;|&])gh$/ && $(i+1) == "pr" && $(i+2) == "merge") {
      for (j = i + 3; j <= NF; j++) {
        if ($(j) == "-R" || $(j) == "--repo") { j++; continue }
        if ($(j) !~ /^-/) { print $(j); exit }
      }
      exit
    }
}')
if [ -n "$target" ]; then
  case "$target" in
    *[!0-9]*) # URL·브랜치명 — gh 로 PR 번호 해석 (gh pr view 도 세 형태 모두 받음)
      pr_num=$(gh_pr_view "$target" --json number 2>/dev/null | jq -r '.number // empty') ;;
    *) pr_num=$target ;;
  esac
else
  # 대상 인자 없이 호출 — 현재 브랜치의 PR.
  pr_num=$(gh pr view --json number 2>/dev/null | jq -r '.number // empty')
fi
# PR 식별 불가 — fail-closed. (통과시키면 URL/브랜치 머지가 게이트를 우회한다.)
if [ -z "$pr_num" ]; then
  printf 'gh pr merge 대상(%s)의 PR 번호를 확인할 수 없어 게이트 판정 불가 — 차단합니다.\nPR 번호로 다시 시도하거나 네트워크/인증(gh auth status)을 확인하세요.\n' \
    "${target:-현재 브랜치}" >&2
  exit 2
fi

# scripts/ 위치 — local-ci.sh 와 같은 규칙: ISSUE_RUNNER_SCRIPTS 환경변수 → 이 훅 파일
# (심링크면 따라간 실제 위치)의 ../scripts → 설치 경로(README 설치 계약).
src="$0"
while [ -L "$src" ]; do
  d=$(cd "$(dirname "$src")" && pwd); src=$(readlink "$src")
  case "$src" in /*) ;; *) src="$d/$src" ;; esac
done
find_script() {  # <name> → 실행 가능한 경로 또는 빈 문자열
  local cand
  for cand in "${ISSUE_RUNNER_SCRIPTS:-}" "$(cd "$(dirname "$src")/.." && pwd)/scripts" "$HOME/.claude/skills/issue-runner/scripts"; do
    [ -n "$cand" ] && [ -x "$cand/$1" ] && { printf '%s' "$cand/$1"; return; }
  done
}

# ── 문서 전용 PR 면제 (docs-only) ────────────────────────────────────
# 변경 파일이 전부 문서(Plans/·Docs/·*.md)면 CI 게이트를 건너뛴다 — 코드 변경 0 이라
# 테스트 영향이 없다(문서는 복잡한 CI 절차 없이 머지·배포). 조회 실패는 바로 아래에서
# 차단되고(#637), 빈 목록은 면제하지 않고(fail-safe) 아래 정상 게이트로 떨어진다. 코드 파일이 하나라도
# 섞이면 nondoc 이 잡혀 게이트가 그대로 적용된다.
pr_json=$(gh_pr_view "$pr_num" --json body,files,url 2>/dev/null)
# 본문·파일 조회 자체가 실패하면 아래 (no-issue) 규칙을 판정할 수 없다 — 차단(fail-closed, #637).
if ! printf '%s' "$pr_json" | jq -e 'type == "object"' >/dev/null 2>&1; then
  printf 'PR #%s 의 본문·변경 파일을 조회할 수 없어 게이트 판정 불가 — 차단합니다(gh pr view 실패). 네트워크/인증을 확인하세요.\n' "$pr_num" >&2
  exit 2
fi
files=$(printf '%s' "$pr_json" | jq -r '.files[].path // empty' 2>/dev/null)

# ── 코드 변경 + (no-issue) 거부 (#637) ──────────────────────────────
# `(no-issue)` 는 문서 레인(바뀐 파일이 전부 .md·.html)용 표기다. deploy-cycle 이 수집하는
# 레포(deploy-wait 라벨 실재)에서 코드 PR 이 이 표기로 머지되면 배포 대기 이슈가 없어 그
# 커밋에서 승격이 멈추고 뒤 커밋까지 함께 묶인다(BoDAT #7662 → 11-15 승격 정지). 문서 전용
# 면제(아래 — Plans/·Docs/ 도 면제)보다 먼저 본다: 이 규칙의 "문서" 는 .md·.html 뿐이다.
# 명시 통로: 본문 전용 줄 `배포 대기: 머지 뒤 발행` — 이 검사만 건너뛰고(CI 게이트는 그대로),
# 머지 뒤 hooks/deploy-wait-after-merge.sh 가 발행 명령을 요구한다. 그 훅은 머지 명령 직후 한 번만
# 돌아 나중의 머지를 못 보므로 `--auto` 와는 같이 쓸 수 없다(merge queue 로 OPEN 이 남는 경우는
# 그 훅이 "머지가 끝나면 발행하라" 로 남긴다).
# 라벨 조회는 코드 파일이 있을 때만 한다 — 문서만 바꾼 PR 은 라벨 API 상태와 무관하게 지금처럼 통과.
# 레포의 변경 레인(`script/change-lane --pr`, #661)이 정확히 docs·ops 면 코드 파일이 있어도 거부하지 않는다 —
# 장치 레인(BoDAT ops)은 배포 대기 이슈가 필요 없다(closeout 4단계와 같은 판정). 레인 판정 실패·빈 출력·code 는 거부.
# 판정 불가(파일 목록 없음·라벨 조회 비-404 실패·레포 미상)는 전부 거부 — fail-closed.
body=$(printf '%s' "$pr_json" | jq -r '.body // empty' 2>/dev/null | tr -d '\r')
if printf '%s\n' "$body" | grep -qF '(no-issue)'; then
  pr_repo=$flag_repo
  [ -z "$pr_repo" ] && pr_repo=$(printf '%s' "$pr_json" | jq -r '.url // empty' 2>/dev/null \
    | sed -n -E 's#^https://[^/]+/([^/]+/[^/]+)/pull/[0-9]+.*#\1#p')
  deny_noissue() {  # $1=사유
    printf 'PR #%s 머지 거부 — %s\n코드 변경은 배포 대기 이슈가 필요하다 — 구현 이슈를 만들어 본문의 `(no-issue)` 를 `Closes #N` 으로 바꾸거나, 머지 직후 `deploy-wait-issue.sh` 로 발행할 것.\n후자는 본문에 전용 줄 `배포 대기: 머지 뒤 발행` 을 넣고(`--auto` 없이) 머지한 뒤 바로:\n  ~/.claude/skills/issue-runner/scripts/deploy-wait-issue.sh %s %s --sha <머지 SHA> --title <한 줄 요약> --summary-file <변경요약 파일> --items-file <항목 파일|없음>\n' \
      "$pr_num" "$1" "${pr_repo:-<owner/repo>}" "$pr_num" >&2
    exit 2
  }
  # 레포가 정한 변경 레인(#661) — closeout 4단계와 같은 판정(repo-script.sh → script/change-lane). docs·ops 면
  # 배포 대기 이슈가 필요 없다. stdout 만 내고, 스크립트 부재·판정 실패는 non-zero(호출부가 code 로 읽어 거부).
  change_lane() {
    local rs; rs=$(find_script repo-script.sh)
    [ -n "$rs" ] && "$rs" "$pr_repo" script/change-lane --pr "$pr_num" 2>/dev/null
  }
  escape=0
  printf '%s\n' "$body" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -qxF '배포 대기: 머지 뒤 발행' && escape=1
  [ -z "$files" ] && deny_noissue '본문에 (no-issue) 가 있는데 변경 파일 목록을 조회하지 못해 판정 불가.'
  nonweb=$(printf '%s\n' "$files" | grep -vE '\.(md|html)$' | head -1)
  if [ -n "$nonweb" ]; then
    [ -z "$pr_repo" ] && deny_noissue '본문에 (no-issue) 가 있는데 PR 의 레포를 확인하지 못해 판정 불가.'
    # deploy-cycle 수집 레포 판정 — REST 정확 조회. 404 만 "수집 밖"(deploy-wait-issue.sh #570 과 같은 읽기).
    lbl_err=$(gh api "repos/$pr_repo/labels/deploy-wait" 2>&1 >/dev/null); lbl_rc=$?
    if [ "$lbl_rc" != 0 ] && printf '%s\n' "$lbl_err" | grep -q 'HTTP 404'; then
      :  # deploy-wait 라벨 없는 레포 — deploy-cycle 이 안 보므로 이 규칙 밖
    elif [ "$lbl_rc" != 0 ]; then
      deny_noissue "본문에 (no-issue) 가 있는데 $pr_repo 의 deploy-wait 라벨 조회가 실패해 판정 불가($(printf '%s' "$lbl_err" | tail -1))."
    elif lane=$(change_lane) && { [ "$lane" = docs ] || [ "$lane" = ops ]; }; then
      printf 'PR #%s (no-issue) — 코드 파일이 있지만 레포의 변경 레인이 %s(script/change-lane) — 배포 대기 이슈 불필요.\n' "$pr_num" "$lane" >&2
    elif [ "$escape" = 0 ]; then
      deny_noissue "본문에 (no-issue) 가 있는데 코드 변경이 있다($nonweb)."
    elif printf '%s' "$cmd" | grep -qE '(^|[[:space:]])--auto([[:space:]=]|$)'; then
      deny_noissue '`배포 대기: 머지 뒤 발행` 통로는 `--auto` 와 같이 쓸 수 없다 — 머지 뒤 훅이 MERGED 를 못 봐 발행을 요구하지 못한다.'
    fi
  fi
fi

if [ -n "$files" ]; then
  nondoc=$(printf '%s\n' "$files" | grep -vE '^(Plans|Docs)/|\.md$' | head -1)
  if [ -z "$nondoc" ]; then
    printf 'PR #%s 문서 전용(Plans/·Docs/·*.md) — CI 게이트 면제, 머지 허용.\n' "$pr_num" >&2
    exit 0
  fi
fi

# ROOT — flag_repo 있으면 그 레포의 로컬 체크아웃(repo-dir.sh), 없으면 cwd(기존).
if [ -n "$flag_repo" ]; then
  rd=$(find_script repo-dir.sh)
  ROOT=""
  [ -n "$rd" ] && ROOT=$("$rd" "$flag_repo" 2>/dev/null)
else
  ROOT=$(git rev-parse --show-toplevel 2>/dev/null)
fi

# ── 로컬 CI 레포 분기 ────────────────────────────────────────────────
if [ -n "$ROOT" ] && [ -x "$ROOT/bin/ci" ]; then

  # PR head SHA(무료 API — Actions 아님).
  sha=$(gh_pr_view "$pr_num" --json headRefOid 2>/dev/null | jq -r '.headRefOid // empty')
  if [ -z "$sha" ]; then
    printf 'PR #%s 의 head SHA 를 조회할 수 없습니다(gh pr view 실패). 네트워크/인증을 확인하세요.\n' "$pr_num" >&2
    exit 2
  fi
  short="${sha:0:8}"
  # 결과 조회는 큐에 위임(#127) — 키는 SHA, 슬러그 무관. SHA 는 커밋 고유값이고 큐가 실행
  # 직전 HEAD==SHA 를 검사하므로, 어느 워크트리에서 돌았든 같은 커밋의 결과다 — 워크트리
  # cwd 로 옮겨 머지해야 하던 함정을 닫는다. 큐 스크립트가 없으면 설치 결함으로 따로 말한다.
  q=$(find_script ci-queue.sh)
  if [ -z "$q" ]; then
    printf 'PR #%s 로컬 CI 판정 불가 — scripts/ci-queue.sh 를 찾지 못했습니다(issue-runner 설치·심링크 확인, ISSUE_RUNNER_SCRIPTS 로 지정 가능). 차단합니다.\n' "$pr_num" >&2
    exit 2
  fi
  if res=$("$q" result "$sha" 2>/dev/null); then
    verdict="${res%% *}"; log="${res#* }"; log="${log%.result}.log"
    [ "$verdict" = pass ] && exit 0
    printf 'PR #%s 로컬 CI 실패(%s).\n--- bin/ci 마지막 출력 ---\n%s\n----------------------------\n실패를 고치고 다시 push 하세요(플레이크·인프라 실패였다면 `%s forget %s` 뒤 재push/run).\n' \
      "$pr_num" "$short" "$(tail -25 "$log" 2>/dev/null)" "$q" "$sha" >&2
    exit 2
  fi

  # 결과 없음 — 큐에 물어 "실행 중 / 대기열 N번째 / 없음" 을 구분해 안내한다. 판정은 셋 다
  # 차단(exit 2) — 기다리는 통로는 `ci-queue.sh wait <SHA>` 를 백그라운드 Bash 로 띄우는 것.
  qs=$("$q" status "$sha" 2>/dev/null || echo none)
  case "$qs" in
    running) state="실행 중" ;;
    queued*) state="대기열 ${qs#queued }번째" ;;
    *)
      printf 'PR #%s 로컬 CI 결과 없음(%s) — 큐에도 없습니다.\n해당 커밋을 단독 `git push` 하면 훅이 큐에 넣거나, 워크트리에서 `%s run <ROOT> %s` 로 직접 넣은 뒤 머지하세요.\n' \
        "$pr_num" "$short" "$q" "$sha" >&2
      exit 2 ;;
  esac
  printf 'PR #%s 로컬 CI %s(%s). 기다리려면 `%s wait %s` 를 run_in_background 로 띄우세요 — 끝나면 깨어납니다.\n' \
    "$pr_num" "$state" "$short" "$q" "$sha" >&2
  exit 2
fi

# ── 그 외 레포 — 기존 GitHub statusCheckRollup 동작 ───────────────────
rollup=$(gh_pr_view "$pr_num" --json statusCheckRollup 2>/dev/null)
if [ -z "$rollup" ]; then
  printf 'CI 상태를 조회할 수 없습니다 (gh pr view 실패). 네트워크 또는 인증 상태를 확인하세요.\n' >&2
  exit 2
fi

checks=$(printf '%s' "$rollup" | jq -c '.statusCheckRollup // []')
count=$(printf '%s' "$checks" | jq 'length')

if [ "$count" = "0" ]; then
  printf 'PR #%s 에 등록된 CI 체크가 없습니다.\nCI 워크플로우가 트리거됐는지 확인한 뒤 다시 머지를 시도하세요.\n' "$pr_num" >&2
  exit 2
fi

# 미완료 (status != COMPLETED 이고 commit-status state 도 SUCCESS/FAILURE 가 아닌 것).
pending=$(printf '%s' "$checks" | jq -r '
  .[]
  | select(
      ((.status // "") != "COMPLETED")
      and ((.state // "") != "SUCCESS")
      and ((.state // "") != "FAILURE")
      and ((.state // "") != "ERROR")
    )
  | "  - \(.name // .context // .workflowName // "?") = \(.status // .state // "PENDING")"
' | head -20)

if [ -n "$pending" ]; then
  printf 'PR #%s 의 CI 가 아직 끝나지 않았습니다:\n%s\n완료 후 다시 머지를 시도하세요.\n' "$pr_num" "$pending" >&2
  exit 2
fi

# 비통과 항목 — SUCCESS-only allowlist (scripts/closeout-ci-pass.sh 와 SSOT 정렬, #60).
# 통과 모양(check-run: COMPLETED+SUCCESS / 레거시 commit-status: state==SUCCESS)을
# 정의하고 그 외를 전부 negate 한다. denylist 가 아니라 good-then-negate 라
# 미열거 종결값(STARTUP_FAILURE·NEUTRAL·SKIPPED·미래/오타 conclusion)도 자동으로
# 차단된다 — 비통과 PR 이 머지로 새는 경로를 닫는다. (위 pending 가 미완료를 먼저
# 거르므로 여기 negate 가 미완료와 충돌하지 않는다.)
failed=$(printf '%s' "$checks" | jq -r '
  .[]
  | select(
      (
        ((.status // "") == "COMPLETED") and ((.conclusion // "") == "SUCCESS")
      ) or (
        ((.status // "") == "") and ((.state // "") == "SUCCESS")
      )
      | not
    )
  | "  - \(.name // .context // .workflowName // "?") = \(.conclusion // .state // "?")"
' | head -20)

if [ -n "$failed" ]; then
  printf 'PR #%s 의 CI 가 통과하지 않은 체크를 포함합니다:\n%s\n원인을 해결한 뒤 머지하세요.\n' "$pr_num" "$failed" >&2
  exit 2
fi

# 여기까지 왔으면 모두 SUCCESS — 통과.
exit 0
