#!/usr/bin/env bash
#
# guard.sh — PreToolUse hook for mixo's plan-only orchestrator on the
# OpenAI Codex CLI.
#
# Blocks source/config edits by the MAIN/ROOT orchestrator agent while allowing
# explicit docs-format extension exemptions and write-capable SUBAGENTS
# (workers) to edit — delegation is the whole point.
#
# How we tell them apart (verified by clean-room experiment on codex v0.139.0):
# a subagent's PreToolUse payload carries a top-level "agent_id" (and
# "agent_type", e.g. "worker"); the ROOT agent's payload has neither. Both may
# share a session_id, so session_id is NOT a usable discriminator — "agent_id"
# is.
#
# Typed (read-only) sub-agents — agent_type enforcement (codex v0.140.0):
# a custom-typed spawn (spawn_agent(agent_type="<name>")) routes to a TOML at
# $CODEX_HOME/agents/<name>.toml and the PreToolUse payload carries that CUSTOM
# "agent_type" (e.g. "code-investigator"); a default spawn carries "worker".
# We use this to enforce per-ROLE source-edit behavior. Subagents inherit the
# parent runtime sandbox, so source-edit control is the apply_patch guard plus
# role rules, not OS read-only. For a sub-agent whose agent_type is in
# READONLY_ROLES below we DENY apply_patch. git-runner is included here because
# it may do git metadata operations via shell when explicitly requested, but it
# must not source-edit.
# All other sub-agent types (worker, implementer-medium, implementer-xhigh,
# legacy implementer, …) keep editing as before.
#
# Differences vs the Claude Code original:
#   * Codex's write/edit tool is "apply_patch", not Edit/Write/NotebookEdit.
#     Wire this hook with matcher "apply_patch|exec_command".
#   * apply_patch's tool_input is NOT {"file_path": "..."}. It is
#       {"command": "*** Begin Patch\n*** Update File: <path>\n...*** End Patch\n"}
#     i.e. a textual patch that may touch MULTIPLE files via these directives:
#       "*** Add File: <path>", "*** Update File: <path>",
#       "*** Delete File: <path>", and "*** Move to: <path>" (rename target).
#     We extract ALL target paths and, for the root agent, allow only when
#     EVERY path is exempt. Any non-exempt path — or a patch we cannot parse a
#     path out of — is denied (parse-failure defaults to the safe side, like the
#     original's no-jq degradation).
#
# Exemption: the root orchestrator IS allowed to write (a) docs-format files by
# extension: .md, .mdx, .rst, or .adoc. This intentionally includes functional
# Markdown such as prompts. It may also write (b) plan docs under any
# ".mixo/plans/" segment, and (c) memory docs under a
# ".claude/projects/*/memory/" segment. Paths are resolved lexically against
# "cwd" (no filesystem access — works for not-yet-created files), with any
# ".." traversal rejected. Threat model is the model drifting from plan-only
# discipline, not a hostile attacker, so pure-string normalization is enough.
#
# The root orchestrator profile allows workspace and .git writes because
# subagents inherit the parent runtime sandbox. This hook adds apply_patch
# routing rules and shell-write heuristics for source-edit control.
#
# exit 0 = allow, exit 2 = block (message on stderr). Verified: exit 2 blocks
# the apply_patch call and the file is left unchanged.

input=$(cat)

# Read-only/source-edit-denied sub-agent roles (by agent_type). apply_patch by
# any of these is DENIED. git-runner can still perform git metadata operations
# via shell when explicitly requested; it just must not source-edit via
# apply_patch.
# Easily extended: add the agent's `name`/agent_type here.
READONLY_ROLES="code-investigator web-researcher git-runner lightweight-runner advisor"

if ! command -v jq >/dev/null 2>&1; then
  # Without jq we cannot reliably parse the patch body to extract paths, so we
  # degrade to "allow subagents, block root" with no path exemption (safe default).
  # NOTE: role-based read-only is also NOT enforced in this degraded path (we
  # cannot read agent_type without jq); a read-only sub-agent's edit is allowed.
  if printf '%s' "$input" | grep -q '"agent_id"'; then
    exit 0   # subagent (best-effort) -> allow (role read-only not enforced w/o jq)
  fi
  echo "mixo: orchestrator is plan-only for source edits — delegate source edits to a write-capable implementer role. (jq not found: doc/plan/memory-path exemption disabled.)" >&2
  exit 2
fi

is_readonly_role() {
  local candidate="$1" role
  for role in $READONLY_ROLES; do
    [ "$candidate" = "$role" ] && return 0
  done
  return 1
}

