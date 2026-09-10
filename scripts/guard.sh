#!/usr/bin/env bash
#
# guard.sh — mode-aware PreToolUse hook for mixo on the OpenAI Codex CLI.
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
# Typed sub-agents — agent_type enforcement (codex v0.140.0):
# a custom-typed spawn (spawn_agent(agent_type="<name>")) routes to a TOML at
# $CODEX_HOME/agents/<name>.toml and the PreToolUse payload carries that CUSTOM
# "agent_type" (e.g. "code-investigator"). Depending on the Codex runtime, an
# untyped/fallback delegated worker may carry "worker" or "default". We use this
# to enforce per-ROLE source-edit behavior when the typed value is preserved.
# `default` is necessarily write-capable compatibility, not a read-only type.
# Subagents inherit the
# parent runtime sandbox, so source-edit control is the guard plus role rules,
# not OS read-only. Only explicitly write-capable sub-agent types may edit.
#
# Differences vs the Claude Code original:
#   * Codex's write/edit tool is "apply_patch", not Edit/Write/NotebookEdit.
#     Wire this hook with matcher "apply_patch|exec_command|write_stdin".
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
# routing rules and shell-write heuristics for source-edit control. For root and
# non-write-capable roles, write_stdin permits polling and Ctrl-C/Ctrl-D only.
# This is a workflow guardrail, not a hostile-input sandbox or full shell parser.
#
# exit 0 = allow, exit 2 = block (message on stderr). Verified: exit 2 blocks
# the apply_patch call and the file is left unchanged.

input=$(cat)

# Explicit allowlist. `default` is the built-in delegated worker type emitted
# by some Codex runtimes; named read-only and unknown roles are intentionally
# absent and therefore cannot edit.
WRITE_CAPABLE_ROLES="default worker implementer implementer-medium implementer-xhigh"

MIXO_MODE=${MIXO_MODE:-lean}
case "$MIXO_MODE" in
  lean|orchestrate) ;;
  *)
    echo "mixo: guard received invalid MIXO_MODE '$MIXO_MODE'; denying the tool call (fail closed)." >&2
    exit 2 ;;
esac

if ! command -v jq >/dev/null 2>&1; then
  echo "mixo: guard cannot validate the hook payload because jq is not installed; denying the tool call (fail closed)." >&2
  exit 2
fi

