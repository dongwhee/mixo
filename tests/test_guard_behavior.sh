#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
guard="$repo/scripts/guard.sh"

payload_apply_patch() {
  local agent_id="$1" agent_type="$2" patch="$3"
  jq -n \
    --arg cwd "$repo" \
    --arg agent_id "$agent_id" \
    --arg agent_type "$agent_type" \
    --arg patch "$patch" '
      {
        cwd: $cwd,
        tool_name: "apply_patch",
        tool_input: {command: $patch}
      }
      + (if $agent_id == "" then {} else {agent_id: $agent_id} end)
      + (if $agent_type == "" then {} else {agent_type: $agent_type} end)
    '
}

payload_exec() {
  local agent_id="$1" agent_type="$2" cmd="$3"
  jq -n \
    --arg cwd "$repo" \
    --arg agent_id "$agent_id" \
    --arg agent_type "$agent_type" \
    --arg cmd "$cmd" '
      {
        cwd: $cwd,
        tool_name: "exec_command",
        tool_input: {cmd: $cmd}
      }
      + (if $agent_id == "" then {} else {agent_id: $agent_id} end)
      + (if $agent_type == "" then {} else {agent_type: $agent_type} end)
    '
}

expect_rc() {
  local want="$1" name="$2" payload="$3" out rc
  set +e
  out=$(printf '%s' "$payload" | bash "$guard" 2>&1)
  rc=$?
  set -e
  if [ "$rc" -ne "$want" ]; then
    printf 'not ok - %s: expected rc %s got %s\n%s\n' "$name" "$want" "$rc" "$out" >&2
    exit 1
  fi
  printf 'ok - %s\n' "$name"
}

root_doc_patch='*** Begin Patch
*** Update File: README.md
@@
-x
+y
*** End Patch
'

root_prompt_markdown_patch='*** Begin Patch
*** Update File: prompts/orchestrator-prompt.md
@@
-x
+y
*** End Patch
'

root_source_patch='*** Begin Patch
*** Update File: bin/mixo
@@
-x
+y
*** End Patch
'

root_plan_patch='*** Begin Patch
*** Add File: .mixo/plans/review.md
+plan
*** End Patch
'

expect_rc 0 "root README.md apply_patch allowed" "$(payload_apply_patch "" "" "$root_doc_patch")"
expect_rc 0 "root prompt Markdown apply_patch allowed" "$(payload_apply_patch "" "" "$root_prompt_markdown_patch")"
expect_rc 0 "root plan apply_patch allowed" "$(payload_apply_patch "" "" "$root_plan_patch")"
expect_rc 0 "implementer apply_patch allowed" "$(payload_apply_patch "agent-1" "implementer" "$root_source_patch")"
expect_rc 0 "implementer-medium apply_patch allowed" "$(payload_apply_patch "agent-1m" "implementer-medium" "$root_source_patch")"
expect_rc 0 "implementer-xhigh apply_patch allowed" "$(payload_apply_patch "agent-1x" "implementer-xhigh" "$root_source_patch")"
expect_rc 2 "advisor apply_patch denied" "$(payload_apply_patch "agent-2" "advisor" "$root_doc_patch")"
expect_rc 2 "root source apply_patch denied" "$(payload_apply_patch "" "" "$root_source_patch")"

expect_rc 0 "root read-only shell allowed" "$(payload_exec "" "" "rg --files")"
expect_rc 0 "root plan mkdir allowed" "$(payload_exec "" "" "mkdir -p .mixo/plans/archive")"
expect_rc 2 "root shell redirect edit denied" "$(payload_exec "" "" "printf hi > README.md")"
expect_rc 2 "read-only shell edit denied" "$(payload_exec "agent-3" "code-investigator" "sed -i '' s/a/b/ README.md")"
expect_rc 0 "git-runner status allowed" "$(payload_exec "agent-4" "git-runner" "git status --short")"
expect_rc 2 "force-push variant denied by guard" "$(payload_exec "agent-4" "git-runner" "git push origin main --force")"
expect_rc 2 "remote delete denied by guard" "$(payload_exec "agent-4" "git-runner" "git push origin --delete feature")"
