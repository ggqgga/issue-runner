### 검증 사다리 — 실측이 필요할 때 어디까지 올라가나

루프(issue-runner · verify-runner · closeout · deploy-cycle)가 "라이브 검증이 필요하다"
는 이유로 **시도 없이 멈추는 것을 금지**하는 문서다. 실측 필요는 멈출 이유가 아니라 다음
할 일이다. 아래 칸을 ①→②→③ 순으로 올라가고, **시도한 칸과 실패 출력을 인용**해야만
④(사람)로 넘길 수 있다.

## 칸 표

| 칸 | 어느 박스에서 | 명령 | 판정 대상 | 실패 출력 인용법 |
|---|---|---|---|---|
| ①a dev — 빈 DB | 루프가 도는 박스(m2 `ggq-m2`)의 워크트리 또는 맥북 | `bin/rails test <파일>` · `bin/rails runner '<식>'`(픽스처·시드 수준 DB) | 서버 로직·분기·렌더 — 운영 데이터가 없어도 판정되는 것 | 명령 한 줄 + stdout/stderr **마지막 20줄** |
| ①b dev — m2 덤프(쓰기 가능) | **BoDAT 만** — m2(`ssh ggq-m2`) dev-branch: 체크아웃 `~/Projects/BODA/BoDAT-branch`, 주소 `http://192.168.0.11:3001`(BoDAT #8493 — 브랜치는 3001, 3000 dev-main 은 main 고정) | dev-branch 잠금 → `script/dev-checkout <브랜치> --owner <주체>` → `bin/rails runner`·`curl` 로 쓰기 왕복(화면 줄은 브라우저 — 3단계) → `--release`(서버 내림·DB 버림, 아래 상세) | 운영 데이터 위의 화면·필터·상태 전이 · 쓰기 경로 왕복 · `[dev]` 표식 줄. 워커 경로 줄(claim→outcome)도 — zdev 워커를 `script/dev-route` 로 슬롯에 보낸다(#693) | 명령 한 줄 + 마지막 20줄 · 잠겨 있었으면 `--status` 출력 그대로 |
| ② 워커 런타임(워커 PC 없이) | 루프 박스(m2) 또는 맥북 — 워커 PC 없이 | BoDAT 레포 `bin/dry-run <레시피|블록>`(claim 무관 · **`zdev_` 프로필만** — AdsPower 는 운영과 같은 계정이다) · AdsPower Local API 는 **미니 경유 릴레이 포트 50325** | 워커 런타임 스텝·블록 동작·AdsPower 호출 | 명령 한 줄 + `dry_run.log` 마지막 20줄(로그는 완주 시점에 일괄 flush) |
| ③-dev dev 워커(실장비, **배포 전**) | **BoDAT 만** — m2(또는 맥북)에서 `ssh bodat-mini 'ssh zdev_pc_<…> "<cmd>"'` **미니 경유** | `aging_recipes` 행을 `test_claim` 으로 dev 워커(`zdev_` 그룹)·`zdev_` 프로필에서 실행 — PR 은 **①b 슬롯 DB 에 무장 + `script/dev-route`**(verify-runner, #693), 머지 뒤 main 은 dev-main DB 에 dev-main 잠금 안에서(BoDAT dev 회차·사람) · 막히면 `bin/dry-run` 우회 | 실 워커 행동·실제 화면(배포 전 판정) | 명령 한 줄(중첩 형태 그대로) + 워커 콘솔/m2 dev `[aging]` claim 원장 마지막 20줄 |
| ③-prod 운영 TEST 워커(실장비, **배포 뒤 전용**) | m2(또는 맥북)에서 `ssh bodat-mini 'ssh test "<cmd>"'` **미니 경유** | prod DB 에 무장 · `test_claim`/`bin/dry-run` · 프로필 **#18** 기본 — **배포 전에는 쓰지 않는다**(BoDAT `Plans/dev-isolation.md` 결정 6) | 배포된 코드의 실 워커 행동·실제 화면 | 명령 한 줄(중첩 형태 그대로) + 워커 콘솔/서버 `[aging]` claim 원장 마지막 20줄 |
| ④ 사람 | — | 없음 | 그 주체가 오를 수 있는 칸(①②③)이 **전부** 실패해 남은 것만 | 위 세 칸의 인용을 모두 붙인 뒤 `needs-human` + `hold:ladder` |

## 칸별 상세

### ① dev 서버

서버 로직·화면·DB 상태처럼 워커 없이 판정 가능한 것은 전부 여기서 끝난다. 실장비가
필요하다고 적힌 항목도 절반은 여기서 재현된다 — 먼저 시도하라.

**①a 와 ①b 는 DB 가 다르다.** 루프 박스(m2)의 워크트리는 픽스처·시드 수준의 빈 DB 라
운영 데이터가 있어야 보이는 화면·상태 전이와 쓰기 왕복을 판정하지 못한다. 그런 항목은
"dev 에서 못 밟음"으로 넘기지 말고 ①b 로 간다 — BoDAT 은 운영 DB 덤프를 띄운 dev 서버가 m2
에 있고, 거기서는 **쓰기까지** 테스트한 뒤 그 DB 사본을 버려 지운다(BoDAT `Plans/dev-isolation.md`
E장·결정 12). 다른 레포에는 ①b 가 없다.

**①b 에 올라오는 루프 주체는 verify-runner 하나다**(PR 브랜치. 머지된 `main` 은 BoDAT dev 회차가, 루프 밖에서는 BoDAT
풀사이클·e2e-test·사람이 쓴다). 구현 워커(issue-runner 가 디스패치)는 ①a 에서 멈추고 나머지 실측 줄을 PR test plan 에
`[ ] [dev]` 로 열린 채 둔다 — 워커는 동시에 여러 개가 돌아 m2 잠금 하나를 두고 다투고, 직렬로 도는 verify-runner 가 같은
줄을 PR head 로 밟는다(사용자 결정 2026-10-27 · 2026-11-08, `references/loop-conventions.md` §9). closeout 4단계는 사다리를
오르지 않고 분류만 한다. 그 줄은 사다리 실패가 아니므로 `BLOCKED:`·`hold:ladder` 근거가 아니다.

**①b 절차 (BoDAT — 루프 박스 m2 에서는 로컬, 맥북에서는 `ssh ggq-m2`).** m2 의 ruby 는 mise 라 원격 명령 앞에
`export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:/opt/homebrew/bin:$PATH"; cd ~/Projects/BODA/BoDAT &&`
를 붙인다. `dev-checkout` 은 dev-main 체크아웃(`~/Projects/BODA/BoDAT`, main)의 것을 부르고, 그 스크립트가
**dev-branch**(`~/Projects/BODA/BoDAT-branch`, 포트 3001)를 띄우고 내린다(BoDAT #8493 — 플랜 `Plans/dev-server-split.md`).
브랜치 전환이 dev-main(3000)을 건드리지 않으므로, dev 회차·main 추종과 잠금을 다투지 않는다.

**슬롯(BoDAT #8530·#8534)** — dev-branch 는 슬롯 1~3 이다(슬롯 N = 포트 `300N` · 체크아웃 `~/Projects/BODA/BoDAT-branch-N` ·
그 체크아웃의 잠금, 슬롯 1 만 체크아웃 이름이 `BoDAT-branch`). 아래 절차의 `3001`·`BoDAT-branch` 는 슬롯 1 의 값이다.
대기열(`script/dev-queue`)로 잡았으면 **성공 출력 첫 줄 `slot: <N>` 이 내 슬롯**이다 — 그때는 이 칸의 모든 자리를 N 으로 바꾼다:
주소 `:300N`(전환 마지막 줄 `dev-branch :300N = <브랜치> <SHA 8자>`) · `/up` SHA 대조 `127.0.0.1:300N` · runner 는 `BoDAT-branch-N` 에서 ·
풀기 `--release --owner <주체> --token <토큰> --slot N`(마지막 줄 `dev-branch :300N = 내림`) · 꼬리표 `script/dev-verdict-mark --server branch --pr <M> --slot N …`.
대기열 없이 직접 잡으면(`--slot` 없이) 슬롯 1 이다. 슬롯을 섞으면 남의 서버를 검증하고 자기 슬롯은 60분 만료까지 잠긴다.

1. **잠금 확인** — `script/dev-checkout --status` 의 출력이 정확히 `잠금 없음` 이거나 `dev-branch: (없음)` 줄을 담아야 한다
   (dev-main 잠금은 ①b 를 막지 않는다 — 출력은 잠금이 하나라도 있으면 `dev-main: …`·`dev-branch: …` 두 줄이다).
   ⚠️ 이 명령은 **잠겨 있어도 exit 0** 이다 — `&&` 로 다음 명령을 잇지 말고 출력을 비교하라
   (2026-10-27 실측: `&&` 로 이어 남의 잠금 밑에서 dev DB 를 썼다). 잠겨 있으면 남의 잠금을 풀지
   않는다 — `--status` 출력을 인용하고 그 PR 은 **머지 대기**로 둔다(BoDAT #7489 — 그린라이트·머지 금지, PR 에
   `wait:dev-lock` 라벨 + BoDAT-ops 의 `script/dev-queue` 로 줄 서기 — 떠나면 대기표가 스스로 사라진다(BoDAT #7565). verify-runner 2-b · BoDAT full-cycle 4절). **잠금 시각 + 이 주체의 상한(15분 · verify-runner 가 워커 경로 줄을 밟으면 45분)이
   07:05~08:00 에 걸리면 잡지 않는다**(m2 deploy-cycle ② 가 07:25 에 덤프한다 — 07:00 에 잡아 15분을 쓰면 그
   회차를 막는다).
   **오래된 잠금** — dev-branch 잠금은 **60분**이 넘으면 BoDAT `script/dev-lock-watch`(15분 틱)가 서버를 내리고 풀며 보유자에게
   알린다(BoDAT #8493 — `Plans/dev-queue.md` 결정 4 를 dev-branch 에 한해 바꿈). 그러니 남의 잠금을 손으로 풀지 않는다.
   그래도 같은 보유자가 **2시간 넘게** 쥐고 있으면 감시기가 멈춘 것이다 — 그 틱 Report 에
   `BLOCKED: m2 dev 잠금 장기 보유 <보유자> <시각>` 한 줄을 올린다.
   **이 칸의 상한은 60분 안이다** — 만료되면 서버가 내려가고 DB 가 버려진다. 더 필요하면 풀고 대기열에 다시 선다.
2. **띄우기** — `script/dev-checkout <브랜치> --owner <주체>`(주체 = `verify-runner`·`full-cycle`·`e2e-test`
   등 — 구현 워커·closeout 은 ①b 에 오지 않는다). 브랜치는 **origin 에 push 돼 있어야** 한다(`origin/<브랜치>` 를 체크아웃한다).
   이 명령이 dev-main DB 복사 → bundle·migrate → 3001 기동 → `/up` 200 + 응답 헤더 `X-Bodat-Sha` = 전환한 SHA 확인까지 한다
   (머지 뒤 `main` 확인은 ①b 가 아니라 dev-main 몫이다 — BoDAT dev 회차). 출력의 `잠금 토큰: <토큰>` 을 4단계까지
   들고 간다(BoDAT #6772 — 같은 이름의 다른 실행과 이 실행을 가른다. `--status` 에는 안 보인다).
   **exit 0 이고 마지막 줄이 `dev-branch :3001 = <브랜치> <SHA 8자>` 일 때만 3단계로 간다.** 비0 이면 밟지 않는다:
   exit 2(그 사이 누가 잠금)는 1단계 "잠겨 있으면" 과 같게 인용하고 넘긴다. 전환 뒤 실패(`전환 뒤 실패 — 잠금을
   유지합니다`)는 잠금이 **내 이름으로 남은** 상태다 — 실패 메시지가 보여 주는 복구 명령(`--release --owner <주체>
   --token <토큰>`)으로 한 번 복구를 시도하고, 그것도
   실패하면 Report 에 `BLOCKED: m2 dev 전환 실패 — 잠금 <주체> 유지` 를 올린다(잠금을 쥔 채 두는 것이 남의 쓰기를
   막는 안전한 쪽이다).
3. **밟기** — 서버 값·쓰기는 **dev-branch 체크아웃에서** `cd ~/Projects/BODA/BoDAT-branch && bin/rails runner …`(자기 DB 사본을 쓴다),
   화면·요청은 `curl http://192.168.0.11:3001/…`(m2 LAN — m2 안에서는 `127.0.0.1:3001` 도 같다. 맥북 브라우저는 테일넷
   `http://ggq-m2.tailb5b30c.ts.net:3001` — 화면 상단 띠 "dev-branch · <브랜치> · <SHA>" 로 3000 과 구별한다).
   **판정을 적기 전에 SHA 를 대조한다** — `curl -sI http://127.0.0.1:3001/up` 의 `X-Bodat-Sha` 가 PR head SHA 와 같아야 그 결과를
   쓴다. 다르거나 헤더가 없으면 엉뚱한 서버(3000 dev-main·옛 프로세스)를 본 것이니 밟은 결과를 버리고 `[ ]` 로 둔다. 근거 줄에 그 SHA 를 적는다.
   **화면 줄(클릭·서랍·눈확인처럼 렌더링과 JS 동작이 증거인 줄)은 `curl` 로 닫지 않고 브라우저로 밟는다**(BoDAT #8512 — `curl` 쓰기 왕복만
   하고 서랍 클릭 줄을 `{판정 건님}` 으로 넘겼는데, 머지 뒤 헤드리스로 밟으니 통과였다). 순서는 BoDAT `e2e-test` 와 같다:
   ① `playwright-cli`(헤드리스 Chromium — m2 PATH 에 있다) `-s=v<PR 번호> open http://127.0.0.1:300N/…` → `snapshot`·`click <ref>`·`eval`·`screenshot`
   — 쓰기는 화면에서 하고 DB 반영은 `bin/rails runner` 로 대조, 끝나면 `close`(세션 이름은 반드시 `v<PR 번호>` — `-s` 없이 열면
   `default` 세션이 남아 누가 열었는지 모른다. 닫기는 4단계 풀기에서도 한 번 더 확인한다) ② CDP 로 평가 못 하는 것(OS 대화상자·파일 선택창·브라우저 자체 UI)은
   agent-desktop MCP. 근거 줄에 누른 요소·요청 상태코드·DB 값을 적고, 통과시킨 화면은 1~2장(판정한 화면 · 저장했으면 다시 연 화면) 찍어
   그 체크아웃의 `script/evidence-shot <PR 번호> <png…> --line "<줄 요지>"`(BoDAT #8650)로 올린 뒤 stdout 마크다운(이미지 + 원본 링크)을 근거 끝에 붙인다 —
   evidence 브랜치에 커밋되고 PR 에 댓글이 달린다. 업로드 실패는 판정을 바꾸지 않는다(근거에 `스크린샷 업로드 실패` 만). 두 층 모두 도구가 서지 않았으면(설치·권한 오류) 그 줄은
   `[ ]`·꼬리표 없이 두고 머지하지 않는다 — 다음 검증 틱이 같은 순서로 다시 밟는다(#693) — `{판정 건님}` 으로 넘기지 않는다.
   **워커 경로 줄(claim → 브라우저 → result)도 여기서 밟는다**(#693) — 슬롯 DB 에 무장하고 BoDAT `script/dev-route add` 로 zdev 워커를
   그 슬롯에 한 회차 보낸다(명령·근거·워커 프로그램을 고친 PR 의 `--code` 는 verify-runner SKILL 2-b). 쓰기는 왕복(쓰기 → DB·화면 반영 → 되돌리기 또는 다음 상태)까지. AdsPower 쓰기는
   `zdev_` 그룹 안에서만 나간다(dev 서버 가드가 밖을 거부한다). **Instagram·Threads 공개 쓰기는
   ①b 에서도 하지 않는다**(③ 의 공개 쓰기 규칙 그대로). `.env`·토큰·덤프 데이터를 코멘트·로그에
   옮기지 않는다.
4. **풀기** — 먼저 3단계에서 연 브라우저를 닫는다: `playwright-cli -s=v<PR 번호> close`(열지 않았으면 아무 일도 없다 — 생략하지 않는다.
   닫지 않은 헤드리스 크롬은 데몬이 launchd 아래로 떨어져 며칠씩 남는다 — 12-11 맥북에서 4개·약 2GB, 스왑이 차 E2E 가 메모리 부족으로 죽었다).
   그다음 `script/dev-checkout --release --owner <주체> --token <2단계 토큰>`. 3001 서버를 내리고 dev-branch DB 를
   **통째로 버린 뒤** 잠금을 푼다 — 다음 전환이 dev-main DB 를 새로 복사하므로 재덤프가 필요 없다(BoDAT #8493. 옛
   `--release --resync` 의 `--resync` 는 받기만 하고 무시한다). dev-main(3000)은 그동안 그대로다.
   **exit 0 이고 마지막 줄이 `dev-branch :3001 = 내림` 일 때만 끝난 것이다.** ①b 를 밟았으면 **읽기만 했어도 생략하지 않는다** —
   잠금을 쥔 채 떠나면 60분 뒤 감시기가 만료로 풀 때까지 다른 ①b 가 모두 기다린다.
   **비0 이면 PR 코멘트로 끝내지 않는다** — 그 틱 Report 에
   `BLOCKED: m2 dev-branch 내리기 실패 — <출력 마지막 줄> rc=<n> · 잠금 <주체> 유지 · 서버 <켜짐|꺼짐>` 한 줄을 올린다(서버
   상태는 `curl -fsS http://127.0.0.1:3001/up` 로 잰다). 출력이 보여 주는 복구 명령으로 한 번 더 시도하고, 그래도 실패하면
   잠금을 쥔 채 두고 보고한다(만료 감시기가 60분 뒤 다시 내린다).
5. **기록** — 근거 줄 앞에 수단 `[m2 dev]` 를 적는다. m2 에서 본 것을 프로덕션 관측으로 바꿔 적지
   않는다.

한 틱에 잠금은 **한 번**만 잡고, 그 안에서 여러 항목을 밟은 뒤 마지막에 한 번 푼다.

**화면을 프로덕션에서 봐야 할 때 — 주소를 먼저 의심하라.** 크롬이
`ERR_ADDRESS_UNREACHABLE` 인데 같은 호스트를 `curl` 은 200 으로 받으면, 서버가 죽은 게
아니라 **그 주소만 크롬에서 안 열리는 것**이다(2026-09-10 BoDAT 개발 맥북의 Chrome 실측 —
다른 박스에서 같은 결과라는 보장은 없다: 미니의 LAN 주소
`192.168.0.91:3000`·mDNS 이름 `bodat.local:3000` 은 크롬에서만 막히고, 같은 박스의
Tailscale 주소 `100.65.53.51:3000` 과 루프백은 정상. 같은 크롬이 공유기 `192.168.0.1` 은
연다 — LAN 차단도, DNS 도, macOS 로컬 네트워크 권한도 아니다).

그러니 "브라우저로 프로덕션을 못 봤다"를 **칸 실패로 적지 마라.** 순서는 ① 그 레포의
원격 접근용 주소(BoDAT 은 테일넷 IP) ② SSH 터널. 루프백은 이 차단과 무관하다.

⚠️ **터널은 성공을 확인하고 써라 — 안 그러면 남의 서버를 프로덕션으로 판정한다.**
고정 포트를 쓰면 이미 그 포트를 물고 있는 dev 서버·다른 터널이 응답해 버리고, 검증은
그걸 통과로 적는다(거짓 초록). 그래서
**포트를 매번 새로 뽑고**, `ExitOnForwardFailure=yes` 로 포워딩 실패 시 ssh 가 죽게 하고,
열자마자 한 번 찔러 확인한다:

**로컬 포트 충돌과 원격 도달 불가는 다른 것이다 — 가르는 축은 "몇 번 실패했나" 가 아니라
"어느 쪽 문제인가" 다.** 뽑은 포트를 이미 누가 물고 있으면(바인드 충돌)
`ExitOnForwardFailure=yes` 덕에 ssh 가 죽는데, 이건 **로컬 문제**다 — 바인드 실패면
**다른 포트로 재시도**하고, 5회 전부 바인드 충돌이면 전용 문자열로 갈라 보고한다(아래
`tunnel port exhausted` — **로컬 문제, 도달 불가 아님**). 반대로 ssh 가 **비-바인드
사유**(호스트 다운·인증 실패·DNS·라우팅)로 실패하면 그건 **원격/경로 문제**이므로 재시도해도
의미가 없다 — 곧장 `tunnel unreachable` 로 보고한다(새 문자열을 만들지 않는다. 바인드는 됐는데
프로브가 무응답·10초 초과인 경우와 같은 문자열로 합류시킨다 — 둘 다 원격 쪽 문제라서다).
정리는 `pkill` 이 아니라 **이 호출이 만든 control socket** 으로만 한다(같은 포트를 쓰는
남의 터널을 끊지 않게).

**control socket 경로는 변수 전달에 기대지 않는다 — 출력에 찍힌 경로를 그대로 옮겨 적는다.**
터널을 여는 스니펫과 "스모크가 끝난 뒤 정리" 스니펫은 **서로 다른 Bash 호출**이라 셸
변수(`CTL`)가 둘 사이에 살아남지 않는다. 그래서 성공 줄이
`tunnel ok on <포트>, control socket <경로>` 로 **경로 자체를 찍고**, 정리 스니펫은 그 줄에
찍힌 경로를 **문자 그대로** 옮겨 적는다(포트에서 역산하지 않는다).

⚠️ **경로에는 이 시도만의 난수를 섞는다 — `/tmp/smoke-tun-<포트>-<난수>.sock`
(`/dev/urandom` 8바이트 = 16자리 hex).** 포트만으로 경로를 정하면(`/tmp/smoke-tun-<포트>.sock`) 그 경로는 **예측 가능**해서
이 호출의 것이라는 보장이 없다: 앞 회차가 정리 전에 죽어 소켓 파일만 남았거나, 동시에 도는
다른 호출이 같은 포트를 뽑아 그 경로에 master 를 만들어 둘 수 있다. 그러면 OpenSSH 는
`ControlSocket ... already exists, disabling multiplexing` 을 찍고 **비-multiplex 로 포워딩만
성공**시키는데, 이걸 그대로 `PORT=$P; CTL=$C` 로 받으면 정리 단계의 `-O exit` 이 **남의
살아있는 master 를 끊고**, 정작 이번에 연 터널은 CTL 을 못 들고 있어 누수된다(#170).

**`-O check` 로 이걸 막으려 하지 마라 — `-O check` 는 소유를 증명하지 않는다.** 그건 "그
경로에 master 가 살아 있다"만 말하고 *누가 만들었는지는 말하지 않는다.* 사전 검사와
`ssh -M` 사이에 다른 호출이 같은 경로에 master 를 만들면, 이번 `ssh` 는 비-multiplex 로
폴백해 성공하고 그 `-O check` 는 **남의 master 에 붙어 성공**한다 — 막으려던 사고가 그대로
난다. 그래서 소유권은 검사가 아니라 **경로**로 세운다. 난수를 섞은 경로는 다른 호출이
예측해서 선점할 수 없고(맞히려면 64비트 난수를 맞혀야 한다), 덤으로 두 가지가 함께
사라진다:

- 우리 것이 아닌 경로는 **아예 건드리지 않는다** — 남의 `/tmp` 소켓을 "죽은 우리 잔재"로
  단정해 `rm -f` 할 일이 없다(`-O check` 실패는 살아있는 master 가 응답을 못 한 경우나
  같은 계정의 **다른** 소켓이 그 예측 가능한 경로에 있는 경우에도 난다).
- 경로가 신선하니 `disabling multiplexing` 폴백 자체가 일어나지 않는다.

**`$$`(셸 PID)로는 부족하다 — 측정으로 확인했다.** bash 의 `$$` 는 서브셸·파이프라인·
백그라운드 서브셸에서 전부 **부모 셸의 PID** 로 남는다(bash 3.2 실측:
`parent=72353 subshell=72353 pipeline=72353 bg-subshell=72353`). 한 셸이 이 스니펫을 두
갈래로 동시에 돌리면 두 호출의 경로가 **같아지고**, 같은 포트를 뽑는 순간(추첨 폭이 1000
이므로 드물지 않다) 바로 위의 사고가 그대로 난다 — 실제로 스텁 `ssh` 로 재현했다. `$RANDOM`
도 15비트(0–32767)에 서브셸 재시드 동작이 구현별이라 기대지 않는다. 그래서 매 시도마다
`/dev/urandom` 에서 8바이트를 읽어 쓴다(같은 셸의 네 문맥에서 전부 다른 값이 나온다).

**보장하는 것과 못 하는 것을 정확히.** 난수 경로가 보장하는 것은 *경로가 겹쳐 남의 master
를 `CTL` 로 채택하는 일이 없다*는 것까지다. 보장하지 못하는 것 — 바인드 직후 master 가
즉사하면 `-O check` 도 `-O exit` 도 붙을 곳이 없어 `ssh -f` 가 이미 띄운 포워더를 **끄지
못한다**(`pkill` 은 금지). 그 갈래에서 이 레시피가 하는 일은 **끄지 못했다는 사실을 출력에
남기는 것**뿐이다(아래 「범위 밖으로 남겨두는 것」).

**바인드 직후의 `-O check` 는 남긴다 — 다만 소유권 검사가 아니라 정상성 검사다.** 고유
경로인데 master 가 안 잡히면 남의 master 가 아니라 "우리 쪽이 뭔가 잘못됐다"는 뜻이다. 그
시도를 성공으로 치지 않되(그 소켓을 `CTL` 로 들고 가지 않는다) — `ssh -f` 가 **이미
백그라운드에 띄웠을 수 있는** 포워더를 그냥 버리지 말고 `ssh -S "$C" -O exit` 으로
**best-effort 정리**한 뒤 다음 포트로 넘어간다. 그 정리까지 실패하면 사실을 **출력에
남긴다**(`|| true` 로 삼키지 않는다 — 그 포트에 포워더가 남았을 수 있다는 유일한 단서다).
5회 다 이 갈래여도 로컬 문제이므로 바인드 충돌과 같은 `tunnel port exhausted` 로 합류한다 —
아래 세 갈래 분류는 바뀌지 않는다.

```bash
ERR=$(mktemp); PORT=""; CTL=""; ALL_BIND=1
for _try in 1 2 3 4 5; do
  P=$(( 39000 + RANDOM % 1000 ))
  U=$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')   # 이 시도만의 난수(16자리 hex)
  if [ -z "$U" ]; then
    # 난수를 못 얻으면 예측 가능한 경로로 내려가지 않는다 — 그게 이 레시피가 없애려는 결함이다.
    echo "고유 토큰 생성 실패(/dev/urandom) — 예측 가능한 경로로 진행하지 않는다"
    continue                          # 로컬 문제 → 5회 소진 시 tunnel port exhausted 로 합류
  fi
  C="/tmp/smoke-tun-$P-$U.sock"       # 포트 + 이 시도만의 난수 = 남이 예측·선점할 수 없는 경로
  if [ -e "$C" ]; then
    # 난수 경로라 사실상 안 나오는 갈래(같은 포트 + 같은 16자리 난수가 겹쳐야 한다).
    # 나더라도 우리가 만든 것이라는 보장은 없으니 지우지 말고 다시 뽑는다.
    continue
  fi
  if ssh -f -N -M -S "$C" -o ExitOnForwardFailure=yes \
       -L "127.0.0.1:$P:127.0.0.1:<원격포트>" <호스트별칭> 2>"$ERR"; then
    # 경로가 이 시도만의 난수라 여기 잡히는 master 가 남의 것일 일은 사실상 없다. 그래도 살아
    # 있는지는 확인한다 — 난수 경로에서 -O check 실패는 "남의 master" 가 아니라 "우리 쪽 이상".
    if ssh -S "$C" -O check <호스트별칭> >/dev/null 2>&1; then
      PORT=$P; CTL=$C; break          # 정상 — 이 호출이 만든 살아있는 master
    fi
    # ssh -f 가 이미 백그라운드로 포워더를 띄웠을 수 있다 — 버리지 말고 best-effort 로 끈다.
    # 그것마저 실패하면 삼키지 말고 사유를 남긴다(포트가 남았다는 유일한 단서).
    ssh -S "$C" -O exit <호스트별칭> >/dev/null 2>&1 \
      || echo "control socket 정리 실패(포트 $P 포워더가 남았을 수 있다): $C"
    continue                          # 이 시도는 성공으로 치지 않는다 — 다음 포트로
  fi
  # ExitOnForwardFailure=yes 가 바인드 실패 시 내는 stderr 는 "bind: Address already in
  # use" 류 — 이 grep 에 걸린다. 걸리지 않는(=비-바인드) 실패 예: "Could not resolve
  # hostname"(DNS) · "Connection refused"/"No route to host"(호스트 다운·라우팅) ·
  # "Permission denied"(인증 실패). 그런 실패는 포트를 바꿔 재시도해도 소용없으므로 즉시 break.
  grep -qi 'bind\|address already in use' "$ERR" || { ALL_BIND=0; break; }   # 원격/경로 문제
done
if [ -z "$PORT" ] && [ "$ALL_BIND" = 1 ]; then
  echo "tunnel port exhausted"        # 5회 전부 바인드 충돌(또는 master 미확인·토큰 실패) — 로컬 문제, 도달 불가 아님
elif [ -z "$PORT" ]; then
  echo "tunnel unreachable"           # 비-바인드 ssh 실패(호스트 다운·인증·DNS·라우팅) — 원격/경로 문제
elif curl -fsS --connect-timeout 3 --max-time 10 \
     "http://127.0.0.1:$PORT/up" -o /dev/null; then
  echo "tunnel ok on $PORT, control socket $CTL"   # ← 스모크 URL 은 http://127.0.0.1:$PORT
else
  echo "tunnel unreachable"           # 바인드는 됐지만 원격 무응답 · 응답 지연(10초 초과)
  ssh -S "$CTL" -O exit <호스트별칭> 2>/dev/null || echo "control socket 정리 실패: $CTL"
fi
rm -f "$ERR"
```

위 루프의 `-O check` 는 **이 호출이 만든 master 가 살아 있는지**만 판정한다 — 소켓이
아예 없는 것(정상 진행) 과 check 실패(우리 쪽 이상 → best-effort `-O exit` 후 다음 포트)
는 서로 다른 의미이므로 종료코드를 뭉뚱그려 `|| true` 로 삼키지 않는다. 소유권은 이 검사가
아니라 경로의 난수가 세운다.

**범위 밖으로 남겨두는 것 — `-O check` 도 `-O exit` 도 실패했을 때 이미 뜬 포워딩 프로세스
자체.** 난수 경로에서는 남의 master 를 물 일이 사실상 없으니 이 갈래에 오는 건 우리 쪽 이상(예:
master 가 즉사)뿐이다. 이때 `ssh -f` 가 이미 백그라운드로 띄운 포워더는 control socket 이
없어 `-O exit` 으로 못 끄고 `pkill` 은 금지(위 참고)라 끌 방법이 없다 — 그래서 **끄지 못한
사실을 출력에 남기는 것**까지가 계약이다(빈도가 극히 낮고 영향은 로컬 포트 하나 점유).
PID 추적으로 그 잔여 프로세스까지 끄는 건 범위 밖으로 남긴다.

**`tunnel ok` 면 터널을 열어 둔 채 크롬 스모크를 끝까지 밟는다** — 프로브 직후에 끊으면
정작 확인하려던 화면을 못 본다(확인한 건 `/up` 뿐). `CTL` 은 그 시도만의 난수가 박힌
경로라, 정리 시점의 `-O exit` 이 남의 master 에 닿으려면 다른 호출이 그 16자리 난수를
맞혀야 한다 — 그만큼 낮은 위험이지 "없다"가 아니다. 스모크가 오래 걸려 그 사이 master 가
죽었을 수도 있으므로(정상 종료·크래시 불문) 아래 `-S` 존재 확인은 그대로 남겨 둔다.
정리는 스모크가 끝난 뒤,
**통과·실패·중단 어느 경로에서든** 한 번 — 위 출력에 찍힌 **경로를 문자 그대로** 옮겨
적는다(포트에서 역산하지 않는다. 경로의 난수는 **재생성할 수 없다** — 출력에 찍힌 문자열이
유일한 출처다):

```bash
CTL="<터널 스니펫 출력의 control socket 경로>"   # 예: "tunnel ok on 39441, control socket /tmp/smoke-tun-39441-9f3c1a7b2d5e4068.sock" → /tmp/smoke-tun-39441-9f3c1a7b2d5e4068.sock
if [ -S "$CTL" ]; then
  ssh -S "$CTL" -O exit <호스트별칭> 2>/dev/null || echo "control socket 정리 실패: $CTL"
else
  echo "control socket 없음(경로 불일치 또는 이미 정리됨): $CTL"   # 조용히 넘어가지 않는다
fi
```

`tunnel unreachable` 이 찍혔을 때만 도달 불가다 — 5회 전부 바인드 충돌은 위 루프가 이미 걸러
`tunnel port exhausted` 로 따로 갈렸고(로컬 문제로 분류, skip 사유일 뿐 도달 불가 판정에 넣지
않는다), 그 외의 실패 경로 둘 — ① ssh 가 비-바인드 사유로 실패 ② 바인드는 됐지만 원격
무응답·지연(`--max-time` 이 10초에서 끊음, 검증이 매달리지 않게) — 은 둘 다 원격/경로
쪽 문제이므로 같은 문자열로 합류한다.
정리는 control socket(`-O exit`)으로만 한다 — 포트 문자열로 넓게 `pkill` 하면 같은 포트를
쓰던 남의 터널까지 끊는다. 소켓을 못 찾으면(`-S` 실패) `|| true` 로 삼키지 말고 그 사실을
적는다. `<호스트별칭>`·`<원격포트>` 는 그 레포의 배포 절차 문서에서 찾는다(BoDAT =
`bodat-mini`(사무실 LAN)·`bodat-remote`(외부) · 3000). **통로를 못 찾으면 지어내지 말고**
`터널 통로 미상(<레포>)` 으로 적는다.

배경·실측 표(그 맥북의 Chrome 기준)는 BoDAT `hotfix` 5절(옛 `deploy-bodat`).

### ② 워커 런타임 — 실장비 없이

`bin/dry-run` 은 claim 과 무관하게 레시피/블록을 직접 실행한다. 서버의 claim 게이트·
인플라이트 상태를 타지 않으므로 워커 큐가 막혀 있어도 돈다. AdsPower Local API 호출이
필요하면 미니 경유 릴레이(포트 50325)로 닿는다.

한계: dev 에서는 "AdsPower 에 실제로 도달했는가" 를 판정할 수 없다. 도달 자체가 판정
대상이면 ③ 으로 올라간다.

### ③ 실장비 워커 — ③-dev(배포 전) · ③-prod(배포 뒤)

- **칸 ③ 은 둘이다.** 배포 **전**에는 ③-dev — BoDAT dev 워커 7대(`zdev_pc_*`, `zdev_` 그룹 — m2 dev-main(3000)을 폴링한다.
  PR 브랜치 슬롯(300N)에는 `script/dev-route` 로 한 회차씩 보낸다 — BoDAT #8531 · #693).
  배포 **뒤**에는 ③-prod — 운영 TEST 워커(호스트명 `DESKTOP-O3BOREC`, 프로필 #18). **운영 TEST 워커는 배포 전에 쓰지
  않는다**(BoDAT `Plans/dev-isolation.md` 결정 6) — PR 브랜치·머지 전 코드를 운영 워커에 태우지 않는다.
- **루프 세션은 m2(`ggq-m2`)에서 돈다**(2026-11-07 미니에서 옮겨 옴). m2 에는 `test` 호스트 별칭도 `~/bin/wexec` 도
  없다 — 모든 워커(운영·dev)는 미니를 경유한다: `ssh bodat-mini 'ssh <별칭> "<cmd>"'`(③-dev 는 `zdev_pc_<…>`, ③-prod 는
  `test`). 맥북 세션도 같은 중첩이다. 한글이 섞이거나 인용이 세 겹이 되는 PowerShell 은 미니에 있는 헬퍼 `~/bin/wexec` 를
  그 중첩 안에서 부른다(셸 인용 깨짐을 피한다).
- **워커는 Windows 이고 SSH 로 들어간 콘솔은 세션 0 이라 창을 못 본다.** 화면 판정이
  필요하면 워커 데스크톱 캡처를 쓴다 — `BoDAT-Worker` 작업의 principal 을 복제한
  `schtasks /xml` 작업으로 콘솔 세션에서 실행해야 창이 보인다.
- 레시피 테스트런: `aging_recipes` 행을 `test_claim` 으로 지정 워커/프로필에서 돌린다.
  ③-dev 는 `zdev_` 프로필, ③-prod 는 프로필 **#18** 이 기본이다 — **#20 은 맥 드라이런 에이전트 몫이라 워커에서 열면
  AdsPower 계정이 잠긴다.**
- **③-dev 의 무장은 워커가 회차를 도는 서버의 DB 에 한다** — PR 은 ①b 잠금으로 잡은 슬롯 DB(verify-runner), main 은 dev-main 잠금(BoDAT
  `script/dev-main lock`) 안의 dev-main DB. 구현 워커는 이 칸을 쓰지 않는다. ③-prod 는 prod DB 에
  무장한다.
- `test_claim` 의 게이트는 **대상 집합만** 센다(옛 전역 인플라이트 라이브락 #2640 은 고쳐졌다 —
  프로필 지정이면 그 프로필이 진행 중일 때만 안 열린다). 그래도 안 걸리면 그것으로 칸 ③ 이 실패한
  게 아니다 — **`bin/dry-run` 으로 우회**해 같은 워커에서 다시 시도한다.
- **무장 칸은 레시피 번호 `test_recipe_id` 다.** 옛 이름 칸 `test_behavior` 는 `ChannelConfig.sanitize`
  가 조용히 버려, 넣으면 이전에 남은 레시피가 돈다(2026-10-27 실측). 무장 뒤 그 칸을 다시 읽어 확인한다.
- **무장했으면 복원은 필수다.** 테스트를 위해 켠 스위치(test_mode·레시피 배정·작전
  무장)는 판정이 끝나는 즉시 원상 복구한다.
- **공개 쓰기(댓글·팔로우)는 우리 계정에만.** 도달 대상·고객 게시물에 검증 흔적을
  남기지 마라.

### ④ 사람

그 주체가 오를 수 있는 칸을 전부 시도해 전부 실패했을 때만 도달한다.

### dev 에 없어서 못 밟은 줄 — 먼저 만들어 보고, 그래도 못 밟으면 배포 뒤로

배포 전 주체(verify-runner·BoDAT dev 회차·풀사이클)가 dev 에 **없어서**(dev 워커에 그 앱이 없다 · `zdev_` 에 그 상태의
프로필이 없다 등) 못 밟은 줄은 아래 두 거르기를 거친 뒤에도 못 밟을 때만 **배포 뒤로 넘긴다**(BoDAT 결정 30, #8692 — 배포 전 건님
질문 은퇴. 옛 결정 16·17 의 `{판정 dev시험조건필요}` 꼬리표를 대신한다): 판정 꼬리표 없이 `[dev]` 를 배포 뒤 표식(`[기계]`·`[칸 ③-prod]`·
`[건님]`)으로 바꾸고 줄 끝에 `(dev 불가: <dev 에 없는 것>)` 을 적는다. 이슈·질문 코멘트는 만들지 않는다 — BoDAT deploy-cycle ⑤ 가
배포 뒤 테스트 이슈로 옮긴다. 옛 꼬리표 `{판정 dev시험조건필요}`(옛 이름 `dev미비` · 옛 꼴 `(dev 미비 #N)`·`dev미비 #N`)는 새로 쓰지 않는다 —
BoDAT 관문이 읽기만 하고 승격을 막는다. 이것은 사다리 실패가 아니다 — `hold:ladder` 사유가 아니다. 잠김·시간 상한·일시 사유처럼
dev 가 **있는데** 못 밟은 것은 여기가 아니다(그 PR 을 `wait:dev-lock` 으로 두고 다음 틱에 다시 밟는다 — BoDAT #7489).

넘기기 전에 두 경우를 먼저 거른다(BoDAT `e2e-test` SKILL.md · verify-runner SKILL.md 2-b 와 같은 절차 — 근거 사례 BoDAT #8496):

- **조건은 직접 만든다**(BoDAT 결정 19): 기능 경로(화면·서비스)가 없어도 스키마가 있으면 dev DB 에 시험 행을 직접 만들어 밟는다.
  배포 뒤로는 그래도 못 밟을 때만 넘긴다.
- **짝 PR 미머지는 배포 뒤로 넘기지 않는다**(BoDAT 결정 22): 막힌 이유가 아직 main 에 없는 다른 PR(짝 PR)의 코드면 그 줄을 짝 PR 의
  `## Test plan` 으로 옮기고 원래 줄은 `[x] … → PR #<짝> (짝 PR 미머지 — 결정 22)` 로 닫는다. 짝 PR 이 머지 없이 닫혔으면 배포 뒤로.

## 규칙 — 미루는 방법

- **미루려면 시도한 칸과 실패 출력을 인용한다.** 인용은 명령 한 줄과 그 출력의 마지막
  20줄이다. "실장비가 필요하다"·"배포 후 확인" 같은 서술은 인용이 아니다.
- **`needs:hardware` 라벨만으로는 미룰 수 없다.** 그 라벨은 "실장비가 관련된다" 는
  분류일 뿐 시도 면제가 아니다.
- 사다리 끝까지 실패했을 때만 `needs-human` + `hold:ladder` 로 남긴다:
  `$SCRIPTS/transition.sh <전이> <repo> <issue|-> <pr> --reason ladder`.
  `--reason ladder` 는 **칸을 실제로 올라가 인용을 남긴 경우에만** 쓴다. conflict 도
  아니고 인용도 없으면 그건 `policy` 다.
- 칸 ①②③(③-dev·③-prod) 중 어디서든 판정이 서면 사다리는 거기서 끝난다. 위 칸을 "혹시 몰라" 더
  올라가지 마라.

## 스킬이 없어도 명령은 그대로

`worker-ssh` · `worker-recipe-test` 스킬은 개인 디렉터리(`~/.claude/skills/`, 레포 밖)에
있어 **m2 의 루프 세션엔 없을 수 있다**(복사 설치 — README 설치 절 참조). 스킬이
없어도 이 문서의 명령은 그대로 친다 — 통로는 미니 경유 `ssh bodat-mini 'ssh <별칭> …'` 이지 스킬이 아니다.