if ! printf '%s' "$input" | jq -e '
  def tool_name: (.tool_name // .tool // .name);
  type == "object"
  and (tool_name | type == "string" and length > 0)
  and (.tool_input | type == "object")
  and ((has("agent_id") | not) or (.agent_id | type == "string" and length > 0))
  and ((has("agent_type") | not) or (.agent_type | type == "string" and length > 0))
  and (
    if tool_name == "apply_patch" then
      (.cwd | type == "string" and length > 0)
      and (.tool_input.command | type == "string")
    elif tool_name == "exec_command" then
      ((.tool_input.cmd // .tool_input.command) | type == "string" and length > 0)
    elif tool_name == "write_stdin" then
      (.tool_input.chars | type == "string")
      and (.tool_input.session_id | type == "number" and floor == . and . >= 0)
    else false
    end
  )
' >/dev/null 2>&1; then
  echo "mixo: guard received malformed or incomplete monitored hook payload; denying the tool call (fail closed)." >&2
  exit 2
fi

if ! agent_id=$(printf '%s' "$input" | jq -r '.agent_id // empty'); then
  echo "mixo: guard failed to read agent_id from the hook payload; denying the tool call (fail closed)." >&2
  exit 2
fi
if ! agent_type=$(printf '%s' "$input" | jq -r '.agent_type // empty'); then
  echo "mixo: guard failed to read agent_type from the hook payload; denying the tool call (fail closed)." >&2
  exit 2
fi
if ! tool_name=$(printf '%s' "$input" | jq -r '.tool_name // .tool // .name'); then
  echo "mixo: guard failed to read tool_name from the hook payload; denying the tool call (fail closed)." >&2
  exit 2
fi
if ! cwd=$(printf '%s' "$input" | jq -r '.cwd // empty'); then
  echo "mixo: guard failed to read cwd from the hook payload; denying the tool call (fail closed)." >&2
  exit 2
fi
if ! patch=$(printf '%s' "$input" | jq -r '.tool_input.command // empty'); then
  echo "mixo: guard failed to read the patch command from the hook payload; denying the tool call (fail closed)." >&2
  exit 2
fi
if ! shell_cmd=$(printf '%s' "$input" | jq -r '.tool_input.cmd // empty'); then
  echo "mixo: guard failed to read the shell command from the hook payload; denying the tool call (fail closed)." >&2
  exit 2
fi

is_write_capable_role() {
  local candidate="$1" role
  for role in $WRITE_CAPABLE_ROLES; do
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
    if is_write_capable_role "$agent_type"; then
      exit 0
    fi
    echo "mixo: agent_type '${agent_type:-<missing>}' is not an explicitly write-capable role — apply_patch denied. Route edits to worker, implementer, implementer-medium, or implementer-xhigh." >&2
    exit 2
  fi

  if [ "$MIXO_MODE" = "lean" ]; then
    exit 0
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
  printf '%s\n' "$cleaned" | grep -Eq '(^|[^>])([0-9]+)?>>?[[:space:]]*[^&[:space:]]|<<' && return 0

  # This is intentionally a conservative heuristic for simple command forms,
  # not a shell parser. Recognize mutating utilities by basename so absolute
  # paths do not bypass the root/read-only role restriction.
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])([^[:space:];|&]*/)*sed[[:space:]]+(-i([^[:space:]]*)?|--in-place([=[:space:]]|$))' && return 0
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])([^[:space:];|&]*/)*perl[[:space:]]+-[^[:space:]]*i' && return 0
  printf '%s\n' "$cmd" | grep -Eq '(^|[[:space:];|&])([^[:space:];|&]*/)*(tee([[:space:]]|$)|patch([[:space:]]|$)|ed([[:space:]]|$)|ex([[:space:]]|$)|touch([[:space:]]|$)|mkdir([[:space:]]|$)|rm([[:space:]]|$)|mv([[:space:]]|$)|cp([[:space:]]|$)|install([[:space:]]|$)|truncate([[:space:]]|$)|ln([[:space:]]|$)|chmod([[:space:]]|$)|chown([[:space:]]|$)|rsync([[:space:]]|$))' && return 0

  is_git_worktree_write_like "$cmd"
}

# Print whitespace-delimited argv for simple Git command segments, one argv per
# line. Quotes are stripped only at token boundaries; no eval or expansion is
# performed. Complex shell syntax may be rejected elsewhere by conservative
# heuristics, while this normalizes the common forms the guard promises.
git_argv_from_segment() {
  local segment="$1" token base i=0 expect_value=0
  local -a words
  read -r -a words <<< "$segment"
  [ "${#words[@]}" -gt 0 ] || return 1

  for token in "${words[@]}"; do
    token=${token#\"}; token=${token%\"}
    token=${token#\'}; token=${token%\'}
    words[i]="$token"
    i=$((i + 1))
  done
  base=${words[0]##*/}
  [ "$base" = "git" ] || return 1

  i=1
  while [ "$i" -lt "${#words[@]}" ]; do
    token=${words[$i]}
    if [ "$expect_value" -eq 1 ]; then
      expect_value=0
    else
      case "$token" in
        -C|-c|--git-dir|--work-tree|--namespace|--super-prefix)
          expect_value=1
          ;;
        -p|-P|--git-dir=*|--work-tree=*|--namespace=*|--super-prefix=*|--bare|--no-pager|--paginate|--literal-pathspecs|--no-literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs)
          ;;
        --*) ;;
        *)
          printf '%s\n' "${words[@]:$i}"
          return 0
          ;;
      esac
    fi
    i=$((i + 1))
  done
  return 1
}

