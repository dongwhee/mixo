# mixo

`mixo`는 **OpenAI Codex CLI**를 plan-only 오케스트레이터로 띄우는 독립 런처다.
루트는 분석·계획을 담당하고, source/code 편집은 워커 서브에이전트에 위임한다.
`.mixo/plans`와 docs-format 파일(`.md`, `.mdx`, `.rst`, `.adoc`)은 루트가 직접 쓸 수 있다.

English summary: `mixo` launches the OpenAI Codex CLI as a plan-only
orchestrator. The root session plans and delegates source/code edits, while it
may write `.mixo` plans and docs-format files (`.md`, `.mdx`, `.rst`, `.adoc`)
directly. Typed Codex subagents do
implementation, investigation, web research, git tasks, lightweight commands,
and advisor review.

## Quickstart

```bash
./bin/mixo install
mixo
```

Default checkpoint advice uses the built-in Codex `advisor` subagent with
`gpt-5.6-sol` and `xhigh` effort. Optional: use `mixo --advisor claude` to route
checkpoint advice through the external Claude helper.

## 요구사항

- **`codex` CLI** — 필수.
- **`jq`** — 필수. 가드와 advisor가 hook/session JSON을 안전하게 파싱하는 데 쓴다.
  macOS: `brew install jq`.
- **`python3`** — 필수. 프로비저닝과 매 실행 시 TOML 및 hook-trust 상태를 검증한다.
  표준 라이브러리만 사용하며 외부 Python 패키지는 필요 없다.
- **`~/.local/bin`이 PATH에 포함** — `mixo` 명령을 바로 쓰기 위해.

## 설치

```bash
./bin/mixo install            # 링크 생성 + ~/.mixo/home 프로비저닝
mixo install --with-code-review-graph    # 선택적 graph MCP를 명시적으로 활성화
mixo install --without-code-review-graph # graph MCP를 비활성화
mixo update                   # git pull --ff-only + 프로비저닝 갱신
mixo uninstall                # 링크 제거, 기존 백업 복원
```

`install`은 먼저 `~/.mixo/home` 전용 Codex home을 프로비저닝하고, 성공한 뒤 런처를
PATH에 올린다. 같은 경로에 관리되지 않는 파일이나 링크가 있으면 고정 백업 경로
`~/.mixo/backups/mixo/mixo`로 한 번만 이동한다. 기존 백업이 있으면 덮어쓰지 않고
설치를 실패시킨다. `uninstall`은 mixo가 관리하는 링크만 제거해 백업을 복원한다. 경로를
다른 파일이나 링크가 차지하면 그 항목을 보존하고 충돌을 nonzero exit로 알린다.
codex 아티팩트(config.toml·hooks.json·rules·8개 agent TOML)는 `~/.mixo/home`에 생성된다.
`uninstall` 후에도 `~/.mixo/home`은 그대로 둔다(필요하면 `rm -rf ~/.mixo`로 직접 삭제).
`update`는 `git pull --ff-only` 후
프로비저닝된 설정/훅/rules/에이전트 TOML을 자동으로 갱신한다. 예전 `mixo setup` 명령은
호환용 deprecated alias로만 남아 있으며, 새 workflow에서는 `mixo install` 또는
`mixo update`를 사용한다.

### 선택 기능: code-review-graph

활성화된 managed 등록이 없는 상태에서 대화형 터미널로 `mixo install`을 실행하면 제3자
패키지 `code-review-graph`를 사용할지 묻고 기본값은 No다. 비활성 선택은 별도 설정으로
고정하지 않으므로 이후 대화형 install에서도 다시 선택할 수 있다. CI처럼 stdin/stderr가 TTY가 아니면
절대 묻거나 입력을 기다리지 않고 비활성 상태로 설치한다. 자동화에서는
`--with-code-review-graph` 또는 `--without-code-review-graph`를 사용한다.
`MIXO_CODE_REVIEW_GRAPH=1|0`도 지원하며 CLI 옵션이 있으면 환경변수 값은 완전히 무시한다.
CLI 옵션이 없을 때의 잘못된 환경변수 값이나 서로 충돌하는 CLI 옵션은 exit 2로 거부한다.

