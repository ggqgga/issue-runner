#!/usr/bin/env bash
# ci-queue.sh · hooks/local-ci.sh 픽스처 테스트 — 네트워크 무접속(gh·osascript 스텁, HOME=tmp).
# 박스 전역 티켓 락(FIFO)의 계약을 결정적으로 검증한다(Plans/ci-queue.md, #127):
#   단독 pass/fail · 두 잡 직렬(무겹침·순서) · HEAD 이동 폐기 · ROOT 부재 · 죽은 티켓 회수 ·
#   result dedup · 같은 SHA 중복 발급 없음 · status 출력 · 훅의 cwd + `cd X &&` ROOT 파싱 ·
#   미커밋 변경 폐기·git status 실패(#640) · P0 앞세우기(#692) · exec 로 다른 명령도 같은 줄(#694).
# bats 미도입 레포 — finish-classify.test.sh 와 같은 순수 bash assert 관행.
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
SUT="$DIR/ci-queue.sh"
HOOK="$DIR/../hooks/local-ci.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"; [ -n "${longlived:-}" ] && kill "$longlived" 2>/dev/null' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME" "$TMP/stub"
# gh 스텁 — 호출 인자를 기록만 한다(commit status 게시 경로 검증용).
cat > "$TMP/stub/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${GH_LOG:?}"
exit 0
STUB
printf '#!/bin/sh\nexit 0\n' > "$TMP/stub/osascript"
chmod +x "$TMP/stub/gh" "$TMP/stub/osascript"
export PATH="$TMP/stub:$PATH"
export GH_LOG="$TMP/gh.log"
export CI_LOG="$TMP/ci.log"
export CI_QUEUE_POLL=1          # 테스트는 1초 폴링(기본 10초)

QDIR="$HOME/.claude/.local-ci/.queue"
pass=0; fail=0
ok()   { pass=$((pass + 1)); }
bad()  { fail=$((fail + 1)); echo "  ✗ $*"; }
assert_eq() { [ "$2" = "$3" ] && ok || bad "$1 — 기대=$3 실제=$2"; }
assert_file() { [ -f "$2" ] && ok || bad "$1 — 파일 없음: $2"; }
assert_nofile() { [ ! -e "$2" ] && ok || bad "$1 — 없어야 할 파일: $2"; }

# make_repo <name> — git 레포 + 가짜 bin/ci(시작/종료를 CI_LOG 에 기록, CI_SLEEP 만큼 점유, CI_RC 로 종료)
make_repo() {
  local r="$TMP/$1"
  mkdir -p "$r/bin"
  git -C "$r" init -q
  # 레포마다 내용이 달라야 SHA 가 갈린다(빈 커밋은 같은 초에 만들면 SHA 가 같다)
  printf '%s\n' "$1" > "$r/name"
  cat > "$r/bin/ci" <<'CI'
#!/bin/sh
name=$(basename "$(pwd)")
echo "start $name $(date +%s)" >> "$CI_LOG"
sleep "${CI_SLEEP:-0}"
echo "end $name $(date +%s)" >> "$CI_LOG"
exit "${CI_RC:-0}"
CI
  chmod +x "$r/bin/ci"
  # bin/ci 도 커밋한다 — 미추적 파일이 있으면 run 이 폐기한다(#640)
  git -C "$r" add name bin/ci
  git -C "$r" -c user.name=t -c user.email=t@t commit -q -m "init $1"
  printf '%s' "$r"
}
slug_of() { printf '%s' "$(cd "$1" && pwd -P)" | sed 's#[/ ]#_#g; s#^_##'; }
head_of() { git -C "$1" rev-parse HEAD; }
fake_sha() { printf "$1%.0s" $(seq 1 40); }   # 존재하지 않는 40자 SHA
# wait_file <path> [초] — 백그라운드 잡의 결과를 기다린다
wait_file() { local i=0; while [ ! -f "$1" ] && [ $i -lt "${2:-30}" ]; do sleep 1; i=$((i + 1)); done; [ -f "$1" ]; }
# wait_status <sha> <running|queued N> — 큐 상태 전이를 조건으로 기다린다(고정 sleep 대신, 0.2초 폴·최대 10초)
wait_status() { local i=0; while [ "$("$SUT" status "$1")" != "$2" ] && [ $i -lt 50 ]; do sleep 0.2; i=$((i + 1)); done; }

echo "[ci-queue] 1) 단독 실행 pass → result·status(pending→success)"
R1=$(make_repo r1); S1=$(head_of "$R1"); SL1=$(slug_of "$R1")
rc=0; "$SUT" run "$R1" "$S1" >/dev/null 2>&1 || rc=$?
assert_eq "pass exit" "$rc" 0
assert_file "pass result" "$HOME/.claude/.local-ci/$SL1/$S1.result"
assert_eq "pass verdict" "$(cat "$HOME/.claude/.local-ci/$SL1/$S1.result")" pass
assert_file "pass log" "$HOME/.claude/.local-ci/$SL1/$S1.log"
assert_eq "status pending 게시" "$(grep -c "statuses/$S1 .*state=pending" "$GH_LOG")" 2   # 대기열 + 실행 중
assert_eq "status success 게시" "$(grep -c "statuses/$S1 .*state=success" "$GH_LOG")" 1
assert_eq "큐 비움" "$(ls -A "$QDIR" 2>/dev/null | wc -l | tr -d ' ')" 0

echo "[ci-queue] 2) result dedup — 이미 검사된 SHA 는 bin/ci 를 다시 돌리지 않는다"
: > "$CI_LOG"
rc=0; "$SUT" run "$R1" "$S1" >/dev/null 2>&1 || rc=$?
assert_eq "dedup exit(pass)" "$rc" 0
assert_eq "dedup 무실행" "$(wc -l < "$CI_LOG" | tr -d ' ')" 0

echo "[ci-queue] 3) 단독 실행 fail → result=fail · exit 1 · status failure"
R2=$(make_repo r2); S2=$(head_of "$R2"); SL2=$(slug_of "$R2")
rc=0; CI_RC=1 "$SUT" run "$R2" "$S2" >/dev/null 2>&1 || rc=$?
assert_eq "fail exit" "$rc" 1
assert_eq "fail verdict" "$(cat "$HOME/.claude/.local-ci/$SL2/$S2.result")" fail
assert_eq "status failure 게시" "$(grep -c "statuses/$S2 .*state=failure" "$GH_LOG")" 1
rc=0; "$SUT" run "$R2" "$S2" >/dev/null 2>&1 || rc=$?
assert_eq "dedup exit(fail 은 1 유지)" "$rc" 1

