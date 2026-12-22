# `gh pr merge` 명령이 "어느 레포의 어느 PR 을 머지하는가" 를 푸는 한 자리 (#714 · #718)
# shellcheck shell=bash
#
# 소비처 둘: hooks/ci-gate-before-pr-merge.sh(머지 전 차단 게이트) · hooks/deploy-wait-after-merge.sh
# (머지 뒤 배포 대기 발행 요구). 두 훅이 같은 명령을 서로 다르게 읽으면 "게이트는 A 를 판정했는데
# 발행 요구는 B 를 본다" 가 된다(#718 — 각자 복사한 해석이 갈라져 -R 줄임형·cd 를 놓쳤다).
#
# 해석은 fail-closed 다 — 셸 의미를 흉내 내지 않고 **단순한 꼴만** 받아들이고, 나머지는 실패로 돌려
# 호출부가 차단(게이트)하거나 "확정 못 함" 안내(머지 뒤)를 고르게 한다. 잘못 통과는 치명적이고
# 헛차단은 `-R owner/repo` 한 번이면 풀린다. scripts/lib/hook-cmd.sh(local-ci·가드용, 선두 cd 한 번만
# 느슨하게)와 규칙이 다르므로 섞지 않는다.
#
# merge_target_parse <cmd> <base 폴더> [anchor]
#   성공(0) — 전역 MT_CMD(줄 연속을 이은 명령) · MT_REPO(머지 조각의 -R/--repo 값, 없으면 빈) ·
#             MT_TARGET(번호·URL·브랜치, 없으면 빈 = 현재 브랜치) · MT_DIR(따른 cd 의 도착 폴더, 따를
#             cd 가 없으면 빈 — 호출부가 그 폴더로 옮긴다) 를 채운다.
#   실패(1) — MT_ERR 에 두 줄 안내(사유 + 다시 할 일).
#   anchor=1 — 첫 cd 가 상대 경로면 실패. 명령 **뒤**에 도는 훅은 base 가 cd 전인지 뒤인지 모른다.
_mt_cd_fail() {
  MT_ERR=$(printf 'gh pr merge 와 같은 명령에 cd 가 있는데 형태(%s)를 확정할 수 없어 PR 의 레포를 알 수 없습니다.\ngh pr merge 에 -R owner/repo 를 붙여 다시 시도하세요.' "$1")
}