git_argv_is_destructive() {
  local subcommand="$1" token previous="" saw_hard=0
  shift
  case "$subcommand" in
    restore|clean|rebase|filter-branch) return 0 ;;
    reset)
      for token in "$@"; do [ "$token" = "--hard" ] && saw_hard=1; done
      [ "$saw_hard" -eq 1 ] && return 0
      ;;
    branch)
      for token in "$@"; do
        case "$token" in -d|-D|--delete|--force|-f|-M|-C) return 0 ;; esac
      done
      ;;
    tag)
      for token in "$@"; do case "$token" in -d|--delete|-f|--force) return 0 ;; esac; done
      ;;
    update-ref)
      for token in "$@"; do case "$token" in -d|--delete) return 0 ;; esac; done
      ;;
    push)
      for token in "$@"; do
        case "$token" in
          -f|--force|--force=*|--force-with-lease|--force-with-lease=*|-d|--delete|--mirror|--prune) return 0 ;;
          +*) return 0 ;;
          :*) return 0 ;;
        esac
        # A colon deletion refspec has an empty source. Do not confuse URLs or
        # ordinary src:dst refspecs with deletion.
        if [ "$previous" != "--repo" ] && printf '%s\n' "$token" | grep -Eq '^:[^/:][^[:space:]]*$'; then
          return 0
        fi
        previous="$token"
      done
      ;;
  esac
  return 1
}

is_git_worktree_write_like() {
  local cmd="$1" segment argv
  while IFS= read -r segment; do
    argv=$(git_argv_from_segment "$segment") || continue
    # shellcheck disable=SC2086 # normalized simple argv, intentionally split
    set -- $argv
    case "${1:-}" in apply|checkout|restore) return 0 ;; esac
  done < <(printf '%s\n' "$cmd" | tr ';|&' '\n')
  return 1
}

is_destructive_git_like() {
  local cmd="$1" segment argv
  while IFS= read -r segment; do
    argv=$(git_argv_from_segment "$segment") || continue
    # shellcheck disable=SC2086 # normalized simple argv, intentionally split
    set -- $argv
    [ "$#" -gt 0 ] || continue
    if git_argv_is_destructive "$@"; then
      return 0
    fi
  done < <(printf '%s\n' "$cmd" | tr ';|&' '\n')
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

  # Source-edit control for root and non-write-capable roles. Write-capable workers
  # can still run build/test commands that create ordinary tool artifacts.
  if { [ -n "$agent_id" ] && ! is_write_capable_role "$agent_type"; } \
    || { [ -z "$agent_id" ] && [ "$MIXO_MODE" = "orchestrate" ]; }; then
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

handle_write_stdin() {
  local chars_are_safe

  if { [ -z "$agent_id" ] && [ "$MIXO_MODE" = "lean" ]; } \
    || { [ -n "$agent_id" ] && is_write_capable_role "$agent_type"; }; then
    exit 0
  fi

  if ! chars_are_safe=$(printf '%s' "$input" | jq -r '
    .tool_input.chars | explode
    | if length == 0 or all(.[]; . == 3 or . == 4) then "yes" else "no" end
  '); then
    echo "mixo: guard failed to validate write_stdin chars; denying the tool call (fail closed)." >&2
    exit 2
  fi
  if [ "$chars_are_safe" = "yes" ]; then
    exit 0
  fi

  echo "mixo: write_stdin input denied for the root or a non-write-capable role; only empty polling and Ctrl-C/Ctrl-D control bytes are allowed." >&2
  exit 2
}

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

if [ "$tool_name" = "write_stdin" ]; then
  handle_write_stdin
fi

if [ -z "$shell_cmd" ] && [ "$tool_name" = "exec_command" ]; then
  shell_cmd="$patch"
fi

if [ -n "$shell_cmd" ]; then
  handle_exec_command
fi

exit 0
