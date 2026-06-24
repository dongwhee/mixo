#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d -t mixo-advisor-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fake_bin="$tmp/bin"
mkdir -p "$fake_bin"

cat >"$fake_bin/codex" <<'SH'
#!/usr/bin/env bash
orig_args=$*
found_exec=0
found_top_level_approval=0
found_ignore_user_config=0
found_ephemeral=0
found_skip_git_repo_check=0
found_read_only_sandbox=0
found_effort=0
after_exec=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ask-for-approval)
      if [ "$after_exec" -eq 1 ]; then
        printf 'approval option appeared after exec: %s\n' "$*" >&2
        exit 44
      fi
      if [ "${2:-}" = "never" ]; then
        found_top_level_approval=1
        shift
      fi
      ;;
    exec)
      found_exec=1
      after_exec=1
      ;;
    --ignore-user-config)
      found_ignore_user_config=1
      ;;
    --ephemeral)
      found_ephemeral=1
      ;;
    --skip-git-repo-check)
      found_skip_git_repo_check=1
      ;;
    --sandbox)
      if [ "${2:-}" = "read-only" ]; then
        found_read_only_sandbox=1
        shift
      fi
      ;;
    model_reasoning_effort=\"xhigh\")
      found_effort=1
      ;;
  esac
  shift
done
if [ "$found_top_level_approval" -ne 1 ] \
  || [ "$found_exec" -ne 1 ] \
  || [ "$found_ignore_user_config" -ne 1 ] \
  || [ "$found_ephemeral" -ne 1 ] \
  || [ "$found_skip_git_repo_check" -ne 1 ] \
  || [ "$found_read_only_sandbox" -ne 1 ] \
  || [ "$found_effort" -ne 1 ]; then
  printf 'bad codex args: %s\n' "$orig_args" >&2
  exit 42
fi
printf 'FAKE_CODEX_OK\n'
SH
chmod +x "$fake_bin/codex"

out=$(PATH="$fake_bin:/usr/bin:/bin" CODEX_HOME="$tmp/home" bash "$repo/scripts/advisor.sh" "focus only")
case "$out" in
  *FAKE_CODEX_OK*) ;;
  *)
    printf 'manual helper codex backend did not use fake codex:\n%s\n' "$out" >&2
    exit 1
    ;;
esac
printf 'ok - manual helper codex backend is xhigh\n'

cat >"$fake_bin/claude" <<'SH'
#!/usr/bin/env bash
found_model=0
for arg in "$@"; do
  [ "$arg" = "opus" ] && found_model=1
done
if [ "$found_model" -ne 1 ]; then
  printf 'bad claude args: %s\n' "$*" >&2
  exit 43
fi
printf 'FAKE_CLAUDE_OK\n'
SH
chmod +x "$fake_bin/claude"

out=$(PATH="$fake_bin:/usr/bin:/bin" CODEX_HOME="$tmp/home" MIXO_ADVISOR_BACKEND=claude bash "$repo/scripts/advisor.sh" "focus only")
case "$out" in
  *FAKE_CLAUDE_OK*) ;;
  *)
    printf 'claude advisor did not use fake claude:\n%s\n' "$out" >&2
    exit 1
    ;;
esac
printf 'ok - claude advisor backend is selectable\n'

invalid_out="$tmp/invalid.out"
set +e
PATH="$fake_bin:/usr/bin:/bin" CODEX_HOME="$tmp/home" MIXO_ADVISOR_BACKEND=bogus bash "$repo/scripts/advisor.sh" "focus only" >"$invalid_out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  printf 'invalid advisor backend unexpectedly succeeded\n' >&2
  cat "$invalid_out" >&2
  exit 1
fi
printf 'ok - invalid advisor backend rejected\n'