echo "[ci-queue] 4) 두 잡 직렬 — 먼저 발급된 티켓이 먼저, 실행 구간 무겹침"
R3=$(make_repo r3); S3=$(head_of "$R3"); SL3=$(slug_of "$R3")
R4=$(make_repo r4); S4=$(head_of "$R4"); SL4=$(slug_of "$R4")
: > "$CI_LOG"
CI_SLEEP=1 "$SUT" run "$R3" "$S3" >/dev/null 2>&1 &
p3=$!
wait_status "$S3" running
CI_SLEEP=1 "$SUT" run "$R4" "$S4" >/dev/null 2>&1 &
p4=$!
wait $p3 $p4
assert_file "잡3 result" "$HOME/.claude/.local-ci/$SL3/$S3.result"
assert_file "잡4 result" "$HOME/.claude/.local-ci/$SL4/$S4.result"
assert_eq "실행 순서" "$(awk '{print $1, $2}' "$CI_LOG" | tr '\n' ' ' | sed 's/ $//')" "start r3 end r3 start r4 end r4"
end3=$(awk '$1=="end" && $2=="r3"{print $3}' "$CI_LOG"); start4=$(awk '$1=="start" && $2=="r4"{print $3}' "$CI_LOG")
[ "${start4:-0}" -ge "${end3:-1}" ] && ok || bad "무겹침 — r4 시작($start4) < r3 종료($end3)"
assert_eq "큐 비움(직렬 후)" "$(ls -A "$QDIR" 2>/dev/null | wc -l | tr -d ' ')" 0

echo "[ci-queue] 5) HEAD 이동 폐기 — 티켓 SHA ≠ 실행 시점 HEAD 면 exit 2, result 없음"
R5=$(make_repo r5); S5old=$(head_of "$R5"); SL5=$(slug_of "$R5")
git -C "$R5" -c user.name=t -c user.email=t@t commit -q --allow-empty -m next
rc=0; "$SUT" run "$R5" "$S5old" >/dev/null 2>&1 || rc=$?
assert_eq "폐기 exit" "$rc" 2
assert_nofile "폐기 result 없음" "$HOME/.claude/.local-ci/$SL5/$S5old.result"
assert_eq "큐 비움(폐기 후)" "$(ls -A "$QDIR" 2>/dev/null | wc -l | tr -d ' ')" 0

echo "[ci-queue] 5b) 미커밋 변경 폐기 — HEAD 가 SHA 여도 워킹트리가 더러우면 bin/ci 없이 exit 2 (#640)"
for kind in tracked untracked; do
  R=$(make_repo "r5$kind"); S=$(head_of "$R"); SL=$(slug_of "$R")
  # 미추적 쪽은 status.showUntrackedFiles=no 설정이 검사를 끄지 못하는지까지 본다
  if [ "$kind" = tracked ]; then echo more >> "$R/name"; else touch "$R/new-file"; git -C "$R" config status.showUntrackedFiles no; fi
  rc=0; "$SUT" run "$R" "$S" >/dev/null 2>&1 || rc=$?
  assert_eq "$kind 폐기 exit" "$rc" 2
  assert_nofile "$kind 폐기 result 없음" "$HOME/.claude/.local-ci/$SL/$S.result"
  assert_eq "$kind 폐기 bin/ci 미실행" "$(grep -c "start r5$kind" "$CI_LOG")" 0
  assert_eq "$kind 폐기 status error" "$(grep -c "statuses/$S .*state=error.*커밋하지 않은 변경" "$GH_LOG")" 1
done
out=$(CI_QUEUE_WAIT_GRACE=1 "$SUT" wait "$S" 2>&1) || true
case "$out" in *"커밋하지 않은 변경"*) ok ;; *) bad "wait 는 폐기 사유를 보여야 한다: $out" ;; esac
# git status 자체가 실패하면(index 손상) 깨끗함으로 통과하지 않고 실행 불가 3
R=$(make_repo r5badidx); S=$(head_of "$R"); printf 'garbage' > "$R/.git/index"
rc=0; "$SUT" run "$R" "$S" >/dev/null 2>&1 || rc=$?
assert_eq "status 실패 exit 3 · bin/ci 미실행" "$rc$(grep -c 'start r5badidx' "$CI_LOG")" 30

echo "[ci-queue] 6) ROOT 부재 → exit 3"
rc=0; "$SUT" run "$TMP/nope" "$S1" >/dev/null 2>&1 || rc=$?
assert_eq "ROOT 부재 exit" "$rc" 3

echo "[ci-queue] 7) 죽은 티켓·죽은 .running 회수 — 앞에 유령이 있어도 실행된다"
R6=$(make_repo r6); S6=$(head_of "$R6"); SL6=$(slug_of "$R6")
mkdir -p "$QDIR/.running"
ghost="$QDIR/0000000001.99999999.$(fake_sha d)"
printf 'slug=x\n' > "$ghost"
echo 99999999 > "$QDIR/.running/pid"
rc=0; "$SUT" run "$R6" "$S6" >/dev/null 2>&1 || rc=$?
assert_eq "유령 뒤 실행 exit" "$rc" 0
assert_file "유령 뒤 result" "$HOME/.claude/.local-ci/$SL6/$S6.result"
assert_nofile "유령 티켓 회수" "$ghost"
assert_eq "큐 비움(회수 후)" "$(ls -A "$QDIR" 2>/dev/null | wc -l | tr -d ' ')" 0

echo "[ci-queue] 8) status — 실행 중/대기열 위치, 같은 SHA 는 중복 발급 없이 기존 티켓을 기다린다"
R7=$(make_repo r7); S7=$(head_of "$R7"); SL7=$(slug_of "$R7")
R8=$(make_repo r8); S8=$(head_of "$R8")
: > "$CI_LOG"
CI_SLEEP=3 "$SUT" run "$R7" "$S7" >/dev/null 2>&1 &
p7=$!
wait_status "$S7" running
"$SUT" run "$R8" "$S8" >/dev/null 2>&1 &
p8=$!
wait_status "$S8" "queued 1"
assert_eq "status running" "$("$SUT" status "$S7")" running
assert_eq "status queued 1" "$("$SUT" status "$S8")" "queued 1"
assert_eq "status none" "$("$SUT" status "$(fake_sha a)")" none
assert_eq "status 전체 줄 수" "$("$SUT" status | wc -l | tr -d ' ')" 2
# 같은 SHA 를 다시 run — 티켓을 새로 내지 않고(bin/ci 1회) 기존 결과를 받아 exit 0
rc=0; "$SUT" run "$R7" "$S7" >/dev/null 2>&1 || rc=$?
assert_eq "중복 발급 없음 exit" "$rc" 0
wait $p7 $p8
assert_eq "중복 발급 없음 — r7 은 1회 실행" "$(grep -c 'start r7' "$CI_LOG")" 1
assert_file "r8 result" "$HOME/.claude/.local-ci/$(slug_of "$R8")/$S8.result"

echo "[ci-queue] 9) --slug/--repo — 결과 위치를 호출자가 지정(run-local-ci 의 메인 슬러그 계약)"
R9=$(make_repo r9); S9=$(head_of "$R9")
rc=0; "$SUT" run "$R9" "$S9" --slug custom_slug --repo o/r >/dev/null 2>&1 || rc=$?
assert_eq "--slug exit" "$rc" 0
assert_file "--slug result" "$HOME/.claude/.local-ci/custom_slug/$S9.result"
assert_eq "--repo 로 status 게시" "$(grep -c "repos/o/r/statuses/$S9 .*state=success" "$GH_LOG")" 1

