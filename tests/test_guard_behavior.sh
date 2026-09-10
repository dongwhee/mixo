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

payload_write_stdin() {
  local agent_id="$1" agent_type="$2" chars="$3" session_id="${4:-7}"
  jq -n \
    --arg cwd "$repo" \
    --arg agent_id "$agent_id" \
    --arg agent_type "$agent_type" \
    --arg chars "$chars" \
    --argjson session_id "$session_id" '
      {
        cwd: $cwd,
        tool_name: "write_stdin",
        tool_input: {session_id: $session_id, chars: $chars}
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

expect_rc_mode() {
  local want="$1" name="$2" mode="$3" payload="$4" out rc
  set +e
  out=$(printf '%s' "$payload" | MIXO_MODE="$mode" bash "$guard" 2>&1)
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
expect_rc 0 "default worker apply_patch allowed" "$(payload_apply_patch "agent-1d" "default" "$root_source_patch")"
expect_rc 0 "worker apply_patch allowed" "$(payload_apply_patch "agent-1w" "worker" "$root_source_patch")"
expect_rc 2 "advisor apply_patch denied" "$(payload_apply_patch "agent-2" "advisor" "$root_doc_patch")"
expect_rc 2 "unknown subagent apply_patch denied" "$(payload_apply_patch "agent-unknown" "future-role" "$root_source_patch")"
expect_rc 2 "missing subagent role apply_patch denied" "$(payload_apply_patch "agent-missing" "" "$root_source_patch")"
expect_rc 0 "lean root source apply_patch allowed" "$(payload_apply_patch "" "" "$root_source_patch")"
expect_rc_mode 2 "orchestrator root source apply_patch denied" orchestrate "$(payload_apply_patch "" "" "$root_source_patch")"

expect_rc 0 "root empty write_stdin poll allowed" "$(payload_write_stdin "" "" "")"
expect_rc 0 "root Ctrl-C write_stdin allowed" "$(payload_write_stdin "" "" $'\003')"
expect_rc 0 "readonly Ctrl-D write_stdin allowed" "$(payload_write_stdin "agent-read" "advisor" $'\004')"
expect_rc 0 "lean root printable write_stdin allowed" "$(payload_write_stdin "" "" "echo hi")"
expect_rc_mode 2 "orchestrator root newline write_stdin denied" orchestrate "$(payload_write_stdin "" "" $'\n')"
expect_rc 2 "readonly escape sequence write_stdin denied" "$(payload_write_stdin "agent-read" "code-investigator" $'\033[A')"
expect_rc 2 "unknown role printable write_stdin denied" "$(payload_write_stdin "agent-unknown" "future-role" "make test")"
expect_rc 2 "missing role printable write_stdin denied" "$(payload_write_stdin "agent-missing" "" "make test")"
expect_rc 0 "default worker printable write_stdin allowed" "$(payload_write_stdin "agent-default" "default" "make test")"
expect_rc 0 "implementer printable write_stdin allowed" "$(payload_write_stdin "agent-write" "implementer-xhigh" "make test")"
expect_rc 2 "write_stdin missing session_id denied" "$(payload_write_stdin "" "" "" | jq 'del(.tool_input.session_id)')"

expect_rc 0 "root read-only shell allowed" "$(payload_exec "" "" "rg --files")"
expect_rc 0 "root plan mkdir allowed" "$(payload_exec "" "" "mkdir -p .mixo/plans/archive")"
expect_rc 0 "lean root shell redirect edit allowed" "$(payload_exec "" "" "printf hi > README.md")"
expect_rc_mode 2 "orchestrator root shell redirect edit denied" orchestrate "$(payload_exec "" "" "printf hi > README.md")"
expect_rc 2 "read-only shell edit denied" "$(payload_exec "agent-3" "code-investigator" "sed -i '' s/a/b/ README.md")"
expect_rc 2 "unknown role shell edit denied" "$(payload_exec "agent-unknown" "future-role" "touch README.md")"
expect_rc 2 "missing role shell edit denied" "$(payload_exec "agent-missing" "" "touch README.md")"
expect_rc 0 "default worker shell write allowed" "$(payload_exec "agent-default" "default" "touch build-artifact")"
expect_rc 0 "git-runner status allowed" "$(payload_exec "agent-4" "git-runner" "git status --short")"
expect_rc 2 "force-push variant denied by guard" "$(payload_exec "agent-4" "git-runner" "git push origin main --force")"
expect_rc 2 "remote delete denied by guard" "$(payload_exec "agent-4" "git-runner" "git push origin --delete feature")"
expect_rc 2 "git -C reset hard denied" "$(payload_exec "agent-4" "git-runner" "git -C /tmp reset --hard")"
expect_rc 2 "git -c rebase denied" "$(payload_exec "agent-4" "git-runner" "git -c color.ui=false rebase main")"
expect_rc 2 "git pager rebase denied" "$(payload_exec "agent-4" "git-runner" "git -p rebase main")"
expect_rc 2 "absolute git clean denied" "$(payload_exec "agent-write" "implementer-xhigh" "/usr/bin/git clean -fd")"
expect_rc 2 "git restore denied globally" "$(payload_exec "agent-write" "implementer-xhigh" "git --work-tree=. restore README.md")"
expect_rc 2 "git update-ref delete denied" "$(payload_exec "agent-4" "git-runner" "git update-ref -d refs/heads/feature")"
expect_rc 2 "push short delete denied" "$(payload_exec "agent-4" "git-runner" "git push -d origin feature")"
expect_rc 2 "push deletion refspec denied" "$(payload_exec "agent-4" "git-runner" "git push origin :feature")"
expect_rc 2 "push force refspec denied" "$(payload_exec "agent-4" "git-runner" "git push origin +main:main")"
expect_rc 2 "push mirror denied" "$(payload_exec "agent-4" "git-runner" "git push --mirror origin")"
expect_rc 2 "push prune denied" "$(payload_exec "agent-4" "git-runner" "git push origin --prune")"
expect_rc 2 "branch force move denied" "$(payload_exec "agent-4" "git-runner" "git branch -f review main")"
expect_rc 2 "branch force rename denied" "$(payload_exec "agent-4" "git-runner" "git branch -M old new")"
expect_rc 2 "branch force copy denied" "$(payload_exec "agent-4" "git-runner" "git branch -C old new")"
expect_rc 2 "tag force move denied" "$(payload_exec "agent-4" "git-runner" "git tag -f v1 HEAD")"
expect_rc 2 "destructive command in shell segment denied" "$(payload_exec "agent-4" "git-runner" "pwd && /usr/bin/git -C . clean -fd")"

expect_rc 0 "normal git log allowed" "$(payload_exec "agent-4" "git-runner" "git -C . log -1")"
expect_rc 0 "normal git diff allowed" "$(payload_exec "agent-4" "git-runner" "/usr/bin/git -c color.ui=false diff --stat")"
expect_rc 0 "non-hard reset allowed" "$(payload_exec "agent-4" "git-runner" "git reset --soft HEAD~1")"
expect_rc 0 "normal push allowed" "$(payload_exec "agent-4" "git-runner" "git push origin main")"
expect_rc 0 "safe refspec allowed" "$(payload_exec "agent-4" "git-runner" "git push origin main:review")"
expect_rc 0 "push URL allowed" "$(payload_exec "agent-4" "git-runner" "git push https://example.com/org/repo.git main")"
expect_rc 0 "branch listing allowed" "$(payload_exec "agent-4" "git-runner" "git branch --list")"
expect_rc 0 "branch creation allowed" "$(payload_exec "agent-4" "git-runner" "git branch review main")"
expect_rc 0 "branch rename allowed" "$(payload_exec "agent-4" "git-runner" "git branch -m old new")"
expect_rc 0 "branch copy allowed" "$(payload_exec "agent-4" "git-runner" "git branch -c old new")"

expect_rc 0 "lean root numeric stdout redirect allowed" "$(payload_exec "" "" "printf hi 1>README.md")"
expect_rc_mode 2 "orchestrator root numeric stderr redirect denied" orchestrate "$(payload_exec "" "" "command 2>errors.log")"
expect_rc 0 "root dev-null redirect allowed" "$(payload_exec "" "" "command -v jq 2>/dev/null")"
expect_rc 2 "absolute touch denied" "$(payload_exec "agent-read" "code-investigator" "/usr/bin/touch README.md")"
expect_rc 2 "absolute sed in-place denied" "$(payload_exec "agent-read" "code-investigator" "/usr/bin/sed -i '' s/a/b/ README.md")"
expect_rc 2 "absolute git apply denied for readonly" "$(payload_exec "agent-read" "code-investigator" "/usr/bin/git apply fix.patch")"
expect_rc 2 "git checkout denied for readonly" "$(payload_exec "agent-read" "code-investigator" "git -C . checkout feature")"
expect_rc 0 "read-only Python diagnostic allowed" "$(payload_exec "agent-read" "code-investigator" "python3 -c 'print(1)'")"

expect_rc 2 "malformed JSON denied fail-closed" '{not-json'
expect_rc 2 "monitored payload missing tool_input denied fail-closed" '{"tool_name":"apply_patch","cwd":"/tmp"}'

jqless_bin=$(mktemp -d -t mixo-guard-jqless.XXXXXX)
ln -s "$(command -v cat)" "$jqless_bin/cat"
set +e
jqless_out=$(printf '%s' "$(payload_apply_patch "agent-1x" "implementer-xhigh" "$root_source_patch")" \
  | PATH="$jqless_bin" /bin/bash "$guard" 2>&1)
jqless_rc=$?
set -e
rm -rf "$jqless_bin"
if [ "$jqless_rc" -ne 2 ] || ! printf '%s' "$jqless_out" | grep -q 'jq is not installed'; then
  printf 'not ok - jq absent fails closed: expected rc 2 with clear error, got rc %s\n%s\n' \
    "$jqless_rc" "$jqless_out" >&2
  exit 1
fi
printf 'ok - jq absent fails closed\n'
