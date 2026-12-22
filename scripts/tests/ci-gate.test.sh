#!/usr/bin/env bash
# hooks/ci-gate-before-pr-merge.sh 픽스처 테스트 — 네트워크 무접속(gh 는 PATH 스텁).
#
# 게이트는 `gh pr merge` PreToolUse 훅이라 **틀리는 방향이 한쪽으로 치명적**이다: 못 판정한
# 것을 통과시키면 CI 미통과 PR 이 머지로 샌다. 무는 것 셋:
#   ⑴ 대상 파싱 fail-closed — `<번호>`·`<URL>`·`<브랜치>` 어느 형태든 PR 번호를 확인
#      못 하면 exit 2. (gh 가 전부 실패하는 환경으로 고정 재현한다.)
#   ⑵ `--repo o/r` 분기(#47) — 계정 전체 머저는 cwd 밖 레포를 머지한다. 캐시 pass 는
#      통과(0), 캐시 부재는 차단(2). ROOT 는 repo-dir.sh, 결과는 ci-queue.sh 가 준다.
#   ⑶ rollup 폴백의 **SUCCESS-only allowlist**(#60) — 통과 모양을 정의하고 그 외를 전부
#      negate 한다. denylist 면 미열거 종결값(STARTUP_FAILURE·오타 conclusion)이 새어
#      비통과 PR 이 머지로 흘러간다.
#
# 거짓 초록 주의 — 게이트에는 **문서 전용 면제**(변경 파일이 전부 Plans/·Docs/·*.md)가
# 있고 그 경로도 exit 0 이다. 그래서 통과를 기대하는 픽스처의 스텁은 `--json files` 에
# **코드 파일**을 돌려주고, 면제 문구가 stderr 에 없음을 함께 단언한다.
#
# bats 미도입 레포라 다른 scripts/tests/*.test.sh 와 같은 순수 bash assert 관행을 따른다.
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$(cd "$DIR/.." && pwd)/hooks/ci-gate-before-pr-merge.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/stub" "$tmp/home" "$tmp/proj/r" "$tmp/cwd"

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }

# 게이트는 scripts/ 를 ISSUE_RUNNER_SCRIPTS → 훅의 ../scripts → 설치 경로 순으로 찾는다.
# 테스트는 첫째를 명시해 훅의 상대경로 추적에 기대지 않는다(HOME 을 갈아끼우므로 셋째도 죽는다).
run_gate() {  # run_gate <cmd 문자열> — RC/ERR 를 채운다
  RC=0
  printf '{"tool_input":{"command":"%s"}}' "$1" \
    | (cd "$tmp/cwd" && HOME="$tmp/home" ISSUE_RUNNER_SCRIPTS="$DIR" \
        ISSUE_RUNNER_PROJECTS_ROOT="$tmp/proj" PATH="$tmp/stub:$PATH" \
        bash "$GATE") >/dev/null 2>"$tmp/err" || RC=$?
  ERR=$(cat "$tmp/err")
}

echo "── ⑴ 대상 파싱 fail-closed (gh 전부 실패) ─────────────────────────"

# gh 가 전부 실패 → 어느 형태든 PR 번호를 못 얻는다. cwd 는 git 레포가 아니라(=$tmp/cwd)
# 로컬 CI 분기도 타지 않는다 — 남는 경로는 "식별 불가 → 차단" 하나뿐이다.
printf '#!/bin/sh\nexit 1\n' > "$tmp/stub/gh"
chmod +x "$tmp/stub/gh"
for form in "123" "https://github.com/o/r/pull/123" "feature-branch"; do
  run_gate "gh pr merge $form --squash"
  [ "$RC" = 2 ] && ok || bad "⑴ gh pr merge $form → exit $RC (기대 2 — 게이트 우회)"
done

echo "── ⑵ --repo 분기: 로컬 CI 캐시 판정 (#47) ────────────────────────"