echo "[local-ci.sh] 10) 훅 ROOT — 입력 cwd 기준 · 명령 앞 'cd X &&' · 'cd X;' 파싱"
H1=$(make_repo h1); HS1=$(head_of "$H1"); HSL1=$(slug_of "$H1")
H2=$(make_repo h2); HS2=$(head_of "$H2"); HSL2=$(slug_of "$H2")
H3=$(make_repo h3); HS3=$(head_of "$H3"); HSL3=$(slug_of "$H3")
mkdir -p "$TMP/elsewhere"
# (a) cwd 가 레포, 단독 git push — 세션에 wait 명령을 additionalContext 로 알린다
hook_out=$(printf '{"cwd":"%s","tool_input":{"command":"git push"}}' "$H1" | bash "$HOOK" 2>/dev/null)
wait_file "$HOME/.claude/.local-ci/$HSL1/$HS1.result" 20 && ok || bad "훅(a) cwd 레포 — result 없음"
ctx=$(printf '%s' "$hook_out" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
case "$ctx" in *"ci-queue.sh wait $HS1"*) ok ;; *) bad "훅(a) additionalContext 에 wait 명령 없음: $ctx" ;; esac
case "$ctx" in *run_in_background*) ok ;; *) bad "훅(a) additionalContext 에 백그라운드 안내 없음" ;; esac
# (b) cwd 는 딴 곳, 명령이 'cd <레포> && git push'
printf '{"cwd":"%s","tool_input":{"command":"cd %s && git push -u origin x"}}' "$TMP/elsewhere" "$H2" | bash "$HOOK" >/dev/null 2>&1
wait_file "$HOME/.claude/.local-ci/$HSL2/$HS2.result" 20 && ok || bad "훅(b) cd && — result 없음"
# (c) 상대경로 cd + ';' 구분자 — cwd 기준으로 해석
printf '{"cwd":"%s","tool_input":{"command":"cd h3; git push"}}' "$TMP" | bash "$HOOK" >/dev/null 2>&1
wait_file "$HOME/.claude/.local-ci/$HSL3/$HS3.result" 20 && ok || bad "훅(c) 상대 cd ; — result 없음"
# (d) cwd 가 git 레포가 아니고 cd 도 없음 → no-op(티켓·result 없음)
before=$(ls "$HOME/.claude/.local-ci" | wc -l | tr -d ' ')
printf '{"cwd":"%s","tool_input":{"command":"git push"}}' "$TMP/elsewhere" | bash "$HOOK" >/dev/null 2>&1
sleep 1
assert_eq "훅(d) 비레포 no-op" "$(ls "$HOME/.claude/.local-ci" | wc -l | tr -d ' ')" "$before"
# (e) git push 가 아닌 명령 → no-op
printf '{"cwd":"%s","tool_input":{"command":"git status"}}' "$H1" | bash "$HOOK" >/dev/null 2>&1
assert_eq "훅(e) 비-push no-op" "$(ls -A "$QDIR" 2>/dev/null | wc -l | tr -d ' ')" 0
# (f) HEAD 를 올리지 않는 push 만 있으면 no-op — SHA·원격 브랜치 refspec · 태그 · 미러(배포용 체크아웃의 승격 명령 꼴)
HF=$(make_repo hf); HSLF=$(slug_of "$HF"); git -C "$HF" tag v1
printf '{"cwd":"%s","tool_input":{"command":"git push origin \\"${T}:refs/heads/release\\" && git push origin v1 && git push mini origin/main:refs/heads/main v1 2>&1 | tail -3 && git push origin tag v1 refs/tags/v1 > /tmp/push.log && git push --repo origin \\"${T}:release\\""}}' "$HF" \
  | bash "$HOOK" >/dev/null 2>&1
sleep 1
assert_eq "훅(f) HEAD 아닌 push no-op" "$(ls -A "$QDIR" 2>/dev/null | wc -l | tr -d ' ')$(ls -d "$HOME/.claude/.local-ci/$HSLF" 2>/dev/null | wc -l | tr -d ' ')" 00

echo "[ci-queue] 11) wait — 결과 있으면 즉시(pass=0·fail=1), 실행 중이면 끝날 때 깨어남, 큐에 없으면 grace 뒤 2, 타임아웃 124"
rc=0; out=$("$SUT" wait "$S1" 2>&1) || rc=$?
assert_eq "wait pass exit" "$rc" 0
case "$out" in *"$(printf '%s' "$S1" | cut -c1-8) pass"*) ok ;; *) bad "wait pass 출력: $out" ;; esac
rc=0; out=$("$SUT" wait "$S2" 2>&1) || rc=$?
assert_eq "wait fail exit" "$rc" 1
case "$out" in *"bin/ci 마지막 출력"*) ok ;; *) bad "wait fail 은 로그 꼬리를 보여야 한다: $out" ;; esac
# 다른 세션이 큐에 넣은 잡을 이 세션이 wait — 진행 중엔 블록, 끝나면 0
R10=$(make_repo r10); S10=$(head_of "$R10")
CI_SLEEP=2 "$SUT" run "$R10" "$S10" >/dev/null 2>&1 &
p10=$!
wait_status "$S10" running
t0=$(date +%s)
rc=0; out=$("$SUT" wait "$S10" 2>&1) || rc=$?
t1=$(date +%s)
assert_eq "wait 실행 중 → 완료 exit" "$rc" 0
[ $((t1 - t0)) -ge 1 ] && ok || bad "wait 가 블록하지 않았다(${t1}-${t0})"
case "$out" in *"실행 중"*) ok ;; *) bad "wait 진행 출력에 '실행 중' 없음: $out" ;; esac
wait $p10
# 큐에 없고 결과도 없음 → grace(1초) 뒤 exit 2
rc=0; out=$(CI_QUEUE_WAIT_GRACE=1 "$SUT" wait "$(fake_sha b)" 2>&1) || rc=$?
assert_eq "wait 큐 부재 exit" "$rc" 2
case "$out" in *"재등록"*) ok ;; *) bad "wait 큐 부재 안내 없음: $out" ;; esac
# 타임아웃 — 실행 중인데 --timeout 이 먼저 → 124
R11=$(make_repo r11); S11=$(head_of "$R11")
CI_SLEEP=3 "$SUT" run "$R11" "$S11" >/dev/null 2>&1 &
p11=$!
wait_status "$S11" running
rc=0; "$SUT" wait "$S11" --timeout 1 >/dev/null 2>&1 || rc=$?
assert_eq "wait 타임아웃 exit" "$rc" 124
wait $p11

echo "[ci-queue] 10z) 같은 초 티켓 정렬 — pid 0패딩이라 9 < 10 (사전순 뒤집힘 없음)"
t9="$QDIR/0000000001.0000000009.$(fake_sha 9)"; t10="$QDIR/0000000001.0000000010.$(fake_sha 1)"
sleep 300 & longlived=$!
printf 'slug=x\n' > "$t9"; printf 'slug=x\n' > "$t10"
# 살아있는 것처럼 보이게 이름의 pid 를 longlived 로 — 정렬만 보므로 pid 필드는 패딩 형식만 맞으면 된다
first=$(for t in "$QDIR"/*; do [ -f "$t" ] && printf '%s\n' "${t##*/}"; done | head -1)
assert_eq "같은 초 정렬 9 먼저" "$first" "${t9##*/}"
rm -f "$t9" "$t10"; kill $longlived 2>/dev/null; wait $longlived 2>/dev/null; longlived=""