is_exempt() {
  # $1 = a single target path. Returns 0 (exempt) or 1 (not exempt).
  local file_path="$1" abs
  [ -n "$cwd" ] || return 1
  case "$file_path" in
    /*) abs="$file_path" ;;
    *)  abs="$cwd/$file_path" ;;
  esac
  # Reject any ".." traversal (lexical — no filesystem access needed).
  case "$abs" in
    */../*|*/..) return 1 ;;
  esac
  case "$abs" in
    *.md|*.mdx|*.rst|*.adoc) return 0 ;;        # docs-format file -> exempt
    */.mixo/plans/*) return 0 ;;                # plan doc -> exempt
    */.claude/projects/*/memory/*) return 0 ;;  # memory doc -> exempt
  esac
  return 1
}

handle_apply_patch() {
  local paths p

  if [ -n "$agent_id" ]; then
    # Per-role read-only: deny apply_patch for any read-only agent_type.
    if is_readonly_role "$agent_type"; then
      echo "mixo: agent_type '$agent_type' is a READ-ONLY role — it must not edit files (apply_patch denied). Report findings/conclusions only; the root must route edits to a write-capable implementer role." >&2
      exit 2
    fi
    exit 0   # write-capable subagent -> allow
  fi

  # Root orchestrator: allow only if EVERY target path in the patch is exempt.
  # Extract all target paths from the patch directives.
  # Lines look like: "*** Update File: some/path.txt" (also Add/Delete/Move to).
  paths=$(printf '%s\n' "$patch" \
    | sed -n -E 's/^\*\*\* (Add|Update|Delete) File: (.*)$/\2/p; s/^\*\*\* Move to: (.*)$/\1/p')

  # No parseable path -> deny (safe default).
  if [ -z "$paths" ]; then
    echo "mixo: orchestrator is plan-only for source edits and could not verify the apply_patch target — delegate source edits to a write-capable implementer role." >&2
    exit 2
  fi

  # Every path must be exempt; any non-exempt path -> deny the whole patch.
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if ! is_exempt "$p"; then
      echo "mixo: orchestrator is plan-only for source edits — delegate source/config edits to a write-capable implementer role. Exceptions: docs-format files by extension (.md, .mdx, .rst, .adoc), plan docs under .mixo/plans/, and memory docs under .claude/projects/<proj>/memory/ are editable directly with apply_patch." >&2
      exit 2
    fi
  done <<EOF
$paths
EOF

  exit 0   # all target paths exempt -> allow
}

is_shell_write_like() {
  local cmd="$1" cleaned

  # Allow common read-probe stderr/stdout redirects to /dev/null, then flag
  # remaining shell redirection/heredoc writes.
  cleaned=$(printf '%s\n' "$cmd" \
    | sed -E 's/[0-9]*>>?[[:space:]]*\/dev\/null//g; s/[0-9]*>&[0-9]+//g')
  printf '%s\n' "$cleaned" | grep -Eq '(^|[^0-9])>>?[[:space:]]*[^&[:space:]]|<<' && return 0

  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])(sed[[:space:]][^;|&]*(-i|--in-place)|perl[[:space:]][^;|&]*-[^;|&]*i|tee([[:space:]]|$)|patch([[:space:]]|$)|git[[:space:]]+apply([[:space:]]|$)|ed([[:space:]]|$)|ex([[:space:]]|$)|touch([[:space:]]|$)|mkdir([[:space:]]|$)|rm([[:space:]]|$)|mv([[:space:]]|$)|cp([[:space:]]|$)|install([[:space:]]|$)|truncate([[:space:]]|$)|ln([[:space:]]|$)|chmod([[:space:]]|$)|chown([[:space:]]|$)|rsync([[:space:]]|$))'
}

is_destructive_git_like() {
  local cmd="$1"
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])git[[:space:]][^;|&]*reset[[:space:]][^;|&]*--hard([[:space:]]|$)' && return 0
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])git[[:space:]][^;|&]*push[[:space:]][^;|&]*(--force|--force-with-lease|[[:space:]]-f([[:space:]]|$))' && return 0
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])git[[:space:]][^;|&]*push[[:space:]][^;|&]*(--delete|:[^[:space:];|&]+)' && return 0
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])git[[:space:]]+branch[[:space:]][^;|&]*(-D|-d|--delete([[:space:]][^;|&]*--force)?)' && return 0
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])git[[:space:]]+tag[[:space:]][^;|&]*(-d|--delete)' && return 0
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])git[[:space:]]+(rebase|filter-branch)([[:space:]]|$)' && return 0
  return 1
}

is_plan_mkdir_exception() {
  local cmd="$1"
  printf '%s\n' "$cmd" | grep -Eq '^[[:space:]]*mkdir[[:space:]]+-p[[:space:]]+(\./)?\.mixo/plans(/archive)?[[:space:]]*$'
}

handle_exec_command() {
  if is_destructive_git_like "$shell_cmd"; then
    echo "mixo: destructive git command denied by guard — use a non-destructive alternative or ask the user for a safer workflow." >&2
    exit 2
  fi

  # Source-edit control for root and read-only roles. Write-capable implementers
  # can still run build/test commands that create ordinary tool artifacts.
  if [ -z "$agent_id" ] || is_readonly_role "$agent_type"; then
    if [ -z "$agent_id" ] && is_plan_mkdir_exception "$shell_cmd"; then
      exit 0
    fi
    if is_shell_write_like "$shell_cmd"; then
      echo "mixo: shell command looks like a direct file edit. Root/read-only roles must delegate edits to a write-capable implementer role via apply_patch." >&2
      exit 2
    fi
  fi

  exit 0
}

# Subagent? agent_id present and non-empty.
agent_id=$(printf '%s' "$input" | jq -r '.agent_id // empty')
agent_type=$(printf '%s' "$input" | jq -r '.agent_type // empty')
tool_name=$(printf '%s' "$input" | jq -r '.tool_name // .tool // .name // empty')
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
patch=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
shell_cmd=$(printf '%s' "$input" | jq -r '.tool_input.cmd // empty')

is_patch_tool=0
case "$tool_name" in
  apply_patch) is_patch_tool=1 ;;
esac
case "$patch" in
  "*** Begin Patch"*) is_patch_tool=1 ;;
esac

if [ "$is_patch_tool" -eq 1 ]; then
  handle_apply_patch
fi

if [ -z "$shell_cmd" ] && [ "$tool_name" = "exec_command" ]; then
  shell_cmd="$patch"
fi

if [ -n "$shell_cmd" ]; then
  handle_exec_command
fi

exit 0