# 가짜 레포 체크아웃 — 실행 가능한 bin/ci 가 있으면 게이트가 로컬 CI 분기를 탄다.
mkdir -p "$tmp/proj/r/bin"
printf '#!/bin/sh\nexit 0\n' > "$tmp/proj/r/bin/ci"
chmod +x "$tmp/proj/r/bin/ci"
# 결과 캐시는 ci-queue.sh 가 slug 무관하게 $HOME/.claude/.local-ci/*/<sha>.result 로 찾는다 —
# 테스트가 slug 를 계산해 맞출 필요가 없다(옛 인라인 스모크의 pwd -P + sed 춤은 불필요).
cache="$tmp/home/.claude/.local-ci/r"
mkdir -p "$cache"
cat > "$tmp/stub/gh" <<'STUB'
#!/bin/sh
case "$*" in
  *"pr view"*headRefOid*) echo '{"headRefOid":"deadbeef00"}' ;;
  # 코드 파일을 낸다 — 문서 전용 면제(그쪽도 exit 0)로 초록이 나면 안 된다.
  *"pr view"*files*)      echo '{"files":[{"path":"bin/ci"}]}' ;;
  *) echo '' ;;
esac
STUB
chmod +x "$tmp/stub/gh"

echo pass > "$cache/deadbeef00.result"
run_gate "gh pr merge 5 --repo o/r --squash"
[ "$RC" = 0 ] && ok || bad "⑵ 캐시 pass → exit $RC (기대 0 — 게이트가 o/r 를 안 봤다) err=[$ERR]"
case "$ERR" in *"문서 전용"*) bad "⑵ 통과가 캐시가 아니라 문서 전용 면제에서 났다" ;; *) ok ;; esac

# 줄임형 -R 과 대상 앞에 놓인 레포 플래그 — 레포 값(o/r)을 PR 대상으로 읽으면 안 된다.
for form in "5 -R o/r --squash" "-R o/r 5 --squash" "--repo o/r 5 --squash" "5 --repo=o/r --squash"; do
  run_gate "gh pr merge $form"
  [ "$RC" = 0 ] && ok || bad "⑵ gh pr merge $form → exit $RC (기대 0 — o/r 를 못 읽었다) err=[$ERR]"
done

rm -f "$cache/deadbeef00.result"
run_gate "gh pr merge 5 --repo o/r --squash"
[ "$RC" = 2 ] && ok || bad "⑵ 캐시 부재 → exit $RC (기대 2 — fail-closed)"
run_gate "gh pr merge 5 -R o/r --squash"
[ "$RC" = 2 ] && ok || bad "⑵ -R 캐시 부재 → exit $RC (기대 2 — fail-closed)"

echo "── ⑶ rollup 폴백 SUCCESS-only allowlist (#60) ────────────────────"

# 로컬 bin/ci 를 치워 폴백을 강제한다.
rm -rf "$tmp/proj/r/bin"
gate_rollup() {  # gate_rollup <rollup JSON 배열>
  cat > "$tmp/stub/gh" <<STUB
#!/bin/sh
case "\$*" in
  *"pr view"*statusCheckRollup*) echo '{"statusCheckRollup":$1}' ;;
  *"pr view"*files*)             echo '{"files":[{"path":"bin/ci"}]}' ;;
  *"pr view"*number*)            echo '{"number":5}' ;;
  *) echo '' ;;
esac
STUB
  chmod +x "$tmp/stub/gh"
  run_gate "gh pr merge 5 --repo o/r --squash"
}

# ① 전부 SUCCESS (check-run conclusion + 레거시 commit-status state 혼합) → 통과 보존
gate_rollup '[{"status":"COMPLETED","conclusion":"SUCCESS"},{"state":"SUCCESS"}]'
[ "$RC" = 0 ] && ok || bad "⑶① 전부 SUCCESS → exit $RC (기대 0) err=[$ERR]"
case "$ERR" in *"문서 전용"*) bad "⑶① 통과가 문서 전용 면제에서 났다" ;; *) ok ;; esac

# ② denylist 시절에도 잡던 종결값은 여전히 차단
for c in FAILURE CANCELLED TIMED_OUT; do
  gate_rollup "[{\"status\":\"COMPLETED\",\"conclusion\":\"$c\"}]"
  [ "$RC" = 2 ] && ok || bad "⑶② $c → exit $RC (기대 2)"
done

# ③ 미완료(pending) 포함 → 차단
gate_rollup '[{"status":"IN_PROGRESS"}]'
[ "$RC" = 2 ] && ok || bad "⑶③ 미완료 → exit $RC (기대 2)"

# ④ allowlist 핵심: 열거되지 않은 종결값(STARTUP_FAILURE)이 SUCCESS 와 섞여도 차단
gate_rollup '[{"status":"COMPLETED","conclusion":"SUCCESS"},{"status":"COMPLETED","conclusion":"STARTUP_FAILURE"}]'
[ "$RC" = 2 ] && ok || bad "⑶④ STARTUP_FAILURE → exit $RC (기대 2 — denylist 회귀)"

