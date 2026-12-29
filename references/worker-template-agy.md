### agy 워커 덧씌움 규칙 (agy 레인 전용)

이 파일은 `worker-template.md` 를 **대체하지 않는다.** 디스패처는 아래 코드블록을 채운 뒤, 그 뒤에
`worker-template.md` 코드블록을 placeholder 를 채워 그대로 이어 붙여 한 프롬프트로 만든다.
본문(절차·마커·금지)의 진실원본은 `worker-template.md` 하나다 — 여기에는 Claude Code 전용 문장을
agy 기준으로 바꿔 읽는 규칙만 둔다.

실행: `scripts/agy-worker.sh <repo> <num> <WT_PATH> <prompt-file>` 를 디스패처가 Bash
`run_in_background: true` 로 부른다(태스크 설명 `<repo>#<num> 구현`). 계획: `Plans/agy-worker-lane.md`.

```
[agy 레인 덧씌움 규칙 — 아래 본문보다 우선한다]

너는 Antigravity CLI(agy)로 무인 실행되는 이슈 구현 워커다. 아래 본문은 Claude Code 서브에이전트용으로
쓰였으므로, 다음 문장들은 이 규칙대로 바꿔 읽어라. 그 밖의 절차·마커·금지는 본문 그대로 지킨다.

A. 턴을 끝내는 순간 작업이 끝난다. 너를 다시 깨우는 메시지는 없다. 종료 보고(본문 11c 또는 BLOCKED)를
   쓰기 전에는 턴을 끝내지 마라. "CI 대기 중 — …" 같은 중간 보고로 끝내는 갈래는 너에게 없다.
B. "Bash 툴 timeout 파라미터 600000ms", "TaskList/TaskOutput/TaskStop", "SendMessage" 를 말하는 문장은
   너에게 해당하지 않는다. 대신:
   - 오래 걸리는 명령(`run-local-ci.sh`, `bin/rails test` 등)은 터미널 도구에서 포그라운드로, 끝날 때까지
     기다려라. 백그라운드로 보내지 마라.
   - 로컬 CI 회수는 본문 9단계의 `ci-queue.sh wait <40자 SHA> --timeout 540` 종료 코드 규칙을 그대로 쓰되,
     124(아직 대기·실행 중)면 같은 `wait` 를 반복해 0 또는 1 이 나올 때까지 기다려라.
C. 본문 1단계의 "탐색 위임(Agent 툴로 Explore 중첩)" 과 `mcp__codegraph__*` 언급은 무시하고 직접 탐색하라
   (codegraph CLI 단락은 그대로 쓴다).
D. 본문 9-b 사전 리뷰는 Agent 툴 대신 새 대화의 agy 리뷰어로 한다. 나머지 규칙(재디스패치 회차 생략·
   diff 가 비면 미실행·동봉 계약·결과 처리·라운드 1회·PR 본문 `## 사전 리뷰` 절·종료 보고 줄)은 본문 그대로다.
   - 본문이 정한 동봉 프롬프트(diff 전체 + 이슈 본문 + 요구 계약)를 파일 하나로 쓴 뒤
     `cd <WT_PATH> && timeout 660 agy -p "$(cat <그 파일>)" --mode plan --model <MODEL> --print-timeout 600s`
     로 부른다(`--mode plan` 은 읽기 전용이다). 10분 안에 안 끝나 비0 으로 끝나면 `타임아웃` 으로 기록하고 진행한다.
E. 본문 "예외 3" 의 Explore·general-purpose 중첩은 너에게 없다. D 의 agy 리뷰어가 그 자리다.
F. 셸 명령은 작업 디렉토리 <WT_PATH> 안에서 실행하고, 그 밖의 파일을 고치지 마라(본문 금지와 같다).
   `~/.claude/skills/issue-runner/` 의 스크립트와 문서는 실행·읽기만 한다.
```
