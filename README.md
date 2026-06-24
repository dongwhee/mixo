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
`xhigh` effort. Optional: use `mixo --advisor claude` to route checkpoint advice
through the external Claude helper.

## 요구사항

- **`codex` CLI** — 필수.
- **`jq`** — 필수. 가드가 `apply_patch`/shell payload와 agent role을 파싱하는 데 쓴다.
  macOS: `brew install jq`.
- **`python3`** — 프로비저닝 중 일회성 hook-trust(코덱스 TUI를 한 번 구동해
  `[hooks.state]` 신뢰를 영속화)에만 필요. 외부 Python 패키지는 필요 없다.
- **`~/.local/bin`이 PATH에 포함** — `mixo` 명령을 바로 쓰기 위해.

## 설치

```bash
./bin/mixo install            # 링크 생성 + ~/.mixo/home 프로비저닝
mixo update                   # git pull --ff-only + 프로비저닝 갱신
mixo uninstall                # 링크 제거, 기존 백업 복원
```

`install`은 런처를 PATH에 올리고, `~/.mixo/home` 전용 Codex home까지 프로비저닝한다.
같은 경로에 실제 파일이 있으면 `~/.mixo/backups/mixo/`로 백업 후 링크한다
(`uninstall` 시 복원). codex 아티팩트(config.toml·hooks.json·rules·8개 agent TOML)는
`~/.mixo/home`에 생성된다. `uninstall`은 링크만 제거하고 `~/.mixo/home`은 그대로
둔다(필요하면 `rm -rf ~/.mixo`로 직접 삭제). `update`는 `git pull --ff-only` 후
프로비저닝된 설정/훅/rules/에이전트 TOML을 자동으로 갱신한다. 예전 `mixo setup` 명령은
호환용 deprecated alias로만 남아 있으며, 새 workflow에서는 `mixo install` 또는
`mixo update`를 사용한다.

## 사용

```bash
mixo                          # plan-only 오케스트레이터(effort xhigh, 무인 실행, 가드 활성)
mixo --orch MODEL             # codex 모델 오버라이드 (codex -m으로 전달; 기본 모델은 codex 자체 기본값)
mixo --advisor claude         # checkpoint advice를 외부 Claude(opus) helper로 라우팅
mixo --help
```

오케스트레이터는 무인(unattended)으로 돌며 절대 승인 프롬프트를 띄우지 않는다. 루트는
source/code 편집을 위임하지만 `.mixo/plans`와 docs-format 파일(`.md`, `.mdx`, `.rst`, `.adoc`)은 직접 쓸 수 있고, reasoning effort 기본값은 `xhigh`다. 모델은 `--orch`를
전달하지 않으면 codex 자체 기본값을 따른다. advisor checkpoint는 기본적으로 built-in
Codex `advisor` subagent를 `xhigh` effort로 사용한다. `mixo --advisor claude` 또는
`MIXO_ADVISOR_BACKEND=claude`를 설정하면 외부 helper가 Claude CLI의 `opus` 모델로
checkpoint advice를 제공한다.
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
`$MIXO_HOME/rules/git.rules`를 설치해 `git reset --hard`, force-push, branch/tag 삭제,
`rebase`, `filter-branch` 같은 파괴적 git 명령은 fail-closed로 금지한다. 또한
`exec_command` 가드가 옵션 위치가 다른 force-push/delete 변형도 차단한다.
또한 `implementer`·`implementer-medium`·`implementer-xhigh`·`code-investigator`·`web-researcher`·`git-runner`·`lightweight-runner`·`advisor` 8개
typed agent TOML을 `$MIXO_HOME/agents`에 만든다. 모든 source/code 작성/수정은 워커
서브에이전트(`spawn_agent`)에 위임된다 — 가드 훅(PreToolUse, `apply_patch|exec_command` 매처)이 루트의
비-docs-format/source `apply_patch`는 막고, docs-format 파일(`.md`, `.mdx`, `.rst`, `.adoc`)과 `.mixo/plans` 직접 수정 및 write-capable 서브에이전트의 것은 허용한다. 이 확장자 규칙은 `prompts/orchestrator-prompt.md` 같은 기능적 Markdown도 포함하도록 의도된 것이다. source-edit
read-only 역할(`code-investigator`·`web-researcher`·`git-runner`·`lightweight-runner`·`advisor`)은
가드가 `agent_type` 기준으로 이들의 `apply_patch`를 거부한다. 루트와 read-only 역할의
명백한 shell 파일 수정(`>`, `tee`, `sed -i`, `patch`, `rm`, `mv` 등)도 `exec_command`
가드가 차단한다. `git-runner`는 명시적으로 요청된 commit/push 같은 git/gh 메타데이터
작업을 shell로 수행할 수 있지만, 파일 내용은 직접 수정할 수 없다. 파괴적 git operation
통제는 `rules/git.rules` execpolicy와 `exec_command` 가드가 함께 맡는다.

mixo는 자기 전용 `CODEX_HOME`(`~/.mixo/home`, `$MIXO_HOME`)을 관리하며, 사용자의 실제
`~/.codex`는 건드리지 않는다 — 유일한 예외는 `auth.json` 심볼릭 링크로, 재인증해도 인증
상태가 그대로 공유되게 한다.

## 개인정보와 보안

선택 기능인 외부/manual advisor helper는 최근 Codex session transcript를 렌더링해 선택한
advisor backend(`codex` 또는 `claude`)로 보낼 수 있다. 민감한 repository나 session에서는
advisor backend와 transcript 포함 범위를 확인하고 사용한다.

`mixo`는 위임/가드레일 workflow이며 hostile-input sandbox나 보안 경계가 아니다. 가드 동작은
Codex hook payload와 로컬 CLI 동작에 의존한다.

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
