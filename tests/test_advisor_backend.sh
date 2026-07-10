#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d -t mixo-advisor-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fake_bin="$tmp/bin"
home="$tmp/home"
sessions="$home/sessions/2026/07/10"
mkdir -p "$fake_bin" "$sessions"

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
found_model=0
found_stdin_prompt=0
after_exec=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ask-for-approval)
      if [ "$after_exec" -eq 1 ]; then
        printf 'approval option appeared after exec: %s\n' "$orig_args" >&2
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
    --ignore-user-config) found_ignore_user_config=1 ;;
    --ephemeral) found_ephemeral=1 ;;
    --skip-git-repo-check) found_skip_git_repo_check=1 ;;
    --sandbox)
      if [ "${2:-}" = "read-only" ]; then
        found_read_only_sandbox=1
        shift
      fi
      ;;
    model_reasoning_effort=\"${EXPECT_CODEX_EFFORT:-xhigh}\") found_effort=1 ;;
    -m)
      if [ "${2:-}" = "${EXPECT_CODEX_MODEL:-gpt-5.6-sol}" ]; then
        found_model=1
        shift
      fi
      ;;
    -) found_stdin_prompt=1 ;;
  esac
  shift
done

if [ "$found_top_level_approval" -ne 1 ] \
  || [ "$found_exec" -ne 1 ] \
  || [ "$found_ignore_user_config" -ne 1 ] \
  || [ "$found_ephemeral" -ne 1 ] \
  || [ "$found_skip_git_repo_check" -ne 1 ] \
  || [ "$found_read_only_sandbox" -ne 1 ] \
  || [ "$found_effort" -ne 1 ] \
  || [ "$found_stdin_prompt" -ne 1 ]; then
  printf 'bad codex args: %s\n' "$orig_args" >&2
  exit 42
fi
if [ "$found_model" -ne 1 ]; then
  printf 'missing codex model: %s\n' "$orig_args" >&2
  exit 45
fi
if [ -n "${FORBIDDEN_ARG_TEXT:-}" ]; then
  case "$orig_args" in
    *"$FORBIDDEN_ARG_TEXT"*)
      printf 'private prompt text appeared in argv\n' >&2
      exit 46
      ;;
  esac
fi
if [ -n "${CAPTURE_FILE:-}" ]; then
  cat >"$CAPTURE_FILE"
else
  cat >/dev/null
fi
printf 'FAKE_CODEX_OK\n'
SH
chmod +x "$fake_bin/codex"

cat >"$fake_bin/claude" <<'SH'
#!/usr/bin/env bash
orig_args=$*
found_print=0
found_input=0
found_model=0
found_system=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -p|--print) found_print=1 ;;
    --input-format)
      [ "${2:-}" = "text" ] && found_input=1
      shift
      ;;
    --model)
      [ "${2:-}" = "${EXPECT_CLAUDE_MODEL:-opus}" ] && found_model=1
      shift
      ;;
    --append-system-prompt)
      [ -n "${2:-}" ] && found_system=1
      shift
      ;;
  esac
  shift
done
if [ "$found_print" -ne 1 ] || [ "$found_input" -ne 1 ] \
  || [ "$found_model" -ne 1 ] || [ "$found_system" -ne 1 ]; then
  printf 'bad claude args: %s\n' "$orig_args" >&2
  exit 43
fi
if [ -n "${FORBIDDEN_ARG_TEXT:-}" ]; then
  case "$orig_args" in
    *"$FORBIDDEN_ARG_TEXT"*)
      printf 'private prompt text appeared in argv\n' >&2
      exit 46
      ;;
  esac
fi
if [ -n "${CAPTURE_FILE:-}" ]; then
  cat >"$CAPTURE_FILE"
else
  cat >/dev/null
fi
printf 'FAKE_CLAUDE_OK\n'
SH
chmod +x "$fake_bin/claude"

advisor_path="$fake_bin:/opt/homebrew/bin:/usr/bin:/bin"
exact_id=11111111-1111-1111-1111-111111111111
other_id=22222222-2222-2222-2222-222222222222
exact_rollout="$sessions/rollout-2026-07-10T00-00-00-${exact_id}.jsonl"
other_rollout="$sessions/rollout-2026-07-10T00-00-01-${other_id}.jsonl"