echo "[ci-queue] 11a) wait 경계 — 비정수 --timeout 은 usage(64) · 큐 부재 + timeout<grace 는 2(124 아님)"
rc=0; "$SUT" wait "$S1" --timeout abc >/dev/null 2>&1 || rc=$?
assert_eq "비정수 timeout" "$rc" 64
rc=0; CI_QUEUE_WAIT_GRACE=100 "$SUT" wait "$(fake_sha c)" --timeout 1 >/dev/null 2>&1 || rc=$?
assert_eq "큐 부재 timeout<grace → 2" "$rc" 2

echo "[ci-queue] 11b) forget — 결과 캐시를 지우면 같은 SHA 가 다시 돈다 · queue.log 에 흔적"
: > "$CI_LOG"
rc=0; "$SUT" forget "$S1" >/dev/null 2>&1 || rc=$?
assert_eq "forget exit" "$rc" 0
assert_nofile "forget result 삭제" "$HOME/.claude/.local-ci/$SL1/$S1.result"
rc=0; "$SUT" run "$R1" "$S1" >/dev/null 2>&1 || rc=$?
assert_eq "forget 뒤 재실행" "$(grep -c 'start r1' "$CI_LOG")" 1
grep -q "forget" "$HOME/.claude/.local-ci/queue.log" && ok || bad "queue.log 에 forget 기록 없음"

echo "[ci-queue] 11c) 나이 백스톱 — pid 가 살아 있어도 MAX_AGE 넘은 티켓은 유령으로 회수"
R12=$(make_repo r12); S12=$(head_of "$R12")
sleep 300 & longlived=$!
old="$QDIR/0000000001.$longlived.$(fake_sha e)"; printf 'slug=x\n' > "$old"
rc=0; CI_QUEUE_TICKET_MAX_AGE=60 "$SUT" run "$R12" "$S12" >/dev/null 2>&1 || rc=$?
assert_eq "나이 백스톱 뒤 실행" "$rc" 0
assert_nofile "늙은 티켓 회수" "$old"
kill $longlived 2>/dev/null; wait $longlived 2>/dev/null

echo "[ci-queue] 11c2) 나이 백스톱은 자기·실행 중 티켓엔 안 걸린다(MAX_AGE=0 이어도 A 실행·B 대기 완주)"
R14=$(make_repo r14); S14=$(head_of "$R14"); R15=$(make_repo r15); S15=$(head_of "$R15")
: > "$CI_LOG"
CI_QUEUE_TICKET_MAX_AGE=0 CI_SLEEP=2 "$SUT" run "$R14" "$S14" >/dev/null 2>&1 & p14=$!
wait_status "$S14" running
CI_QUEUE_TICKET_MAX_AGE=0 "$SUT" run "$R15" "$S15" >/dev/null 2>&1 & p15=$!
wait $p14; rc14=$?; wait $p15; rc15=$?
assert_eq "MAX_AGE=0 A 완주" "$rc14" 0
assert_eq "MAX_AGE=0 B 완주" "$rc15" 0
assert_eq "MAX_AGE=0 실행 순서" "$(awk '{print $1, $2}' "$CI_LOG" | tr '\n' ' ' | sed 's/ $//')" "start r14 end r14 start r15 end r15"

echo "[ci-queue] 11c3) 같은 SHA 동시 run 두 개 → bin/ci 는 1회, 둘 다 pass"
R16=$(make_repo r16); S16=$(head_of "$R16")
: > "$CI_LOG"
CI_SLEEP=1 "$SUT" run "$R16" "$S16" >/dev/null 2>&1 & p16a=$!
CI_SLEEP=1 "$SUT" run "$R16" "$S16" --slug other_slug >/dev/null 2>&1 & p16b=$!
wait $p16a; rca=$?; wait $p16b; rcb=$?
assert_eq "동시 run a" "$rca" 0
assert_eq "동시 run b" "$rcb" 0
assert_eq "동시 run bin/ci 1회" "$(grep -c 'start r16' "$CI_LOG")" 1

echo "[ci-queue] 11d) TERM — 실행 중 잡을 죽이면 bin/ci 자식도 죽고 실행권·티켓이 풀린다"
R13=$(make_repo r13); S13=$(head_of "$R13")
CI_SLEEP=20.31 "$SUT" run "$R13" "$S13" >/dev/null 2>&1 &
p13=$!
wait_status "$S13" running
kill -TERM $p13; wait $p13 2>/dev/null
sleep 0.5
assert_eq "TERM 뒤 큐 비움" "$(ls -A "$QDIR" 2>/dev/null | wc -l | tr -d ' ')" 0
[ -z "$(pgrep -f "sleep 20.31" 2>/dev/null)" ] && ok || bad "TERM 뒤 bin/ci 자식(sleep 20.31)이 살아 있다"
assert_nofile "TERM 뒤 result 없음" "$HOME/.claude/.local-ci/$(slug_of "$R13")/$S13.result"

echo "[ci-queue] 11e) ROOT 가 git 이 아니면(HEAD 못 읽음) exit 3, 폐기(2)와 구분"
mkdir -p "$TMP/notgit/bin"; printf '#!/bin/sh\nexit 0\n' > "$TMP/notgit/bin/ci"; chmod +x "$TMP/notgit/bin/ci"
rc=0; "$SUT" run "$TMP/notgit" "$(fake_sha f)" >/dev/null 2>&1 || rc=$?
assert_eq "HEAD 못 읽음 exit" "$rc" 3
assert_eq "status error 게시(폐기 아님)" "$(grep -c "statuses/$(fake_sha f) .*state=error" "$GH_LOG")" 1

echo "[local-ci.sh] 11f) 훅 — 선두 cd 경로가 디렉터리가 아니면 세션에 경고를 덧붙인다"
hook_out=$(printf '{"cwd":"%s","tool_input":{"command":"cd $WT && git push"}}' "$H1" | bash "$HOOK" 2>/dev/null)
ctx=$(printf '%s' "$hook_out" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
case "$ctx" in *"해석하지 못해"*) ok ;; *) bad "훅 cd 미해석 경고 없음: $ctx" ;; esac
sleep 1   # 위 훅이 H1 HEAD(이미 result 있음)를 dedup 으로 끝내길 기다림

echo "[local-ci.sh] 11g) 훅 — 멀티라인 명령의 마지막 줄 git push 도 잡고, --dry-run 은 no-op"
H4=$(make_repo h4); HS4=$(head_of "$H4"); HSL4=$(slug_of "$H4")
printf '{"cwd":"%s","tool_input":{"command":"git commit --allow-empty -qm y\\ngit push"}}' "$H4" | bash "$HOOK" >/dev/null 2>&1
wait_file "$HOME/.claude/.local-ci/$HSL4/$HS4.result" 20 && ok || bad "훅 멀티라인 — result 없음"
H5=$(make_repo h5); HS5=$(head_of "$H5"); HSL5=$(slug_of "$H5")
printf '{"cwd":"%s","tool_input":{"command":"git push --dry-run origin x"}}' "$H5" | bash "$HOOK" >/dev/null 2>&1
sleep 1
assert_nofile "훅 --dry-run no-op" "$HOME/.claude/.local-ci/$HSL5/$HS5.result"