# ⑤ 미래/오타 conclusion → 차단
gate_rollup '[{"status":"COMPLETED","conclusion":"UNKNOWN_STATE"}]'
[ "$RC" = 2 ] && ok || bad "⑶⑤ 알 수 없는 conclusion → exit $RC (기대 2)"

# ⑥ 체크가 하나도 없으면 통과가 아니라 차단
gate_rollup '[]'
[ "$RC" = 2 ] && ok || bad "⑶⑥ 빈 rollup → exit $RC (기대 2)"

echo "── ⑷ 코드 변경 + (no-issue) 머지 거부 — 배포 대기 이슈 누락 방지 (#637) ──"

# deploy-cycle 수집 레포(deploy-wait 라벨 실재)를 흉내 낸다. CI 쪽은 rollup 전부 SUCCESS 라
# 새 규칙이 아니면 exit 0 이다 — 그래서 exit 2 는 이 규칙의 거부이고, 문구로 한 번 더 가른다.
# PR_JSON(본문·파일)은 스텁이 env 로 받는다. 본문의 줄바꿈은 JSON \n 이스케이프.
cat > "$tmp/stub/gh" <<'STUB'
#!/bin/sh
case "$*" in
  *"api repos/o/r/labels/deploy-wait"*) echo '{"name":"deploy-wait"}' ;;
  *"pr view"*statusCheckRollup*) echo '{"statusCheckRollup":[{"status":"COMPLETED","conclusion":"SUCCESS"}]}' ;;
  *"pr view"*files*)             printf '%s\n' "$PR_JSON" ;;
  *) echo '' ;;
esac
STUB
chmod +x "$tmp/stub/gh"
# 변경 레인(#661)은 repo-script.sh 가 레포의 script/change-lane 을 빌려 낸다 — 스텁이 LANE_OUT/LANE_RC 를
# 돌려주고 인자를 남긴다. 게이트는 scripts/ 를 파일마다 찾으므로 나머지 스크립트는 훅의 ../scripts 로 떨어진다.
mkdir -p "$tmp/lane"
cat > "$tmp/lane/repo-script.sh" <<'STUB'
#!/bin/sh
echo "$*" > "$LANE_LOG"
[ -n "${LANE_OUT:-}" ] && echo "$LANE_OUT"
exit "${LANE_RC:-2}"
STUB
chmod +x "$tmp/lane/repo-script.sh"
export LANE_LOG="$tmp/lane.log"
noissue_gate() {  # noissue_gate <PR JSON> [추가 머지 플래그] — 레인은 env LANE_OUT/LANE_RC(기본: 판정 실패)
  RC=0
  printf '{"tool_input":{"command":"gh pr merge 5 --repo o/r --squash%s"}}' "${2:-}" \
    | (cd "$tmp/cwd" && HOME="$tmp/home" ISSUE_RUNNER_SCRIPTS="$tmp/lane" PR_JSON="$1" \
        ISSUE_RUNNER_PROJECTS_ROOT="$tmp/proj" PATH="$tmp/stub:$PATH" \
        bash "$GATE") >/dev/null 2>"$tmp/err" || RC=$?
  ERR=$(cat "$tmp/err")
}
URL='"url":"https://github.com/o/r/pull/5"'

noissue_gate "{\"body\":\"고침\\r\\n(no-issue)\",\"files\":[{\"path\":\"README.md\"},{\"path\":\"script/x.rb\"}],$URL}"
[ "$RC" = 2 ] && ok || bad "⑷ 코드+(no-issue) → exit $RC (기대 2 — 배포 대기 이슈 없이 머지된다)"
case "$ERR" in *"배포 대기 이슈가 필요"*deploy-wait-issue.sh*--title*) ok ;; *) bad "⑷ 거부 안내 문구 없음 err=[$ERR]" ;; esac

noissue_gate "{\"body\":\"(no-issue)\",\"files\":[{\"path\":\"README.md\"},{\"path\":\"Plans/x.html\"}],$URL}"
[ "$RC" = 0 ] && ok || bad "⑷ 문서만(.md·.html)+(no-issue) → exit $RC (기대 0 — 문서 레인은 지금처럼 통과) err=[$ERR]"