활성화 시 이미 PATH에 있는 `code-review-graph`는 `--version`으로 검증하고 업그레이드하지
않는다. 없으면 `pipx install code-review-graph`를 사용하고, pipx 자체가 없을 때만
`uv tool install code-review-graph`로 대체한다. mixo는 pipx/uv를 설치하거나 system/user
pip을 사용하지 않는다. 또한 upstream의 `code-review-graph install --platform codex`를
호출하지 않으므로 `~/.codex`, hooks, AGENTS 또는 프로젝트 파일을 변경하지 않는다.
mixo의 query-only MCP allowlist만 생성 `config.toml`에 등록하며, upstream hooks도 병합하지
않는다. 이 allowlist에 포함된 graph 조회 도구는 반복 승인 질문 없이 실행되도록 서버
단위로 자동 승인한다. 자동 승인은 이 13개 조회 도구에만 적용되며, 숨겨진 source/graph
변경 도구, wiki/registry/cross-repo 도구 또는 다른 MCP 서버의 임의 도구를 허용하지 않는다.
`--without-code-review-graph`는 이 등록만 제거하고 패키지나 graph 데이터는 삭제하지 않는다.

이 MCP 등록은 `$MIXO_HOME`에 한 번만 하는 전역 설정이다. 활성 상태는 이후
`mixo install`, `mixo update`, deprecated `mixo setup`에서 질문이나 재설치 없이 유지된다.
반면 graph 데이터는 프로젝트별이므로 각 저장소 루트에서 최초 한 번 다음을 실행해야 한다.

```bash
printf '%s\n' '.code-review-graph/' >> .gitignore  # 아직 root .gitignore에 없을 때만
code-review-graph build
mixo                                                   # 해당 repo root에서 세션 시작
```

프로젝트별 제외 규칙이 필요하면 `.code-review-graphignore`를 선택적으로 둔다.
`--auto-watch`는 MCP가 실행되는 동안 이후 변경을 추적하지만 최초 build를 대신하지 않는다.
브랜치를 전환했거나 graph가 오래되었다면 repo root에서 `code-review-graph build`를 다시
실행한다. repository context가 섞이지 않도록 대상 프로젝트마다 그 루트에서 별도의 mixo
세션을 실행한다.

`config.local.toml`에 `[mcp_servers.code-review-graph]`가 이미 있으면 그 설정은 완전히
사용자 관리로 간주한다. mixo는 파일을 수정하거나 패키지를 설치하지 않으며, 안전하게
소유권을 판단할 수 없으므로 이 상태에서 명시적인 with/without 제어를 함께 사용하면
오류로 중단한다. 사용자 관리 server에는 mixo가 자동 승인 설정을 주입하거나 덮어쓰지
않는다.

프로비저닝은 생성물을 같은 filesystem의 staging 디렉터리에 만들고 JSON/TOML/rules를
검증한 뒤 managed artifact만 교체한다. 실패하면 이전 상태로 rollback하며, rollback까지
실패한 경우 recovery용 staging/rollback 디렉터리를 삭제하지 않고 경로를 출력한다.
세션과 `config.local.toml`은 managed 교체 대상이 아니다. `config.local.toml`은 생성
config의 TOML 최상위에 병합되므로, 병합 결과 전체가 유효한 TOML이어야 한다.
정상 프로비저닝된 home에는 `.mixo-managed` 소유권 marker가 기록된다. marker가 없는
비어 있지 않은 경로는 `config.local.toml`만 있거나 현재 mixo trust 검증을 통과하는 legacy
home인 경우에만 채택하며, `$HOME`·repository·현재 작업 디렉터리·실제 `~/.codex` 같은
위험한 별칭은 거부한다. 사용자가 추가한 `agents/`·`rules/` 파일은 갱신 시 보존된다.

## 사용

```bash
mixo                          # plan-only 오케스트레이터(gpt-5.6-sol/high, 무인 실행, 가드 활성)
mixo --orch MODEL             # 루트 모델만 오버라이드(codex -m); effort는 high 유지
mixo --advisor claude         # checkpoint advice를 외부 Claude(opus) helper로 라우팅
mixo --help
```