echo "[run-local-ci.sh] 11h) 루프 헬퍼 — 큐 경유 pass=0 · 메인 슬러그에 결과 · HEAD 이동=2"
RL="$DIR/run-local-ci.sh"
mkdir -p "$TMP/proj"; M=$(make_repo proj/r); WT="$M/.claude/worktrees/issue-5"; mkdir -p "$M/.claude/worktrees"
git -C "$M" worktree add -q "$WT" -b agent/issue-5 >/dev/null 2>&1
export ISSUE_RUNNER_REPOS_CONF="$TMP/no-such-repos.conf"  # 머신의 repos.conf 에 안 걸리게
git -C "$WT" -c user.name=t -c user.email=t@t commit -q --allow-empty -m wt
WSHA=$(head_of "$WT"); MSLUG=$(slug_of "$M")
rc=0; ISSUE_RUNNER_PROJECTS_ROOT="$TMP/proj" bash "$RL" o/r 5 >/dev/null 2>&1 || rc=$?
assert_eq "run-local-ci pass" "$rc" 0
assert_file "run-local-ci 메인 슬러그 result" "$HOME/.claude/.local-ci/$MSLUG/$WSHA.result"
git -C "$WT" -c user.name=t -c user.email=t@t commit -q --allow-empty -m moved
NEW=$(head_of "$WT")
git -C "$WT" -c user.name=t -c user.email=t@t commit -q --allow-empty -m moved2   # NEW 는 이제 옛 HEAD
rc=0; "$SUT" run "$WT" "$NEW" --slug "$MSLUG" >/dev/null 2>&1 || rc=$?
assert_eq "워크트리 HEAD 이동 → 폐기 2" "$rc" 2

echo "[ci-queue] 11i) 7일 prune — fail 로그만 .fail-archive/<slug>/ 로 옮기고, 보관소는 CI_FAIL_LOG_RETENTION_DAYS(30)일 넘은 것을 지운다 (#585)"
# days_ago <n> — touch -t 용 타임스탬프(BSD date 우선, GNU date 폴백)
days_ago() { date -v-"$1"d +%Y%m%d%H%M 2>/dev/null || date -d "$1 days ago" +%Y%m%d%H%M; }
P=$(make_repo prune1); PS=$(head_of "$P"); PSL=$(slug_of "$P")
PC="$HOME/.claude/.local-ci/$PSL"; PA="$HOME/.claude/.local-ci/.fail-archive/$PSL"
FSHA=$(fake_sha f); OSHA=$(fake_sha e); ASHA=$(fake_sha d)
mkdir -p "$PC" "$PA"
echo fail > "$PC/$FSHA.result"; echo "fail-boom" > "$PC/$FSHA.log"
echo pass > "$PC/$OSHA.result"; echo "pass-ok" > "$PC/$OSHA.log"
echo "old-archived" > "$PA/$ASHA.log"
touch -t "$(days_ago 8)" "$PC/$FSHA.result" "$PC/$FSHA.log" "$PC/$OSHA.result" "$PC/$OSHA.log"
touch -t "$(days_ago 31)" "$PA/$ASHA.log"
"$SUT" run "$P" "$PS" >/dev/null 2>&1
assert_eq "fail 로그 보관소로 이동" "$(cat "$PA/$FSHA.log" 2>/dev/null)" "fail-boom"
assert_nofile "fail .result 는 prune" "$PC/$FSHA.result"
assert_nofile "fail 로그는 캐시에서 빠짐" "$PC/$FSHA.log"
assert_nofile "pass 로그 prune(보관 안 함)" "$PC/$OSHA.log"
assert_nofile "pass .result prune" "$PC/$OSHA.result"
assert_nofile "pass 로그는 보관소에 없음" "$PA/$OSHA.log"
assert_nofile "31일 지난 보관 로그 정리" "$PA/$ASHA.log"

echo "[ci-queue] 11j) P0 는 대기 줄 맨 앞 — 실행 중인 잡은 끊지 않고, P0 끼리는 먼저 온 순서, status 번호 = 실행 순서 (#692)"
# gh 스텁 — graphql(P0 조회)만 P0_MODE 로 가른다: issue7 = PR 없음·이슈 #7 이 P0 / pr = PR 라벨 P0(번호 조회는 NOT_FOUND 로 gh 비0) / fail / slow
cat > "$TMP/stub/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${GH_LOG:?}"
case "$*" in *graphql*) ;; *) exit 0 ;; esac
case "${P0_MODE:-}" in
  issue7) case "$*" in *"issue(number:7)"*) echo '{"data":{"repository":{"pullRequests":{"nodes":[]},"issue":{"state":"OPEN","labels":{"nodes":[{"name":"P0"}]}}}}}' ;; esac ;;
  pr) echo '{"data":{"repository":{"pullRequests":{"nodes":[{"labels":{"nodes":[{"name":"P0"}]},"closingIssuesReferences":{"nodes":[]}}]},"issue":null}},"errors":[{"type":"NOT_FOUND"}]}'; exit 1 ;;
  fail) exit 1 ;;
  slow) exec sleep 60.92 ;;
esac
exit 0
STUB
# p0_hold <이름> — 실행권을 쥔 잡 하나를 세운다(전역 HOLD_PID·HOLD_SHA). CI 는 $TMP/release 가 생길 때까지 돈다
p0_hold() {
  local r; r=$(make_repo "$1")
  printf '#!/bin/sh\necho "start %s" >> "$CI_LOG"\ni=0; while [ ! -f "%s" ] && [ $i -lt 300 ]; do sleep 0.2; i=$((i+1)); done\necho "end %s" >> "$CI_LOG"\n' "$1" "$TMP/release" "$1" > "$r/bin/ci"
  git -C "$r" -c user.name=t -c user.email=t@t commit -q -am hold
  rm -f "$TMP/release"; : > "$CI_LOG"
  HOLD_SHA=$(head_of "$r")
  "$SUT" run "$r" "$HOLD_SHA" >/dev/null 2>&1 & HOLD_PID=$!
  wait_status "$HOLD_SHA" running
}
ci_starts() { awk '$1=="start"{print $2}' "$CI_LOG" | tr '\n' ' ' | sed 's/ $//'; }
PN=$(make_repo pn); PNS=$(head_of "$PN"); PA1=$(make_repo pa1); PA1S=$(head_of "$PA1"); PB1=$(make_repo pb1); PB1S=$(head_of "$PB1")
p0_hold ph1
# 옛 형식 티켓(살아 있는 pid) — 일반 줄에서 제 번호로 세어지고 회수되지 않는다
sleep 300 & longlived=$!
oldt="$QDIR/$(printf '%010d.%010d.%s' "$(date +%s)" "$longlived" "$(fake_sha a)")"; printf 'slug=old\n' > "$oldt"
wait_status "$(fake_sha a)" "queued 1"
"$SUT" run "$PN" "$PNS" >/dev/null 2>&1 & pn=$!
wait_status "$PNS" "queued 2"
"$SUT" run "$PA1" "$PA1S" --p0 >/dev/null 2>&1 & pa=$!
wait_status "$PA1S" "queued 1"
sleep 1.1   # 티켓 시각은 초 단위 — 같은 초의 pid 순에 기대지 않게
"$SUT" run "$PB1" "$PB1S" --p0 >/dev/null 2>&1 & pb=$!
wait_status "$PB1S" "queued 2"
assert_eq "P0 대기 번호" "$("$SUT" status | awk '{print ($1=="queued" ? $2" "$3 : $1" "$2)}' | sort | tr '\n' ' ')" \
  "$(printf '%s\n' "running $HOLD_SHA" "1 $PA1S" "2 $PB1S" "3 $(fake_sha a)" "4 $PNS" | sort | tr '\n' ' ')"
