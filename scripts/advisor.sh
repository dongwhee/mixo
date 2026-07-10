#!/usr/bin/env bash
#
# mixo-advisor.sh - external/manual advisor helper for mixo.
#
# The default mixo checkpoint path is the built-in Codex `advisor` subagent.
# This helper remains available for external/manual transcript-aware advice and
# for sessions launched with MIXO_ADVISOR_BACKEND=claude (or
# `mixo --advisor claude`). It renders the exact Codex rollout when a thread id
# is available (otherwise warns and uses the most recent rollout), appends an
# optional focus question, keeps the most recent 100k transcript characters,
# and sends the prompt over stdin to the selected helper backend. Direct/manual
# use can still select the Codex helper backend. Transcript contents may include
# private prompts, repository data, and tool outputs.
#
# Usage:
#   bash scripts/advisor.sh ["<optional focus question>"]
#
# Settings:
#   MIXO_ADVISOR_BACKEND       codex (default) | claude
#   MIXO_ADVISOR_CODEX_MODEL   default: gpt-5.6-sol
#   MIXO_ADVISOR_CODEX_EFFORT  default: xhigh
#   MIXO_ADVISOR_CLAUDE_MODEL  default: opus
#
# Graceful failure:
#   - selected CLI missing       -> clear message, exit 1.
#   - exact transcript not found -> advise from focus alone, never another session.
#   - malformed/unrenderable transcript -> clear message, exit 1.
#   - no transcript AND no focus -> clear message, exit 1.

set -uo pipefail

FOCUS="${1:-}"
BACKEND="${MIXO_ADVISOR_BACKEND:-${MIXO_ADVISOR:-codex}}"
CODEX_EFFORT="${MIXO_ADVISOR_CODEX_EFFORT:-xhigh}"
CODEX_MODEL="${MIXO_ADVISOR_CODEX_MODEL:-gpt-5.6-sol}"
CLAUDE_MODEL="${MIXO_ADVISOR_CLAUDE_MODEL:-opus}"
CHAR_CAP=100000

CODEX_HOME="${CODEX_HOME:-$HOME/.mixo/home}"
SESS="$CODEX_HOME/sessions"

ADVISOR_SYSTEM='You are a STRONGER, INDEPENDENT reviewer consulted by a codex orchestrator. You see its full conversation transcript below (an automated render of the codex session rollout: user/assistant turns and tool calls). You are not the orchestrator and you did not do this work; review it from the outside.

Give pointed, concise advice on the approach, risks, and correctness. Flag wrong assumptions, missing edge cases, and anything that looks like it will fail or has already gone wrong. If the plan is sound, say so briefly and name the one or two things that most deserve attention. Do not rewrite the work; advise. You are consulted at three moments: before committing to an approach, when stuck, and before declaring done. Calibrate for that moment and catch the expensive mistake before it is made. Keep it tight.'

# ---- backend selection ------------------------------------------------------

case "$BACKEND" in
  codex|claude) ;;
  *)
    echo "mixo-advisor: invalid MIXO_ADVISOR_BACKEND '$BACKEND' (expected: codex or claude)." >&2
    exit 1
    ;;
esac

# ---- locate the current rollout ---------------------------------------------

rollout=""
if [ -n "${CODEX_THREAD_ID:-}" ]; then
  for candidate in "$SESS"/*/*/*/rollout-*"${CODEX_THREAD_ID}".jsonl; do
    [ -f "$candidate" ] || continue
    rollout="$candidate"
    break
  done
  if [ -z "$rollout" ]; then
    echo "mixo-advisor: no rollout found for CODEX_THREAD_ID '$CODEX_THREAD_ID'; another session will not be used." >&2
  fi
else
  # Without an exact thread id, recency is the only available selection signal.
  # Warn because this is less reliable when several sessions run concurrently.
  for candidate in "$SESS"/*/*/*/rollout-*.jsonl; do
    [ -f "$candidate" ] || continue
    if [ -z "$rollout" ] || [ "$candidate" -nt "$rollout" ]; then
      rollout="$candidate"
    fi
  done
  if [ -n "$rollout" ]; then
    echo "mixo-advisor: CODEX_THREAD_ID is unset; using the most recently modified rollout." >&2
  fi
fi

# ---- render the transcript --------------------------------------------------