오케스트레이터는 무인(unattended)으로 돌며 절대 승인 프롬프트를 띄우지 않는다. 루트는
source/code 편집을 위임하지만 `.mixo/plans`와 docs-format 파일(`.md`, `.mdx`, `.rst`, `.adoc`)은 직접 쓸 수 있다. 루트 기본값은 `gpt-5.6-sol`/`high`이며 `--orch`는
모델만 바꾸고 effort는 `high`로 유지한다. advisor checkpoint는 기본적으로 built-in
Codex `advisor` subagent를 `gpt-5.6-sol`/`xhigh`로 사용한다. `mixo --advisor claude` 또는
`MIXO_ADVISOR_BACKEND=claude`를 설정하면 외부 helper가 Claude CLI의 `opus` 모델로
checkpoint advice를 제공한다.

GPT-5.6 역할별 기본값은 다음과 같다.

| 역할 | 모델 | reasoning effort |
| --- | --- | --- |
| root orchestrator | `gpt-5.6-sol` | `high` |
| `advisor`, `implementer`, `implementer-xhigh` | `gpt-5.6-sol` | `xhigh` |
| `code-investigator`, `web-researcher`, `implementer-medium` | `gpt-5.6-terra` | `medium` |
| `git-runner`, `lightweight-runner` | `gpt-5.6-luna` | `low` |

이 모델들은 GPT-5.6 limited preview 접근 권한이 있는 Codex workspace에서만 사용할 수
있다. mixo는 권한이 없을 때 다른 모델로 조용히 fallback하지 않으므로, 접근 권한이 없는
환경에서는 `--orch`와 agent TOML 또는 관련 환경변수를 명시적으로 조정해야 한다.
프로비저닝은 role별 permission profile을 설치한다. 루트 오케스트레이터의 기본값은
`mixo-orchestrator`이며 workspace와 `.git`
쓰기를 허용한다. Codex subagent는 parent runtime sandbox를 상속하므로, root profile을
OS read-only로 두면 implementer 역할의 파일 생성과 `git-runner`의 `.git/index.lock` 생성도
막힌다. source-edit 통제는 OS read-only가 아니라 `apply_patch` 가드와 역할 규칙으로 한다.
`implementer-medium`과 `implementer-xhigh`는 `mixo-workspace`로 workspace 쓰기를 의도한
write-capable 역할이다. 단순하고 범위가 완전히 명확한 구현은 `implementer-medium`으로,
그 밖의 교차 모듈/애매한 수정/새 로직/guard·provisioning·permission·sandbox 변경/shell quoting/
공개 CLI 동작/security·concurrency·performance risk/high failure cost 작업은
`implementer-xhigh`로 라우팅한다. `implementer-medium`은 1-3개 closely related files,
기존 패턴, 기계적 spec, design judgment 없음, 빠른 검증이 모두 만족될 때만 쓴다.
검증이나 리뷰가 한 번 실패하거나 diff가 예상보다 커지거나 ambiguity가 발견되면
`implementer-xhigh`로 escalation하고 medium에서 반복하지 않는다. 기존 `implementer` 역할은
호환용 fail-safe로 남아 있으며 xhigh-compatible하게 provision된다.
`code-investigator`·`web-researcher`·`lightweight-runner`·`advisor`는 `mixo-readonly` 역할이지만
실제 source-edit 금지는 가드가 맡는다. `git-runner`는 source file edit은 금지되지만
`git add -A`, commit 같은 `.git` 메타데이터 작업은 가능해야 한다. 이전
`sandbox_workspace_write.network_access=true` 설정은 쓰지 않으며, 네트워크 접근은 각
permission profile에서 활성화한다. 또한
`$MIXO_HOME/rules/git.rules`를 설치해 direct argv 형태의 `git reset --hard`,
`restore`, `clean`, force ref 이동/삭제·force push, branch/tag 삭제, `update-ref -d`,
`rebase`, `filter-branch` 같은 파괴적 git 명령을 금지한다. `exec_command` 가드는 흔한
절대 Git 경로와 global option을 정규화해 옵션 위치가 다른 변형도 추가로 차단한다.
또한 `implementer`·`implementer-medium`·`implementer-xhigh`·`code-investigator`·`web-researcher`·`git-runner`·`lightweight-runner`·`advisor` 8개
typed agent TOML을 `$MIXO_HOME/agents`에 만든다. 모든 source/code 작성/수정은 워커
서브에이전트(`spawn_agent`)에 위임된다 — 가드 훅(PreToolUse,
`apply_patch|exec_command|write_stdin` 매처)이 루트의
비-docs-format/source `apply_patch`는 막고, docs-format 파일(`.md`, `.mdx`, `.rst`, `.adoc`)과 `.mixo/plans` 직접 수정 및 write-capable 서브에이전트의 것은 허용한다. 이 확장자 규칙은 `prompts/orchestrator-prompt.md` 같은 기능적 Markdown도 포함하도록 의도된 것이다. source-edit
read-only 역할(`code-investigator`·`web-researcher`·`git-runner`·`lightweight-runner`·`advisor`)은
가드가 `agent_type` 기준으로 이들의 `apply_patch`를 거부한다. 루트와 read-only 역할의
명백한 shell 파일 수정(`>`, `tee`, `sed -i`, `patch`, `rm`, `mv` 등)도 `exec_command`
가드가 차단한다. interactive shell의 `write_stdin`은 write-capable 역할에서만 일반
입력을 허용하며, 루트/read-only 역할은 빈 polling과 Ctrl-C/Ctrl-D만 허용한다. malformed
payload, `jq` 부재, unknown role은 감시 대상 작업을 fail-closed로 차단한다.
`git-runner`는 명시적으로 요청된 commit/push 같은 git/gh 메타데이터
작업을 shell로 수행할 수 있지만, 파일 내용은 직접 수정할 수 없다. 파괴적 git operation
통제는 `rules/git.rules` execpolicy와 `exec_command` 가드가 함께 맡는다.