kill $longlived 2>/dev/null; wait $longlived 2>/dev/null; longlived=""
touch "$TMP/release"; wait $HOLD_PID $pn $pa $pb
assert_eq "P0 실행 순서(실행 중 잡은 완주)" "$(ci_starts)|$(sed -n 2p "$CI_LOG")" "ph1 pa1 pb1 pn|end ph1"

echo "[ci-queue] 11k) P0 자동 판정 — 브랜치 이슈 번호(PR 없음)·PR 라벨, 늦은 P0 는 먼저 선 같은 SHA 의 일반 티켓을 앞지른다 (#692)"
PN=$(make_repo pn2); PNS=$(head_of "$PN"); PI=$(make_repo pi); PIS=$(head_of "$PI"); git -C "$PI" checkout -q -b agent/issue-7
PP=$(make_repo pp); PPS=$(head_of "$PP"); git -C "$PP" checkout -q -b fix/x-99
p0_hold ph2
"$SUT" run "$PN" "$PNS" >/dev/null 2>&1 & pn=$!
wait_status "$PNS" "queued 1"
P0_MODE=issue7 bash -c 'printf "{\"cwd\":\"%s\",\"tool_input\":{\"command\":\"git push\"}}" "$1" | bash "$2"' _ "$PI" "$HOOK" >/dev/null 2>&1   # 첫 push 훅
wait_status "$PIS" "queued 1"
"$SUT" run "$PP" "$PPS" >/dev/null 2>&1 & pp1=$!
wait_status "$PPS" "queued 3"
P0_MODE=pr "$SUT" run "$PP" "$PPS" >/dev/null 2>&1 & pp2=$!
wait_status "$PPS" "queued 2"
touch "$TMP/release"; wait $HOLD_PID $pn $pp1 $pp2
assert_eq "자동 P0 실행 순서(같은 SHA 는 1회)" "$(ci_starts)" "ph2 pi pp pn2"

echo "[ci-queue] 11l) P0 조회 실패·지연 — 일반 티켓으로 들어가고 테스트를 막지 않는다 (#692)"
for mode in fail slow; do
  PN=$(make_repo "pn$mode"); PNS=$(head_of "$PN"); PX=$(make_repo "px$mode"); PXS=$(head_of "$PX"); git -C "$PX" checkout -q -b agent/issue-7
  p0_hold "ph$mode"
  "$SUT" run "$PN" "$PNS" >/dev/null 2>&1 & pn=$!
  wait_status "$PNS" "queued 1"
  P0_MODE=$mode CI_P0_LOOKUP_TIMEOUT=1 "$SUT" run "$PX" "$PXS" >/dev/null 2>&1 & px=$!
  wait_status "$PXS" "queued 2"
  touch "$TMP/release"; wait $HOLD_PID $pn; rc=0; wait $px || rc=$?
  assert_eq "조회 $mode → 실행" "$rc $(ci_starts)" "0 ph$mode pn$mode px$mode"
done
[ -z "$(pgrep -f 'sleep 60.92' 2>/dev/null)" ] && ok || bad "느린 조회 프로세스가 살아 있다"

echo "[ci-gate] 12) 게이트 — 다른 슬러그의 result 도 SHA 로 찾고, 결과 없음은 실행 중/대기열/없음으로 안내"
GATE="$DIR/../hooks/ci-gate-before-pr-merge.sh"
G=$(make_repo g1); GSHA=$(head_of "$G")
# gh 스텁을 게이트용으로 교체 — PR head SHA 는 GATE_SHA, 파일은 코드(문서 면제 아님)
cat > "$TMP/stub/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${GH_LOG:?}"
case "$*" in
  *"pr view"*headRefOid*) printf '{"headRefOid":"%s"}\n' "${GATE_SHA:?}" ;;
  *"pr view"*files*) echo '{"files":[{"path":"app/x.rb"}]}' ;;
  *) echo '' ;;
esac
exit 0
STUB
run_gate() {  # <sha> → rc, stderr 를 $TMP/gate.err 에
  printf '{"tool_input":{"command":"gh pr merge 5 --squash"}}' \
    | (cd "$G" && GATE_SHA="$1" bash "$GATE") >/dev/null 2>"$TMP/gate.err"
}
# (a) cwd 슬러그엔 없고 딴 슬러그에 pass → 통과(exit 0)
mkdir -p "$HOME/.claude/.local-ci/some_worktree_slug"
echo pass > "$HOME/.claude/.local-ci/some_worktree_slug/$GSHA.result"
rc=0; run_gate "$GSHA" || rc=$?
assert_eq "게이트 교차 슬러그 pass" "$rc" 0
# (b) 딴 슬러그에 fail → 차단 + 로그 꼬리
echo fail > "$HOME/.claude/.local-ci/some_worktree_slug/$GSHA.result"
echo "boom" > "$HOME/.claude/.local-ci/some_worktree_slug/$GSHA.log"
rc=0; run_gate "$GSHA" || rc=$?
assert_eq "게이트 교차 슬러그 fail" "$rc" 2
grep -q boom "$TMP/gate.err" && ok || bad "게이트 fail 로그 꼬리 없음: $(cat "$TMP/gate.err")"
rm -rf "$HOME/.claude/.local-ci/some_worktree_slug"
# (c) 결과 없음 + 큐에 없음 → 차단, '큐에도 없습니다'
rc=0; run_gate "$GSHA" || rc=$?
assert_eq "게이트 결과·큐 부재" "$rc" 2
grep -q "큐에도 없습니다" "$TMP/gate.err" && ok || bad "게이트 부재 안내 없음: $(cat "$TMP/gate.err")"
# (d) 실행 중 → '실행 중' + wait 안내 · (e) 대기열 → '대기열 1번째'
G2=$(make_repo g2); G2SHA=$(head_of "$G2")
CI_SLEEP=3 "$SUT" run "$G2" "$G2SHA" >/dev/null 2>&1 &
pg2=$!
wait_status "$G2SHA" running
rc=0; run_gate "$G2SHA" || rc=$?
assert_eq "게이트 실행 중 차단" "$rc" 2
grep -q "실행 중" "$TMP/gate.err" && grep -q "wait $G2SHA" "$TMP/gate.err" && ok || bad "게이트 실행 중 안내: $(cat "$TMP/gate.err")"
"$SUT" run "$G" "$GSHA" >/dev/null 2>&1 &
pg1=$!
wait_status "$GSHA" "queued 1"
rc=0; run_gate "$GSHA" || rc=$?
assert_eq "게이트 대기열 차단" "$rc" 2
grep -q "대기열 1번째" "$TMP/gate.err" && ok || bad "게이트 대기열 안내: $(cat "$TMP/gate.err")"
wait $pg2 $pg1
# 잡이 끝난 뒤엔 같은 SHA 가 통과
rc=0; run_gate "$GSHA" || rc=$?
assert_eq "게이트 완료 후 통과" "$rc" 0