transcript=""
if [ -n "$rollout" ] && [ -f "$rollout" ]; then
  if ! command -v jq >/dev/null 2>&1; then
    echo "mixo-advisor: 'jq' not found - cannot safely render rollout JSONL." >&2
    exit 1
  fi
  if ! transcript=$(jq -r '
    def scalar_or_json:
      if . == null then ""
      elif type == "string" then .
      else tojson
      end;
    def content_text:
      if type == "array" then
        map(
          if type == "string" then .
          elif .text? != null then .text
          elif .input_text? != null then .input_text
          elif .output_text? != null then .output_text
          else tojson
          end
        ) | join("")
      else scalar_or_json
      end;

    if .type == "response_item" then
      .payload as $p |
      if $p.type == "message" then
        ($p.role // "unknown" | tostring | ascii_upcase) as $role |
        ($p.content // [] | content_text) as $text |
        if ($text | length) > 0 then "[" + $role + "]\n" + $text + "\n" else empty end
      elif $p.type == "agent_message" then
        ($p.author // "unknown" | tostring) as $author |
        ($p.recipient // "unknown" | tostring) as $recipient |
        ($p.content // [] | content_text) as $text |
        if ($text | length) > 0 then
          "[AGENT MESSAGE " + $author + " -> " + $recipient + "]\n" + $text + "\n"
        else empty
        end
      elif $p.type == "function_call" then
        "[FUNCTION CALL] " + ($p.name // "unknown" | tostring) + " " + ($p.arguments | scalar_or_json) + "\n"
      elif $p.type == "custom_tool_call" then
        "[CUSTOM TOOL CALL] " + ($p.name // "unknown" | tostring) + " " + ($p.input | scalar_or_json) + "\n"
      elif $p.type == "function_call_output" then
        "[FUNCTION OUTPUT] " + ($p.output | scalar_or_json) + "\n"
      elif $p.type == "custom_tool_call_output" then
        "[CUSTOM TOOL OUTPUT] " + ($p.output | scalar_or_json) + "\n"
      else empty
      end
    elif .type == "event_msg" and .payload.type == "agent_message" then
      (.payload.message // "" | scalar_or_json) as $message |
      if ($message | length) > 0 then "[AGENT MESSAGE]\n" + $message + "\n" else empty end
    else empty
    end
  ' "$rollout" 2>/dev/null); then
    echo "mixo-advisor: failed to parse or render rollout '$rollout'; refusing to send a partial transcript." >&2
    exit 1
  fi
fi

# Cap to the most recent CHAR_CAP chars so a huge session still fits.
if [ -n "$transcript" ]; then
  len=${#transcript}
  if [ "$len" -gt "$CHAR_CAP" ]; then
    transcript="...[earlier transcript truncated]...
${transcript: -$CHAR_CAP}"
  fi
fi

# ---- assemble the prompt ----------------------------------------------------

if [ -z "$transcript" ] && [ -z "$FOCUS" ]; then
  echo "mixo-advisor: no transcript found (looked in $SESS) and no focus question given - nothing to advise on." >&2
  exit 1
fi

prompt=""
if [ -n "$transcript" ]; then
  prompt="=== CODEX ORCHESTRATOR TRANSCRIPT (most recent turns) ===
${transcript}
"
else
  echo "mixo-advisor: transcript not found - advising from the focus question alone." >&2
fi

if [ -n "$FOCUS" ]; then
  prompt="${prompt}
=== FOCUS (what the orchestrator is about to do / is stuck on) ===
${FOCUS}
"
fi

prompt="${prompt}
=== YOUR TASK ===
Review the above and give your advice."

# ---- consult selected backend ----------------------------------------------

consult_codex() {
  if ! command -v codex >/dev/null 2>&1; then
    echo "mixo-advisor: 'codex' not found on PATH - cannot consult the Codex helper backend." >&2
    exit 1
  fi

  local args
  args=(
    --ask-for-approval never
    exec
    --ignore-user-config
    --ephemeral
    --skip-git-repo-check
    --sandbox read-only
    -c "model_reasoning_effort=\"$CODEX_EFFORT\""
  )
  args+=(-m "$CODEX_MODEL")

  # Keep the potentially large/private transcript out of the process argv.
  printf '%s\n\n%s\n' "$ADVISOR_SYSTEM" "$prompt" | codex "${args[@]}" -
}

consult_claude() {
  if ! command -v claude >/dev/null 2>&1; then
    echo "mixo-advisor: 'claude' not found on PATH - cannot consult the Claude advisor." >&2
    echo "             Install the Claude CLI or use MIXO_ADVISOR_BACKEND=codex for manual helper use." >&2
    exit 1
  fi

  # Claude print mode accepts text input on stdin when no prompt arg is given.
  printf '%s\n' "$prompt" | claude -p --input-format text --model "$CLAUDE_MODEL" --append-system-prompt "$ADVISOR_SYSTEM"
}

case "$BACKEND" in
  codex)
    consult_codex
    ;;
  claude)
    consult_claude
    ;;
esac
rc=$?
if [ "$rc" -ne 0 ]; then
  echo "mixo-advisor: $BACKEND advisor failed (exit $rc). If you are inside the mixo sandbox, the orchestrator permission profile must enable network access." >&2
  exit "$rc"
fi