가능한 runtime에서는 `spawn_agent(agent_type="...")`로 위 표의 named role을 사용한다.
일부 Codex 0.144.1 runtime은 위임된 worker를 `default`로 노출하므로 가드는 이를
write-capable 구현 fallback으로 취급한다. `default`가 read-only 역할 제한을 제공한다는
뜻은 아니다. 정확한 task spec과 작업 후 repository end-state 검증이 계속 필요하다.

mixo는 자기 전용 `CODEX_HOME`(`~/.mixo/home`, `$MIXO_HOME`)을 관리하며, 사용자의 실제
`~/.codex`는 건드리지 않는다 — 유일한 예외는 `auth.json` 심볼릭 링크로, 재인증해도 인증
상태가 그대로 공유되게 한다.

## 개인정보와 보안

선택 기능인 외부/manual advisor helper는 `CODEX_THREAD_ID`가 있으면 그 thread의 rollout만
사용한다. exact rollout이 없으면 다른 session으로 대체하지 않고 focus만 사용한다. thread
ID가 없을 때만 경고 후 가장 최근 rollout을 사용한다. user/assistant message, agent message,
function/custom tool call과 output을 렌더링하며 malformed JSON 또는 `jq` 부재는 실패한다.
transcript는 최근 100,000자로 제한되고 process argv가 아닌 stdin으로 선택한 backend
(`codex` 또는 `claude`)에 전달된다. 그래도 repository 내용, 프롬프트, tool output 등
민감한 session 데이터가 외부 backend로 전달될 수 있으므로 사용 전에 범위를 확인한다.

`mixo`는 위임/가드레일 workflow이며 hostile-input sandbox나 보안 경계가 아니다. shell/Git
탐지는 흔한 command form을 다루는 보수적 heuristic이지 완전한 shell parser가 아니다.
가드 동작은 Codex hook payload와 로컬 CLI 동작에 의존한다.

## Development

```bash
shellcheck bin/mixo scripts/guard.sh scripts/advisor.sh tests/*.sh
bash -n bin/mixo scripts/guard.sh scripts/advisor.sh tests/*.sh
tests/test_setup_behavior.sh
tests/test_guard_behavior.sh
tests/test_advisor_backend.sh
tests/test_execpolicy.sh
```

## License

MIT. See [LICENSE](LICENSE).