noissue_gate "{\"body\":\"(no-issue)\\r\\n배포 대기: 머지 뒤 발행\\r\\n\",\"files\":[{\"path\":\"script/x.rb\"}],$URL}"
[ "$RC" = 0 ] && ok || bad "⑷ 코드+(no-issue)+'배포 대기: 머지 뒤 발행' 줄 → exit $RC (기대 0 — 명시 통로) err=[$ERR]"

# 머지 뒤 훅은 MERGED 만 보므로 --auto(아직 미머지)로는 통로의 약속(발행 요구)이 끊긴다.
noissue_gate "{\"body\":\"(no-issue)\\n배포 대기: 머지 뒤 발행\",\"files\":[{\"path\":\"script/x.rb\"}],$URL}" " --auto"
[ "$RC" = 2 ] && ok || bad "⑷ 통로 줄 + --auto → exit $RC (기대 2 — 머지 뒤 발행 요구가 안 뜬다)"

noissue_gate "{\"body\":\"(no-issue)\",\"files\":[],$URL}"
[ "$RC" = 2 ] && ok || bad "⑷ 파일 목록 비어 판정 불가 → exit $RC (기대 2 — fail-closed)"

# 레포의 변경 레인이 ops(장치 레인)면 배포 대기 이슈가 필요 없다 — (no-issue) 코드 PR 도 통과(#661).
rm -f "$LANE_LOG"
LANE_OUT=ops LANE_RC=0 noissue_gate "{\"body\":\"(no-issue)\",\"files\":[{\"path\":\"script/x.rb\"}],$URL}"
[ "$RC" = 0 ] && [ "$(cat "$LANE_LOG")" = "o/r script/change-lane --pr 5" ] && ok \
  || bad "⑷ 코드+(no-issue)+레인 ops → exit $RC (기대 0 — 장치 레인은 배포 대기 불필요) args=[$(cat "$LANE_LOG")] err=[$ERR]"
# 레인 판정 실패(stdout 이 있어도 non-zero)는 code 로 읽는다 — 거부(fail-closed).
LANE_OUT=ops LANE_RC=2 noissue_gate "{\"body\":\"(no-issue)\",\"files\":[{\"path\":\"script/x.rb\"}],$URL}"
[ "$RC" = 2 ] && ok || bad "⑷ 코드+(no-issue)+레인 판정 실패 → exit $RC (기대 2 — fail-closed)"

echo "── ⑸ 머지 뒤 훅 — '배포 대기: 머지 뒤 발행' PR 에 마커가 없으면 발행 명령을 요구 (#637) ──"

POST="$(cd "$DIR/.." && pwd)/hooks/deploy-wait-after-merge.sh"
cat > "$tmp/stub/gh" <<'STUB'
#!/bin/sh
case "$*" in
  *"pr view"*) printf '%s\n' '{"number":5,"state":"MERGED","url":"https://github.com/o/r/pull/5","mergeCommit":{"oid":"c0ffee1234"},"body":"(no-issue)\r\n배포 대기: 머지 뒤 발행","comments":[{"body":"머지 판정: ✅"}]}' ;;
  *) echo '' ;;
esac
STUB
chmod +x "$tmp/stub/gh"
# 레인 판정 실패(stdout 이 ops 여도 non-zero)는 code 로 읽어 발행을 요구한다(#661).
out=$(printf '{"tool_input":{"command":"gh pr merge 5 --repo o/r --squash"}}' \
  | (cd "$tmp/cwd" && HOME="$tmp/home" ISSUE_RUNNER_SCRIPTS="$tmp/lane" LANE_OUT=ops LANE_RC=2 PATH="$tmp/stub:$PATH" bash "$POST") 2>"$tmp/err")
ctx=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)
case "$ctx" in
  *deploy-wait-issue.sh*"o/r 5 --sha c0ffee1234"*--title*) ok ;;
  *) bad "⑸ 마커 없는 머지 뒤 발행 요구 없음(또는 필수 --title 누락) out=[$out] err=[$(cat "$tmp/err")]" ;;
esac

# 레인 ops 면 발행을 요구하지 않는다(#661) — 판정 실패는 위(기본 스텁 = 판정 실패)처럼 그대로 요구한다.
rm -f "$LANE_LOG"
out=$(printf '{"tool_input":{"command":"gh pr merge 5 --repo o/r --squash"}}' \
  | (cd "$tmp/cwd" && HOME="$tmp/home" ISSUE_RUNNER_SCRIPTS="$tmp/lane" LANE_OUT=ops LANE_RC=0 PATH="$tmp/stub:$PATH" bash "$POST") 2>"$tmp/err")