merge_target_parse() {
  MT_CMD=${1//$'\\\n'/}
  MT_REPO="" MT_TARGET="" MT_DIR="" MT_ERR=""
  local base=$2 anchor=${3:-0}
  local merge_re='(^|[^[:alnum:]_.-])gh[[:space:]]+pr[[:space:]]+merge'
  local cd_word='(^|[^[:alnum:]_.-])(cd|pushd|popd)([^[:alnum:]_.-]|$)'
  local seg lead merges prefix cd_targets rest d t first=1

  # 머지 명령 자신의 조각(머지 글자부터 다음 ; & | 줄바꿈 앞까지) — -R 은 여기서만 읽는다(앞 명령의
  # `gh pr view 1 -R a; …` 를 머지의 것으로 읽으면 다른 레포를 판정한다).
  seg=$(printf '%s\n' "$MT_CMD" \
    | awk -v re="$merge_re" '{ s = s $0 "\n" } END { if (match(s, re)) {
        i = RSTART; if (substr(s, i, 2) != "gh") i++; print substr(s, i) } }' \
    | awk '{ print; exit }' | sed -E 's/[;&|].*//')
  # 머지 명령은 조각 맨 앞이어야 한다 — 앞에 낱말이 붙으면(`env -C d`·`bash -c '…`·`git -C d … alias`·
  # `timeout`) 다른 폴더·레포에서 돌 수 있다. `(`·`$(` 는 같은 폴더라 구분자로 본다.
  lead=$(printf '%s\n' "$MT_CMD" | awk -v re="$merge_re" '{ s = s $0 "\n" } END {
    if (!match(s, re)) exit
    p = substr(s, 1, RSTART); if (substr(s, RSTART, 2) == "gh") p = substr(s, 1, RSTART - 1)
    l = ""; for (i = length(p); i > 0; i--) { c = substr(p, i, 1); if (index(";&|(\n", c)) break; l = c l }
    print l }')
  case "$lead" in
    *[![:space:]]*)
      MT_ERR=$(printf 'gh pr merge 앞에 다른 낱말(%s)이 붙어 있어 어느 폴더·레포에서 실행될지 확정할 수 없습니다.\ngh pr merge 를 단독 명령(필요하면 -R owner/repo)으로 다시 시도하세요.' "$lead")
      return 1 ;;
  esac
  # 조각에서 # 뒤에 레포 플래그가 오면 주석 속 가짜와 진짜를 가를 수 없다(`--subject "fix #12"` 는 통과).
  if printf '%s\n' "$seg" | grep -qE '(^|[[:space:]])#.*(--repo|-R)'; then
    MT_ERR=$(printf 'gh pr merge 명령의 주석(#) 뒤에 레포 플래그가 있어 진짜 대상 레포를 확정할 수 없습니다.\n주석을 빼고 다시 시도하세요.')
    return 1
  fi
  MT_REPO=$(printf '%s' "$seg" | sed -n -E 's/(^|.*[[:space:]])(--repo|-R)[ =]+([^ ]+).*/\3/p' | head -1)

  # 대상 — 머지 뒤 첫 비플래그 토큰(플래그만 있으면 현재 브랜치). 띄어 쓴 레포 플래그는 값까지 건너뛴다.
  MT_TARGET=$(printf '%s' "$MT_CMD" | awk '{
    for (i = 1; i <= NF - 2; i++)
      if ($i ~ /(^|[;|&])gh$/ && $(i+1) == "pr" && $(i+2) == "merge") {
        for (j = i + 3; j <= NF; j++) {
          if ($(j) == "-R" || $(j) == "--repo") { j++; continue }
          if ($(j) !~ /^-/) { print $(j); exit }
        }
        exit
      }
  }')

  [ -n "$MT_REPO" ] && return 0
  # 명령 안의 GH_REPO 는 -R 없이 레포를 바꾼다.
  if printf '%s\n' "$MT_CMD" | grep -q 'GH_REPO'; then
    MT_ERR=$(printf 'gh pr merge 와 같은 명령에 GH_REPO 가 있어 PR 의 레포를 확정할 수 없습니다.\ngh pr merge 에 -R owner/repo 를 붙여 다시 시도하세요.')
    return 1
  fi

  # 명령 안의 cd — 훅은 셸과 따로 돈다. cd 낱말(따옴표·백슬래시를 지운 글자로 찾는다 — `c"d"` 도 cd)이
  # 있으면 단순한 꼴만 따른다: 머지 명령이 하나이고, 머지 앞이 `;`·`&&`·줄바꿈으로만 이어지며, 낱말이 든
  # 조각이 전부 `cd <폴더>` 꼴일 때. 낱말이 없으면 따를 것이 없다(MT_DIR 빈 = 호출부의 기존 폴더).
  printf '%s\n' "$MT_CMD" | tr -d "\"'\\\\" | grep -qE "$cd_word" || return 0
  merges=$(printf '%s\n' "$MT_CMD" | grep -oE "$merge_re" | wc -l | tr -d ' ')
  [ "$merges" = 1 ] || { _mt_cd_fail "gh pr merge ${merges}번"; return 1; }
  prefix=$(printf '%s\n' "$MT_CMD" \
    | awk -v re="$merge_re" '{ s = s $0 "\n" } END { if (match(s, re)) {
        p = substr(s, 1, RSTART); if (substr(s, RSTART, 2) == "gh") p = substr(s, 1, RSTART - 1); print p } }')
  printf '%s\n' "$prefix" | tr -d "\"'\\\\" | grep -qE "$cd_word" || return 0
  # 따옴표·백슬래시(셸이 지우고 잇는다)·here-doc(<)·CDPATH 도 셸과 같게 해석할 수 없다.
  if printf '%s\n' "$prefix" | grep -qE '\|\||[|(){}`#<"'\''\\]|\$\(|(^|[^&])&([^&]|$)|CDPATH'; then
    _mt_cd_fail '||·파이프·서브셸·$(...)·백틱·&·주석·따옴표·백슬래시·here-doc·CDPATH 중 하나'
    return 1
  fi
  # && 뒤의 cd 는 앞 명령이 성공해야 실행된다 — 앞도 cd(폴더 확인됨)일 때만 따른다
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
  d=$base rest=$cd_targets
  while [ -n "$rest" ]; do
    t=${rest%%$'\n'*}
    case "$rest" in *$'\n'*) rest=${rest#*$'\n'} ;; *) rest="" ;; esac
    case "$t" in
      "!"*) _mt_cd_fail "${t#!}"; return 1 ;;
      *[\$\`\"\'\\*?]* | -*) _mt_cd_fail "cd $t"; return 1 ;;
      "~") t=$HOME ;;
      "~/"*) t="$HOME/${t#\~/}" ;;
    esac
    if [ "$first" = 1 ] && [ "$anchor" = 1 ]; then
      case "$t" in
        /*) ;;
        *) MT_ERR=$(printf '명령이 끝난 뒤 도는 훅이라 상대 경로 cd(%s)의 출발점을 확정할 수 없습니다.\ngh pr merge 에 -R owner/repo 를 붙이거나 절대 경로로 cd 하세요.' "$t")
           return 1 ;;
      esac
    fi
    first=0
    # 상대 cd 는 셸처럼 물려받은 CDPATH 까지 따른다(경로를 직접 이어 붙이면 셸과 달라진다).
    d=$(cd "$d" 2>/dev/null && cd "$t" >/dev/null 2>&1 && pwd) || { _mt_cd_fail "cd $t"; return 1; }
  done
  MT_DIR=$d
}
