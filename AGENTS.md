# Repository Guidelines

## Project Structure & Module Organization

`mixo` is a shell-based launcher for running OpenAI Codex CLI as a plan-only orchestrator. The main executable is `bin/mixo`. Hook and advisor helpers live in `scripts/` (`guard.sh`, `advisor.sh`). Typed Codex agent definitions live in `agents/*.toml`. The orchestrator prompt is `prompts/orchestrator-prompt.md`, and destructive Git command policy lives in `rules/git.rules`. `README.md` is the user-facing install and usage reference.

## Build, Test, and Development Commands

There is no package build step. Use focused shell checks before committing:

```bash
shellcheck bin/mixo scripts/guard.sh scripts/advisor.sh tests/*.sh
bash -n bin/mixo scripts/guard.sh scripts/advisor.sh tests/*.sh
./bin/mixo --help
tests/test_setup_behavior.sh
tests/test_guard_behavior.sh
tests/test_advisor_backend.sh
tests/test_execpolicy.sh
codex execpolicy check --pretty --rules rules/git.rules -- git reset --hard
```

`shellcheck` catches shell portability and quoting issues. `bash -n` validates shell syntax. `./bin/mixo --help` verifies basic launcher parsing. The shell tests cover transactional provisioning and uninstall conflicts, guard routing (including `write_stdin`), advisor backend/session selection, and execpolicy variants. The `codex execpolicy check` example confirms a direct destructive Git argv remains forbidden. `./bin/mixo install` provisions generated Codex config under `$MIXO_HOME` (default `~/.mixo/home`) before linking the launcher; `./bin/mixo update` pulls the repo and refreshes provisioning.

## Coding Style & Naming Conventions

Shell scripts use Bash with `set -uo pipefail`, lowercase function names such as `provision_home`, and clear section comments. Keep scripts POSIX-like where practical, but Bash arrays and local variables are already used. Prefer quoted variables, explicit error messages to stderr, and small helper functions over dense inline logic. Agent files are TOML and should be named by role, for example `agents/code-investigator.toml`.

## Testing Guidelines

Validate changed shell files with `bash -n`, then run the smallest behavior check relevant to the edit: launcher help, provisioning in a disposable `MIXO_HOME`, guard behavior with representative hook payloads, advisor backend selection, or execpolicy checks for `rules/git.rules`. Shell tests live under `tests/` and are named by behavior, for example `test_guard_behavior.sh`.

## Commit & Pull Request Guidelines

Use short, imperative commit subjects such as `Harden guard path parsing` or `Add lightweight runner role`. PRs should describe the behavior change, list validation commands run, and call out any effects on `$MIXO_HOME`, hook trust, permission profiles, or destructive Git guardrails.

## Security & Configuration Tips

Do not commit generated `$MIXO_HOME` contents or credentials. `mixo` symlinks `auth.json` from the user’s real Codex home; treat auth paths, transcripts, and hook-trust state as local machine data. `jq` is required for hook/transcript JSON parsing and `python3` for TOML/trust validation. Keep malformed monitored payloads and unknown roles fail-closed. The shell/Git guard is a workflow guardrail, not a hostile-input sandbox or complete shell parser; `rules/git.rules` supplies a separate direct-argv defense.