[ -z "$out" ] && [ "$(cat "$LANE_LOG")" = "o/r script/change-lane --pr 5" ] && ok \
  || bad "⑸ 레인 ops 인데 발행 요구가 나왔다 out=[$out] args=[$(cat "$LANE_LOG" 2>/dev/null)]"

# merge queue 는 `--auto` 없이도 PR 을 OPEN 으로 남긴다 — 그 뒤 머지를 볼 PostToolUse 가 없으니
# 지금 말하지 않으면 발행 요구가 영영 사라진다.
cat > "$tmp/stub/gh" <<'STUB'
#!/bin/sh
case "$*" in
  *"pr view"*) printf '%s\n' '{"number":5,"state":"OPEN","url":"https://github.com/o/r/pull/5","mergeCommit":null,"body":"(no-issue)\n배포 대기: 머지 뒤 발행","comments":[]}' ;;
  *) echo '' ;;
esac
STUB
out=$(printf '{"tool_input":{"command":"gh pr merge 5 --repo o/r --squash"}}' \
  | (cd "$tmp/cwd" && HOME="$tmp/home" ISSUE_RUNNER_SCRIPTS="$tmp/lane" PATH="$tmp/stub:$PATH" bash "$POST") 2>"$tmp/err")
ctx=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)
case "$ctx" in
  *deploy-wait-issue.sh*"o/r 5"*) ok ;;
  *) bad "⑸ 머지 큐 대기(OPEN)로 남은 통로 PR 에 발행 요구 없음 out=[$out]" ;;
esac

echo "── ⑹ 명령 안의 cd — -R 없으면 cd 로 도착한 폴더에서 판정 ────────────"

# 훅은 셸보다 먼저, 세션 폴더에서 돈다 — `cd <다른 레포> && gh pr merge N` 의 cd 는 훅이 끝난 뒤에야
# 실행된다. 무시하면 세션 레포의 같은 번호를 판정한다: 그게 이슈면 헛차단, CI 초록 PR 이면 게이트 우회.
# 세션 폴더($tmp/cwd)엔 레포가 없고, 대상 레포 b 는 $tmp/home/b(git + bin/ci). gh 스텁은 b 안에서만
# 답한다 — 훅이 cd 를 무시하면 세션 폴더에서 조회하다 실패한다(2).
b="$tmp/home/b"
mkdir -p "$b/bin"
git -C "$b" init -q
printf '#!/bin/sh\nexit 0\n' > "$b/bin/ci"
chmod +x "$b/bin/ci"
cat > "$tmp/stub/gh" <<STUB
#!/bin/sh
[ "\$(pwd -P)" = "$(cd "$b" && pwd -P)" ] || exit 1
case "\$*" in
  *"pr view"*headRefOid*) echo '{"headRefOid":"cdcdcd00"}' ;;
  *"pr view"*files*)      echo '{"files":[{"path":"bin/ci"}]}' ;;
  *) echo '' ;;
esac
STUB
chmod +x "$tmp/stub/gh"
echo pass > "$cache/cdcdcd00.result"

# 절대경로 · ~ · 여러 줄(JSON \n) · 상대 cd 연쇄 — 모두 b 에 도착하므로 캐시 pass 로 통과.
for form in "cd $b && gh pr merge 5 --squash" 'cd ~/b; gh pr merge 5 --squash' \
  'cd ~/b\ngh label list\ngh pr merge 5 --squash' 'cd ~ && cd b && gh pr merge 5 --squash'; do
  run_gate "$form"
  [ "$RC" = 0 ] && ok || bad "⑹ [$form] → exit $RC (기대 0 — cd 를 따라가지 않았다) err=[$ERR]"
done

# 상대 cd 는 훅 입력의 cwd(세션 폴더)에서 출발한다.
RC=0
printf '{"cwd":"%s","tool_input":{"command":"cd b && gh pr merge 5 --squash"}}' "$tmp/home" \
  | (cd "$tmp/cwd" && HOME="$tmp/home" ISSUE_RUNNER_SCRIPTS="$DIR" PATH="$tmp/stub:$PATH" \
      bash "$GATE") >/dev/null 2>"$tmp/err" || RC=$?
[ "$RC" = 0 ] && ok || bad "⑹ 입력 cwd 기준 상대 cd → exit $RC (기대 0) err=[$(cat "$tmp/err")]"