echo "[ci-queue] 13) busy <DIR> — 실행 중 bin/ci 의 ROOT(하위 경로 포함)면 0 + SHA, 아니면 1 (#586)"
B1=$(make_repo b1); BS1=$(head_of "$B1"); B2=$(make_repo b2)
CI_SLEEP=4 "$SUT" run "$B1" "$BS1" >/dev/null 2>&1 &
pb1=$!
wait_status "$BS1" running
rc=0; out=$("$SUT" busy "$B1") || rc=$?
assert_eq "busy ROOT exit" "$rc" 0
assert_eq "busy ROOT 는 SHA 를 낸다" "$out" "$BS1"
rc=0; "$SUT" busy "$B1/bin" >/dev/null || rc=$?
assert_eq "busy 하위 경로" "$rc" 0
rc=0; "$SUT" busy "$B2" >/dev/null || rc=$?
assert_eq "busy 다른 레포" "$rc" 1
mkdir -p "${B1}x"
rc=0; "$SUT" busy "${B1}x" >/dev/null || rc=$?
assert_eq "busy 접두사만 같은 형제 디렉터리" "$rc" 1

echo "[guard-ci-root.sh] 14) 실행 중 ROOT 에서 테스트·HEAD 이동·워크트리 삭제를 막고 wait 명령을 알린다 (#586)"
GUARD="$DIR/../hooks/guard-ci-root.sh"
guard() {  # <cwd> <command> → rc, stderr 는 $TMP/guard.err
  jq -nc --arg c "$1" --arg m "$2" '{cwd:$c, tool_input:{command:$m}}' | bash "$GUARD" >/dev/null 2>"$TMP/guard.err"
}
rc=0; guard "$B1" "bin/rails test test/models" || rc=$?
assert_eq "가드 cwd ROOT 테스트 차단" "$rc" 2
grep -q "ci-queue.sh wait $BS1" "$TMP/guard.err" && ok || bad "가드 차단 사유에 wait 명령 없음: $(cat "$TMP/guard.err")"
rc=0; guard "$TMP/elsewhere" "cd $B1 && git commit -qm x" || rc=$?
assert_eq "가드 선두 cd 커밋 차단" "$rc" 2
rc=0; guard "$TMP/elsewhere" "git -C $B1 reset --hard HEAD~1" || rc=$?
assert_eq "가드 git -C HEAD 이동 차단" "$rc" 2
rc=0; guard "$TMP/elsewhere" "git worktree remove --force $B1" || rc=$?
assert_eq "가드 워크트리 삭제 차단" "$rc" 2
rc=0; guard "$B1" "git status && bin/rails routes" || rc=$?
assert_eq "가드 무관 명령 통과" "$rc" 0
rc=0; guard "$TMP/elsewhere" "git worktree remove --force '$B1'" || rc=$?
assert_eq "가드 작은따옴표 경로 워크트리 삭제 차단" "$rc" 2
rc=0; guard "$B1" "git -C $B2 status && git commit -qm x" || rc=$?
assert_eq "가드 -C 는 그 구간의 git 에만 — 뒤 commit 은 cwd(ROOT) 기준 차단" "$rc" 2
rc=0; guard "$B1" "printf 'git commit later'" || rc=$?
assert_eq "가드 인자 속 'git commit' 문구는 통과" "$rc" 0
rc=0; guard "$B1" "./bin/ci" || rc=$?
assert_eq "가드 같은 ROOT 에서 bin/ci 직접 실행 차단" "$rc" 2
rc=0; guard "$B2" "bin/rails test" || rc=$?
assert_eq "가드 다른 레포 테스트 통과" "$rc" 0
wait $pb1
rc=0; guard "$B1" "git commit -qm x" || rc=$?
assert_eq "가드 CI 끝난 뒤 통과" "$rc" 0
# 비정상 종료로 남은 .running(죽은 pid)은 실행 중이 아니다 — 가드가 세션을 영구히 막지 않는다
mkdir -p "$QDIR/.running"; echo 999999 > "$QDIR/.running/pid"; (cd "$B1" && pwd -P) > "$QDIR/.running/root"
rc=0; "$SUT" busy "$B1" >/dev/null || rc=$?
assert_eq "busy 죽은 pid 의 .running" "$rc" 1
rm -rf "$QDIR/.running"

echo "[ci-queue] 15) 실행 중 ROOT 가 사라지면 bin/ci 가 pass 로 끝나도 'ROOT 소실' 마커 · exit 3 · result 없음 (#586)"
# 실제 사고 모양 — 세션이 CI 도중 워크트리를 `git worktree remove --force` (메인 .git 은 남는다)
LM=$(make_repo l1); L1="$LM/.claude/worktrees/x"; mkdir -p "$LM/.claude/worktrees"
git -C "$LM" worktree add -q "$L1" -b l1x >/dev/null 2>&1
git -C "$L1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m wt
LS1=$(head_of "$L1"); LSL1=$(slug_of "$L1")
CI_SLEEP=2 CI_RC=0 "$SUT" run "$L1" "$LS1" >/dev/null 2>&1 &
pl1=$!
wait_status "$LS1" running
git -C "$LM" worktree remove --force "$L1"
rc=0; wait $pl1 || rc=$?
assert_eq "ROOT 소실 exit" "$rc" 3
assert_nofile "ROOT 소실 result 없음" "$HOME/.claude/.local-ci/$LSL1/$LS1.result"
grep -q "ROOT 소실" "$HOME/.claude/.local-ci/$LSL1/$LS1.log" && ok || bad "ROOT 소실 마커가 로그에 없음"
assert_eq "ROOT 소실 status error" "$(grep -c "statuses/$LS1 .*state=error" "$GH_LOG")" 1

echo "[ci-queue] 16) 실행 시간 초과 — CI_RUN_TIMEOUT 을 넘긴 bin/ci 는 손자까지 종료 · exit 4 · result 없음 · 뒤 티켓이 이어 돈다 (#611)"
R17=$(make_repo r17); S17=$(head_of "$R17"); SL17=$(slug_of "$R17")
R18=$(make_repo r18); S18=$(head_of "$R18"); SL18=$(slug_of "$R18")
# 멈춘 잡 모양 — bin/ci 가 손자 프로세스를 띄우고 자기도 잠든다
printf '#!/bin/sh\nsleep 30.71 &\nsleep 30.72\n' > "$R17/bin/ci"
git -C "$R17" -c user.name=t -c user.email=t@t commit -q -am stuck; S17=$(head_of "$R17")   # 더러운 워킹트리는 폐기된다(#640)
CI_RUN_TIMEOUT=2 "$SUT" run "$R17" "$S17" >/dev/null 2>&1 &
p17=$!
wait_status "$S17" running
"$SUT" run "$R18" "$S18" >/dev/null 2>&1 &
p18=$!
rc=0; wait $p17 || rc=$?
assert_eq "시간 초과 exit" "$rc" 4
assert_nofile "시간 초과 result 없음" "$HOME/.claude/.local-ci/$SL17/$S17.result"
grep -q "인프라: 실행 시간 초과" "$HOME/.claude/.local-ci/$SL17/$S17.log" && ok || bad "시간 초과 마커가 로그에 없음"
[ -z "$(pgrep -f "sleep 30.7" 2>/dev/null)" ] && ok || bad "시간 초과 뒤 bin/ci 손자(sleep 30.7x)가 살아 있다"
assert_eq "시간 초과 status error" "$(grep -c "statuses/$S17 .*state=error" "$GH_LOG")" 1
grep -q "${S17:0:8} 실행 시간 초과" "$HOME/.claude/.local-ci/queue.log" && ok || bad "queue.log 에 시간 초과 줄이 없음"
rc=0; wait $p18 || rc=$?
assert_eq "시간 초과 뒤 다음 티켓 pass" "$rc" 0
assert_file "다음 티켓 result" "$HOME/.claude/.local-ci/$SL18/$S18.result"