cat >"$exact_rollout" <<'JSONL'
{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"01-user-private-marker"}]}}
{"type":"response_item","payload":{"type":"function_call","name":"read_data","arguments":"{\"key\":\"02-function-call\"}"}}
{"type":"response_item","payload":{"type":"function_call_output","output":{"result":"03-object-output"}}}
{"type":"response_item","payload":{"type":"custom_tool_call","name":"custom_runner","input":"04-custom-input"}}
{"type":"response_item","payload":{"type":"custom_tool_call_output","output":"05-string-output"}}
{"type":"response_item","payload":{"type":"custom_tool_call_output","output":[{"type":"input_text","text":"06-array-output"}]}}
{"type":"response_item","payload":{"type":"agent_message","author":"worker-a","recipient":"root","content":[{"type":"output_text","text":"07-response-agent-message"}]}}
{"type":"event_msg","payload":{"type":"agent_message","message":"08-event-agent-message"}}
{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"09-assistant"}]}}
JSONL
cat >"$other_rollout" <<'JSONL'
{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"WRONG-SESSION"}]}}
JSONL
touch -t 202607100101 "$exact_rollout"
touch -t 202607100102 "$other_rollout"

capture="$tmp/exact.prompt"
out=$(PATH="$advisor_path" CODEX_HOME="$home" CODEX_THREAD_ID="$exact_id" \
  CAPTURE_FILE="$capture" FORBIDDEN_ARG_TEXT=01-user-private-marker \
  bash "$repo/scripts/advisor.sh" "exact focus")
case "$out" in *FAKE_CODEX_OK*) ;; *) printf 'codex helper failed:\n%s\n' "$out" >&2; exit 1 ;; esac
for marker in 01-user-private-marker 02-function-call 03-object-output 04-custom-input \
  05-string-output 06-array-output 07-response-agent-message 08-event-agent-message 09-assistant; do
  grep -q "$marker" "$capture"
done
grep -q '\[AGENT MESSAGE worker-a -> root\]' "$capture"
if grep -q 'WRONG-SESSION' "$capture"; then
  printf 'exact-thread selection included another rollout\n' >&2
  exit 1
fi
previous=0
for marker in 01-user-private-marker 02-function-call 03-object-output 04-custom-input \
  05-string-output 06-array-output 07-response-agent-message 08-event-agent-message 09-assistant; do
  current=$(grep -n "$marker" "$capture" | head -n 1 | cut -d: -f1)
  if [ "$current" -le "$previous" ]; then
    printf 'transcript chronology is wrong at %s\n' "$marker" >&2
    exit 1
  fi
  previous=$current
done
printf 'ok - exact rollout renders all event types chronologically via stdin\n'

capture="$tmp/recent.prompt"
stderr="$tmp/recent.err"
PATH="$advisor_path" CODEX_HOME="$home" CODEX_THREAD_ID='' CAPTURE_FILE="$capture" \
  bash "$repo/scripts/advisor.sh" "recent focus" >"$tmp/recent.out" 2>"$stderr"
grep -q 'WRONG-SESSION' "$capture"
grep -q 'most recently modified rollout' "$stderr"
printf 'ok - unset thread id warns and selects most-recent rollout\n'

capture="$tmp/missing.prompt"
stderr="$tmp/missing.err"
PATH="$advisor_path" CODEX_HOME="$home" CODEX_THREAD_ID=99999999-9999-9999-9999-999999999999 \
  CAPTURE_FILE="$capture" bash "$repo/scripts/advisor.sh" "focus only" >"$tmp/missing.out" 2>"$stderr"
grep -q 'another session will not be used' "$stderr"
grep -q 'focus only' "$capture"
if grep -Eq '01-user-private-marker|WRONG-SESSION' "$capture"; then
  printf 'missing exact thread fell back to another rollout\n' >&2
  exit 1
fi
set +e
PATH="$advisor_path" CODEX_HOME="$home" CODEX_THREAD_ID=99999999-9999-9999-9999-999999999999 \
  bash "$repo/scripts/advisor.sh" >"$tmp/missing-no-focus.out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  printf 'missing exact thread without focus unexpectedly succeeded\n' >&2
  exit 1
fi
printf 'ok - missing exact thread never crosses sessions\n'

malformed_id=33333333-3333-3333-3333-333333333333
printf '%s\n' '{"type":"response_item","payload":' >"$sessions/rollout-${malformed_id}.jsonl"
set +e
PATH="$advisor_path" CODEX_HOME="$home" CODEX_THREAD_ID="$malformed_id" \
  bash "$repo/scripts/advisor.sh" "must not degrade" >"$tmp/malformed.out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 0 ] || ! grep -q 'failed to parse or render' "$tmp/malformed.out"; then
  printf 'malformed rollout did not fail clearly\n' >&2
  cat "$tmp/malformed.out" >&2
  exit 1