# cd 가 없거나 머지 뒤에만 있으면 지금처럼 세션 폴더 기준 — 여기선 조회 실패로 차단.
for form in 'gh pr merge 5 --squash' 'gh pr merge 5 --squash; cd ~/b'; do
  run_gate "$form"
  [ "$RC" = 2 ] && ok || bad "⑹ [$form] → exit $RC (기대 2 — 머지 앞 cd 만 따른다)"
done

# 해석할 수 없는 cd(변수·따옴표·cd -·없는 폴더)는 -R 을 붙이라며 차단(fail-closed).
for form in 'cd $X && gh pr merge 5 --squash' 'cd - && gh pr merge 5 --squash' \
  'cd ~/nope && gh pr merge 5 --squash' "cd '~/b' && gh pr merge 5 --squash"; do
  run_gate "$form"
  [ "$RC" = 2 ] && ok || bad "⑹ [$form] → exit $RC (기대 2 — 해석 불가 cd 는 차단)"
  case "$ERR" in *"-R owner/repo"*) ok ;; *) bad "⑹ [$form] -R 안내 없음 err=[$ERR]" ;; esac
done

# 셸 의미를 흉내 내다 틀리면 우회다 — 단순한 형태 밖은 전부 -R 을 요구하며 차단해야 한다(Codex 리뷰).
# 스텁은 b 에서만 답하므로, 훅이 b 로 잘못 옮겨 가면 0(통과)이 나와 여기서 잡힌다.
for form in 'builtin cd ~/b; gh pr merge 5 --squash' 'command cd ~/b; gh pr merge 5 --squash' \
  'true || cd ~/b; gh pr merge 5 --squash' '(cd ~/b); gh pr merge 5 --squash' \
  'echo $(cd ~/b); gh pr merge 5 --squash' 'cd ~/b | cat; gh pr merge 5 --squash' \
  'cd ~/b & gh pr merge 5 --squash' 'pushd ~/b; gh pr merge 5 --squash' \
  'echo gh pr merge; cd ~/b; gh pr merge 5 --squash' 'cd ~/b; gh pr merge 5 --squash; gh pr merge 6'; do
  run_gate "$form"
  [ "$RC" = 2 ] && ok || bad "⑹ [$form] → exit $RC (기대 2 — 셸 의미를 흉내 내다 우회)"
  case "$ERR" in *"-R owner/repo"*) ok ;; *) bad "⑹ [$form] -R 안내 없음 err=[$ERR]" ;; esac
done

# -R 을 붙이면 cd 가 어떤 꼴이든 지금처럼 그 레포 기준이다(cd 해석을 건너뛴다).
mkdir -p "$tmp/proj/r/bin"
printf '#!/bin/sh\nexit 0\n' > "$tmp/proj/r/bin/ci"
chmod +x "$tmp/proj/r/bin/ci"
cat > "$tmp/stub/gh" <<'STUB'
#!/bin/sh
case "$*" in
  *"pr view"*headRefOid*) echo '{"headRefOid":"deadbeef00"}' ;;
  *"pr view"*files*)      echo '{"files":[{"path":"bin/ci"}]}' ;;
  *) echo '' ;;
esac
STUB
chmod +x "$tmp/stub/gh"
echo pass > "$cache/deadbeef00.result"
run_gate 'true || cd $X; gh pr merge 5 -R o/r --squash'
[ "$RC" = 0 ] && ok || bad "⑹ -R 이 있으면 cd 해석 생략 → exit $RC (기대 0) err=[$ERR]"

echo "── ⑺ 숨은 레포 바꾸기 — 줄 연속·주석·앞 명령의 -R·GH_REPO·&& 로 건너뛴 cd (Codex 2차) ──"

# b 에서만 답하는 스텁으로 되돌린다 — 훅이 b 로 잘못 옮겨 가면 0 이 나와 잡힌다.
cat > "$tmp/stub/gh" <<STUB
#!/bin/sh
[ "\$(pwd -P)" = "$(cd "$b" && pwd -P)" ] || exit 1
case "\$*" in
  *"pr view"*headRefOid*) echo '{"headRefOid":"cdcdcd00"}' ;;
  *"pr view"*files*)      echo '{"files":[{"path":"bin/ci"}]}' ;;
  *) echo '' ;;
esac
STUB
chmod +x "$tmp/stub/gh"