echo "[ci-queue exec] 17) bin/ci 와 겹치지 않고 status 에 보인다 · 결과 캐시 무기록 · P0 exec 는 일반 bin/ci 를 앞지른다 (#694)"
EX=$(make_repo ex); EXS=$(head_of "$EX"); git -C "$EX" checkout -q -b agent/issue-7
EN=$(make_repo en); ENS=$(head_of "$EN")
# gh 스텁 — 이슈 #7 만 P0(12절이 스텁을 바꿔 놓았다)
cat > "$TMP/stub/gh" <<'STUB'
#!/bin/sh
case "$*" in *"issue(number:7)"*) echo '{"data":{"repository":{"pullRequests":{"nodes":[]},"issue":{"state":"OPEN","labels":{"nodes":[{"name":"P0"}]}}}}}' ;; esac
exit 0
STUB
p0_hold eh
"$SUT" run "$EN" "$ENS" >/dev/null 2>&1 & pen=$!
wait_status "$ENS" "queued 1"
rm -f "$TMP/exec-go"
"$SUT" exec --root "$EX" -- sh -c 'echo "start exec" >> "$CI_LOG"; while [ ! -f "$1" ]; do sleep 0.2; done; echo "end exec" >> "$CI_LOG"; pwd -P; exit 7' _ "$TMP/exec-go" >"$TMP/exec.out" 2>/dev/null & pex=$!
wait_status "exec-$EXS" "queued 1"
assert_eq "exec 대기(P0 라 일반보다 앞)" "$("$SUT" status "exec-$EXS")|$("$SUT" status "$ENS")" "queued 1|queued 2"
touch "$TMP/release"
wait_status "exec-$EXS" running
assert_eq "exec 실행 중 status 줄" "$("$SUT" status | grep '^running ' | cut -d' ' -f1-4)" "running exec-$EXS $(slug_of "$EX") sh"
# 같은 ROOT 의 테스트는 가드가 막되, 줄을 서는 exec 는 통과 — 차단 안내는 결과가 남는 bin/ci 의 wait 이 아니라 status
rc=0; guard "$EX" "bin/rails test" || rc=$?
assert_eq "가드 exec 중 테스트 차단 + status 안내" "$rc $(grep -c 'ci-queue.sh status' "$TMP/guard.err") $(grep -c ' wait ' "$TMP/guard.err")" "2 1 0"
rc=0; guard "$EX" "$SUT exec -- bin/rails test:system" || rc=$?
assert_eq "가드 exec 로 줄 서는 테스트는 통과" "$rc" 0
touch "$TMP/exec-go"
rc=0; wait $pex || rc=$?
wait $pen $HOLD_PID
assert_eq "exec 종료 코드 · ROOT 에서 실행" "$rc $(cat "$TMP/exec.out")" "7 $(cd "$EX" && pwd -P)"
assert_eq "exec 무겹침·순서" "$(awk '{print $1, $2}' "$CI_LOG" | tr '\n' ' ')" "start eh end eh start exec end exec start en end en "
assert_eq "exec 결과 캐시 없음" "$(find "$HOME/.claude/.local-ci" -name "*$EXS*" | wc -l | tr -d ' ')" 0

echo "[ci-queue exec] 18) 차례를 쥔 실행 안의 exec 는 바로 돈다 — exec 안 · bin/ci 안 (#694)"
NS=$(make_repo ns)
printf '#!/bin/sh\nexec "%s" exec -- sh -c "exit 5"\n' "$SUT" > "$NS/bin/ci"
rc=0; CI_RUN_TIMEOUT=10 "$SUT" exec --root "$NS" -- bin/ci >/dev/null 2>&1 || rc=$?
assert_eq "exec 안의 exec" "$rc" 5
git -C "$NS" -c user.name=t -c user.email=t@t commit -q -am nested
rc=0; CI_RUN_TIMEOUT=10 "$SUT" run "$NS" "$(head_of "$NS")" >/dev/null 2>&1 || rc=$?
assert_eq "bin/ci 안의 exec(fail 판정이지 시간 초과 4 가 아니다)" "$rc" 1

echo "[ci-queue exec] 19) 중단(TERM·KILL)·시간 초과 — 차례가 풀리고 따로 그룹을 만든 손자(크롬 모양)까지 끝난다 (#694)"
# 자식 + 자기 프로세스 그룹으로 나간 손자. 초 값에 $$ 를 넣어 다른 박스 프로세스와 안 섞이게(LC_ALL=C — 한글 인자가 있으면 pgrep 이 오류로 빈 결과를 낸다)
STUCK="set -m; sleep 40.$$ & set +m; sleep 41.$$"
STUCK_RE="^sleep 4[01]\.$$\$"
for how in TERM KILL timeout; do
  limit=60; [ "$how" = timeout ] && limit=5
  # KILL 은 TERM 을 무시하는 자식으로 — 감시자가 유예(10초)를 다 쓰는 동안 차례가 새지 않는지 본다
  ign=""; [ "$how" = KILL ] && ign='trap "" TERM; '
  CI_RUN_TIMEOUT=$limit "$SUT" exec --root "$EX" -- bash -c "$ign$STUCK" >/dev/null 2>&1 & pex=$!
  wait_status "exec-$EXS" running
  i=0; while [ "$(LC_ALL=C pgrep -f "$STUCK_RE" | wc -l | tr -d ' ')" != 2 ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ $i -lt 100 ] && ok || bad "$how 준비 — 자식·손자 둘이 떠야 한다"
  want=4
  case "$how" in TERM) kill -TERM $pex; want=130 ;; KILL) kill -KILL $pex; want=137 ;; esac
  rc=0; wait $pex 2>/dev/null || rc=$?
  assert_eq "$how exit" "$rc" "$want"
  # 곧바로 건 다음 exec 가 차례를 얻었을 때 앞 자식은 이미 없어야 한다
  rc=0; CI_RUN_TIMEOUT=30 "$SUT" exec --root "$EX" -- bash -c "! LC_ALL=C pgrep -f '$STUCK_RE'" >/dev/null 2>&1 || rc=$?
  assert_eq "$how 뒤 다음 차례(앞 자식과 무겹침) · 큐 비움" "$rc $(ls -A "$QDIR" | wc -l | tr -d ' ')" "0 0"
  LC_ALL=C pkill -KILL -f "$STUCK_RE"
done

echo "ci-queue: $pass passed, $fail failed"
[ "$fail" = 0 ]