fi
printf 'ok - malformed rollout fails instead of degrading\n'

nojq="$tmp/nojq"
mkdir -p "$nojq"
cp "$fake_bin/codex" "$nojq/codex"
set +e
PATH="$nojq" CODEX_HOME="$home" CODEX_THREAD_ID="$exact_id" \
  /bin/bash "$repo/scripts/advisor.sh" "must not send raw json" >"$tmp/nojq.out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 0 ] || ! grep -q "'jq' not found" "$tmp/nojq.out"; then
  printf 'jq-missing rollout did not fail clearly\n' >&2
  cat "$tmp/nojq.out" >&2
  exit 1
fi
printf 'ok - jq is required when a rollout exists\n'

large_id=44444444-4444-4444-4444-444444444444
large_rollout="$sessions/rollout-${large_id}.jsonl"
{
  printf '%s' '{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"EARLY-CAPPED-MARKER-'
  LC_ALL=C dd if=/dev/zero bs=100500 count=1 2>/dev/null | tr '\0' x
  printf '%s\n' '-RECENT-CAP-MARKER"}]}}'
} >"$large_rollout"
capture="$tmp/capped.prompt"
PATH="$advisor_path" CODEX_HOME="$home" CODEX_THREAD_ID="$large_id" CAPTURE_FILE="$capture" \
  bash "$repo/scripts/advisor.sh" "cap focus" >"$tmp/capped.out"
grep -q '\.\.\.\[earlier transcript truncated\]\.\.\.' "$capture"
grep -q 'RECENT-CAP-MARKER' "$capture"
if grep -q 'EARLY-CAPPED-MARKER' "$capture"; then
  printf 'old transcript content survived the recent-character cap\n' >&2
  exit 1
fi
printf 'ok - transcript keeps the most recent 100k characters\n'

empty_home="$tmp/empty-home"
capture="$tmp/default-model.prompt"
out=$(PATH="$advisor_path" CODEX_HOME="$empty_home" CODEX_THREAD_ID='' \
  CAPTURE_FILE="$capture" bash "$repo/scripts/advisor.sh" "default model focus")
case "$out" in *FAKE_CODEX_OK*) ;; *) printf 'codex default model failed\n' >&2; exit 1 ;; esac
printf 'ok - codex backend defaults to gpt-5.6-sol with xhigh effort\n'

capture="$tmp/model.prompt"
out=$(PATH="$advisor_path" CODEX_HOME="$empty_home" CODEX_THREAD_ID='' MIXO_ADVISOR_CODEX_MODEL=gpt-test \
  MIXO_ADVISOR_CODEX_EFFORT=high EXPECT_CODEX_MODEL=gpt-test EXPECT_CODEX_EFFORT=high \
  CAPTURE_FILE="$capture" bash "$repo/scripts/advisor.sh" "model focus")
case "$out" in *FAKE_CODEX_OK*) ;; *) printf 'codex model override failed\n' >&2; exit 1 ;; esac
grep -q 'model focus' "$capture"
printf 'ok - codex backend preserves model and effort overrides\n'

capture="$tmp/claude.prompt"
out=$(PATH="$advisor_path" CODEX_HOME="$empty_home" CODEX_THREAD_ID='' MIXO_ADVISOR_BACKEND=claude \
  MIXO_ADVISOR_CLAUDE_MODEL=sonnet MIXO_ADVISOR_CODEX_MODEL=gpt-should-not \
  MIXO_ADVISOR_CODEX_EFFORT=low EXPECT_CLAUDE_MODEL=sonnet CAPTURE_FILE="$capture" \
  FORBIDDEN_ARG_TEXT=gpt-should-not bash "$repo/scripts/advisor.sh" "claude-private-marker")
case "$out" in *FAKE_CLAUDE_OK*) ;; *) printf 'claude advisor failed\n' >&2; exit 1 ;; esac
grep -q 'claude-private-marker' "$capture"
printf 'ok - claude backend preserves model selection, uses stdin, and ignores Codex options\n'

set +e
PATH="$advisor_path" CODEX_HOME="$empty_home" CODEX_THREAD_ID='' MIXO_ADVISOR_BACKEND=bogus \
  bash "$repo/scripts/advisor.sh" "focus only" >"$tmp/invalid.out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  printf 'invalid advisor backend unexpectedly succeeded\n' >&2
  exit 1
fi
printf 'ok - invalid advisor backend rejected\n'