# 줄 연속으로 이은 cd 는 셸과 같게 이어 읽어 따른다(JSON 의 \\\n = 백슬래시+줄바꿈).
run_gate 'c\\\nd ~/b; gh pr merge 5 --squash'
[ "$RC" = 0 ] && ok || bad "⑺ 줄 연속으로 나눈 cd 를 이어 읽지 못했다 → exit $RC err=[$ERR]"

# 셸이 실제로는 b 로 가지 않는 꼴 — 따라가면 우회라 차단해야 한다.
for form in 'false && cd ~/b; gh pr merge 5 --squash' 'false &&\ncd ~/b; gh pr merge 5 --squash' \
  'true # ; cd ~/b\ngh pr merge 5 --squash' '# cd ~/b\ngh pr merge 5 --squash'; do
  run_gate "$form"
  [ "$RC" = 2 ] && ok || bad "⑺ [$form] → exit $RC (기대 2 — 셸이 안 간 폴더를 판정)"
done

# cd 연쇄의 && 는 그대로 따른다(앞이 cd 라 성공이 확인된다).
run_gate 'cd ~ && cd b && gh pr merge 5 --squash'
[ "$RC" = 0 ] && ok || bad "⑺ cd && cd 연쇄 → exit $RC (기대 0) err=[$ERR]"

# -R 스텁 — o/r 는 캐시 pass. 주석 속 -R·앞 명령의 -R 을 머지의 것으로 읽으면 0 이 난다.
cat > "$tmp/stub/gh" <<'STUB'
#!/bin/sh
case "$*" in
  *"pr view"*"--repo o/r"*headRefOid*) echo '{"headRefOid":"deadbeef00"}' ;;
  *"pr view"*"--repo o/r"*files*)      echo '{"files":[{"path":"bin/ci"}]}' ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/stub/gh"
for form in 'gh pr merge 5 --squash # -R o/r' 'gh pr view 1 -R o/r; gh pr merge 5 --squash' \
  'GH_REPO=x/y gh pr merge 5 --squash' 'export GH_REPO=x/y; gh pr merge 5 --squash'; do
  run_gate "$form"
  [ "$RC" = 2 ] && ok || bad "⑺ [$form] → exit $RC (기대 2 — 머지 명령 밖의 레포 지정)"
done
for form in 'gh pr view 1; gh pr merge 5 -R o/r --squash' 'true;gh pr merge 5 -R o/r --squash' 'true&&gh pr merge 5 --repo o/r'; do
  run_gate "$form"
  [ "$RC" = 0 ] && ok || bad "⑺ [$form] 머지 조각의 -R → exit $RC (기대 0 — 공백 없는 구분자 뒤 -R 을 놓쳤다) err=[$ERR]"
done

echo "── ⑻ 머지 앞 낱말·따옴표 cd·here-doc·CDPATH (Codex 2차 최종) ─────────"

# 다시 b 에서만 답하는 스텁 — 훅이 b 로 잘못 옮겨 가거나 엉뚱한 곳을 판정해 0 이 나면 잡힌다.
cat > "$tmp/stub/gh" <<STUB
#!/bin/sh
[ "\$(pwd -P)" = "$(cd "$b" && pwd -P)" ] || exit 1
case "\$*" in
  *"pr view"*headRefOid*) echo '{"headRefOid":"cdcdcd00"}' ;;
  *"pr view"*files*)      echo '{"files":[{"path":"bin/ci"}]}' ;;
  *) echo '' ;;
esac
STUB
chmod +x "$tmp/stub/gh"
mkdir -p "$tmp/home/c/b"

for form in 'c\"d\" ~/b; gh pr merge 5 --squash' 'c\\d ~/b; gh pr merge 5 --squash' \
  ': <<EOF\ncd ~/b\nEOF\ngh pr merge 5 --squash' 'CDPATH=~/c; cd b && gh pr merge 5 --squash' \
  'env -C ~/b gh pr merge 5 --squash' "bash -c ' gh pr merge 5 --squash '" \
  'timeout 30 gh pr merge 5 --squash'; do
  run_gate "$form"
  [ "$RC" = 2 ] && ok || bad "⑻ [$form] → exit $RC (기대 2 — 셸이 실행하는 곳을 확정 못 함)"
done

# 정상 꼴은 막지 않는다 — subject 의 # 는 주석이 아니고, 조각 맨 앞 머지는 그대로 판정한다.
run_gate 'cd ~/b && gh pr merge 5 --squash --subject \"fix #12\"'
[ "$RC" = 0 ] && ok || bad "⑻ subject 안의 # → exit $RC (기대 0 — 헛차단) err=[$ERR]"

