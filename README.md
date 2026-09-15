# mixo

`mixo` is a cost-aware launcher profile for OpenAI Codex CLI. Its default lean
mode uses `gpt-5.6-sol` at medium effort and lets the primary agent complete work
directly. Subagents are optional and used only when separate context,
parallelism, or an independent review justifies another model call.

The former plan-only workflow remains available as explicit orchestrator mode.

## Quickstart

```bash
./bin/mixo install
mixo
```

Requirements: `codex`, `jq`, `python3`, a SHA-256 utility, and `~/.local/bin` on
`PATH`. `mixo` manages its own Codex home at `$MIXO_HOME` (default
`~/.mixo/home`) and only links authentication from the user's real Codex home.

## Daily use

```bash
mixo                              # lean: Sol/medium, direct implementation
mixo --effort low                 # cheaper routine work
mixo --model gpt-5.6-terra        # override the root model
mixo --review                     # one post-change independent review
mixo --orchestrate                # plan-only root; implementation is delegated
mixo --orchestrate --review       # delegated implementation plus one review
```

Within an active session, invoke the explicit-only skills without restarting:

```text
$mixo-advisor review this design decision
$mixo-review
```

Both commands keep the root conversation active and make one read-only Astra
subagent request. `$mixo-review` defaults to the current worktree diff and does
not authorize fixes; `$mixo-advisor` accepts a focused question or plan.

`--orch MODEL` remains a compatibility alias for `--model MODEL`. Other
arguments pass through to `codex`. Sessions keep the workspace permission profile
and ask for approval when a command needs access beyond the sandbox.

### Permissions and iOS Simulator

```bash
mixo                              # workspace sandbox; approval when needed
mixo --full-access                # host access for iOS Simulator; no approval prompts
mixo --ask-for-approval never      # workspace sandbox; blocked commands stay blocked
```

`--full-access` selects Codex's built-in `:danger-full-access` profile for that
session. It removes the Codex sandbox's filesystem and service restrictions;
commands can access files outside the project with your OS user's permissions.
The hook and Git rules stay configured, but are workflow guardrails, not a
replacement sandbox. An explicit `-a` / `--ask-for-approval` overrides the mode's
approval default.

Simulator needs access to files under `~/Library` and the CoreSimulator service;
adding writable directories alone may not resolve service connection failures.
Start a new session from your regular terminal with `mixo --full-access` for
this workflow. This cannot remove restrictions imposed by an enclosing app or
managed environment, or change the permissions of an already running session.
See the [official permissions documentation](https://learn.chatgpt.com/docs/permissions).

### Routing policy

Lean mode handles ordinary discovery, editing, and verification in the primary
context. It may use:

| Role | Default | Use when |
| --- | --- | --- |
| root | `gpt-5.6-sol` / medium | ordinary work, including direct edits |
| `code-investigator` | `gpt-5.6-luna` / low | broad bounded repository discovery |
| `implementer-medium` | `gpt-5.6-terra` / medium | independent routine implementation |
| `implementer-xhigh` | `gpt-5.6-sol` / xhigh | complex or high-risk independent implementation |
| `advisor` | `gpt-6-astra` / high | selective consequential review |

Do not delegate one-shot commands, small edits, or routine verification. Advisor
use is opt-in through `--review` or reserved for consequential security,
permission, compatibility, migration, concurrency, data, or architecture work.

Orchestrator mode forces non-document source edits through a write-capable
implementer. The root may still edit `.md`, `.mdx`, `.rst`, `.adoc`, and files
under `.mixo/plans/`. The guard reads the launch-scoped `MIXO_MODE`; malformed or
unknown mode values fail closed.

Compatibility roles (`implementer`, `web-researcher`, `git-runner`, and
`lightweight-runner`) remain provisioned so existing sessions and explicit uses
do not break, but they are not part of default routing.

## Install and lifecycle

```bash
mixo install
mixo update
mixo uninstall
```

`install` transactionally provisions validated `config.toml`, `hooks.json`, a
global `AGENTS.md`, Git rules, agent TOMLs, and the two explicit-only skills
before linking the launcher. Existing unmanaged launchers
are backed up once and never overwritten. `update` performs `git pull --ff-only`
then refreshes provisioning. `uninstall` removes only the managed launcher and
restores its backup; the provisioned home is retained.

Persistent custom Codex configuration belongs in
`$MIXO_HOME/config.local.toml`. Generated `config.toml` is replaced during
provisioning. User-added files under `agents/` and `rules/` are preserved.
The generated `$MIXO_HOME/AGENTS.md` contains one narrowly scoped reliability
rule for safety-critical guards and regression tests; edit
`prompts/global-agents.md` instead of the generated copy. Provisioning refuses
to overwrite an `AGENTS.md` that does not carry mixo's ownership marker.

### Optional code-review-graph

```bash
mixo install --with-code-review-graph
mixo install --without-code-review-graph
```

Interactive installation offers this third-party integration with a default of
No; non-interactive installation disables it unless explicitly enabled. `mixo`
uses an existing verified executable or installs through `pipx`, falling back to
`uv tool`. It registers only the query allowlist and does not run the upstream
installer or modify project files. Build each project's graph separately before
use.

## Safety boundary

The hook always blocks common destructive Git forms, including hard reset,
restore, clean, rebase, force push/ref movement, and branch/tag deletion. Direct
argv rules provide a second defense. In orchestrator mode the hook additionally
blocks root source edits and write-like shell commands. Read-only agent roles
cannot edit in either mode.

This is a workflow guardrail, not a hostile-input sandbox or complete shell
parser. Subagents inherit the parent runtime sandbox.

## Development

```bash
shellcheck bin/mixo scripts/guard.sh scripts/advisor.sh tests/*.sh
bash -n bin/mixo scripts/guard.sh scripts/advisor.sh tests/*.sh
./bin/mixo --help
tests/test_setup_behavior.sh
tests/test_guard_behavior.sh
tests/test_advisor_backend.sh
tests/test_execpolicy.sh
```

## License

MIT. See [LICENSE](LICENSE).
