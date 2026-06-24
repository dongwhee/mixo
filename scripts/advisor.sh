#!/usr/bin/env bash
#
# mixo-advisor.sh - external/manual advisor helper for mixo.
#
# The default mixo checkpoint path is the built-in Codex `advisor` subagent.
# This helper remains available for external/manual transcript-aware advice and
# for sessions launched with MIXO_ADVISOR_BACKEND=claude (or
# `mixo --advisor claude`). It renders the current Codex rollout, appends an
# optional focus question, and asks the selected external helper backend for
# concise advice. Direct/manual use can still select the Codex helper backend.
#
# Usage:
#   bash scripts/advisor.sh ["<optional focus question>"]
#
# Settings:
#   MIXO_ADVISOR_BACKEND       codex (default) | claude
#   MIXO_ADVISOR_CODEX_MODEL   optional codex -m override for the advisor
#   MIXO_ADVISOR_CODEX_EFFORT  default: xhigh
#   MIXO_ADVISOR_CLAUDE_MODEL  default: opus
#
# Graceful failure:
#   - selected CLI missing      -> clear message, exit 1.
#   - transcript not found      -> advise from the focus arg alone.
#   - no transcript AND no focus -> clear message, exit 1.

set -uo pipefail

FOCUS="${1:-}"
BACKEND="${MIXO_ADVISOR_BACKEND:-${MIXO_ADVISOR:-codex}}"
CODEX_EFFORT="${MIXO_ADVISOR_CODEX_EFFORT:-xhigh}"
CODEX_MODEL="${MIXO_ADVISOR_CODEX_MODEL:-}"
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
fi
# Fallback: most-recently-modified rollout (less reliable under concurrency).
if [ -z "$rollout" ]; then
  for candidate in "$SESS"/*/*/*/rollout-*.jsonl; do
    [ -f "$candidate" ] || continue
    if [ -z "$rollout" ] || [ "$candidate" -nt "$rollout" ]; then
      rollout="$candidate"
    fi
  done
fi

# ---- render the transcript --------------------------------------------------

transcript=""
if [ -n "$rollout" ] && [ -f "$rollout" ]; then
  if command -v jq >/dev/null 2>&1; then
    transcript=$(jq -r '
      select(.type=="response_item") | .payload as $p |
      if $p.type=="message" then
        ($p.role // "?") as $role |
        ($p.content // [] | map(.text // "") | join("")) as $text |
        if ($text|length) > 0 then "[" + ($role|ascii_upcase) + "]\n" + $text + "\n" else empty end
      elif $p.type=="function_call" then
        "[TOOL CALL] " + ($p.name // "?") + " " + ($p.arguments // "" | tostring) + "\n"
      elif $p.type=="custom_tool_call" then
        "[TOOL CALL] " + ($p.name // "?") + " " + ($p.input // "" | tostring) + "\n"
      elif $p.type=="function_call_output" then
        "[TOOL OUTPUT] " + ($p.output // "" | tostring) + "\n"
      else empty end
    ' "$rollout" 2>/dev/null)
  else
    echo "mixo-advisor: 'jq' not found - sending the raw rollout (less readable)." >&2
    transcript=$(cat "$rollout")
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
  if [ -n "$CODEX_MODEL" ]; then
    args+=(-m "$CODEX_MODEL")
  fi

  codex "${args[@]}" "${ADVISOR_SYSTEM}

${prompt}"
}

consult_claude() {
  if ! command -v claude >/dev/null 2>&1; then
    echo "mixo-advisor: 'claude' not found on PATH - cannot consult the Claude advisor." >&2
    echo "             Install the Claude CLI or use MIXO_ADVISOR_BACKEND=codex for manual helper use." >&2
    exit 1
  fi

  claude -p "$prompt" --model "$CLAUDE_MODEL" --append-system-prompt "$ADVISOR_SYSTEM"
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