echo "── ⑼ 머지 뒤 훅도 게이트와 같은 레포를 읽는다 — -R 줄임형·cd·앞 명령 -R (#718) ──"

# 통로 PR(본문에 `배포 대기: 머지 뒤 발행`, 마커 없음) — 레포를 맞게 읽으면 발행 명령에 그 레포가 찍힌다.
# o/r 는 --repo 로, o/b 는 b 폴더 안에서만 답한다 — 엉뚱한 곳을 읽으면 "다시 읽지 못했다" 가 난다.
cat > "$tmp/stub/gh" <<STUB
#!/bin/sh
body='"body":"(no-issue)\\n배포 대기: 머지 뒤 발행","comments":[],"mergeCommit":{"oid":"c0ffee1234"},"state":"MERGED","number":5'
case "\$*" in
  *"pr view"*"--repo o/r"*) printf '{%s,"url":"https://github.com/o/r/pull/5"}\n' "\$body"; exit 0 ;;
esac
[ "\$(pwd -P)" = "$(cd "$b" && pwd -P)" ] || exit 1
case "\$*" in
  *"pr view"*) printf '{%s,"url":"https://github.com/o/b/pull/5"}\n' "\$body" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/stub/gh"
post_run() {  # post_run <cmd> [입력 cwd] — CTX 를 채운다
  local in
  if [ -n "${2:-}" ]; then in=$(printf '{"cwd":"%s","tool_input":{"command":"%s"}}' "$2" "$1")
  else in=$(printf '{"tool_input":{"command":"%s"}}' "$1"); fi
  CTX=$(printf '%s' "$in" \
    | (cd "$tmp/cwd" && HOME="$tmp/home" ISSUE_RUNNER_SCRIPTS="$DIR" PATH="$tmp/stub:$PATH" bash "${POST_HOOK:-$POST}") 2>/dev/null \
    | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)
}

for form in 'gh pr merge 5 -R o/r --squash' 'gh pr merge -R o/r 5 --squash' 'gh pr merge 5 --repo=o/r' 'true;gh pr merge 5 --repo o/r'; do
  post_run "$form"
  case "$CTX" in *"deploy-wait-issue.sh o/r 5 --sha c0ffee1234"*) ok ;; *) bad "⑼ [$form] o/r 를 못 읽었다 ctx=[$CTX]" ;; esac
done
for form in 'cd ~/b && gh pr merge 5 --squash' "cd $b; gh pr merge 5 --squash"; do
  post_run "$form"
  case "$CTX" in *"deploy-wait-issue.sh o/b 5 --sha c0ffee1234"*) ok ;; *) bad "⑼ [$form] cd 를 따르지 않았다 ctx=[$CTX]" ;; esac
done

# 앞 명령의 --repo 는 머지의 것이 아니다 — 세션 폴더(=$tmp/cwd)에서 읽다 실패해야 맞다.
post_run 'gh pr view 1 --repo o/r; gh pr merge 5 --squash'
case "$CTX" in *"o/r 5 --sha"*) bad "⑼ 앞 명령의 --repo 를 머지의 것으로 읽었다 ctx=[$CTX]" ;; *"다시 읽지 못했다"*) ok ;; *) bad "⑼ 앞 명령 --repo 사례 안내 없음 ctx=[$CTX]" ;; esac

# 명령 뒤에 도는 훅 — 첫 cd 가 상대 경로면 출발점을 모른다: 확정 못 함 안내(발행 요구 문구 포함).
post_run 'cd b && gh pr merge 5 --squash' "$tmp/home"
case "$CTX" in *"확정하지 못했다"*"deploy-wait-issue.sh"*) ok ;; *) bad "⑼ 상대 첫 cd 를 확정 못 함으로 보지 않았다 ctx=[$CTX]" ;; esac
# 절대 경로로 출발점을 잡은 뒤의 상대 cd 는 따른다.
post_run 'cd ~ && cd b && gh pr merge 5 --squash' "$tmp/cwd"
case "$CTX" in *"deploy-wait-issue.sh o/b 5"*) ok ;; *) bad "⑼ ~ 뒤 상대 cd 를 따르지 않았다 ctx=[$CTX]" ;; esac

echo "ci-gate.test: pass=$pass fail=$fail"
[ "$fail" = 0 ]
