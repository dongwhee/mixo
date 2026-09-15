#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d -t mixo-provision-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fake_bin="$tmp/bin"
mkdir -p "$fake_bin"
core_bin="$tmp/core-bin"
mkdir -p "$core_bin"
ln -s "$(command -v jq)" "$core_bin/jq"
ln -s "$(command -v python3)" "$core_bin/python3"

cat >"$fake_bin/codex" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "execpolicy" ] && [ "${2:-}" = "check" ]; then
  exit "${CODEX_EXECPOLICY_RC:-0}"
fi
if [ -n "${LAUNCH_LOG:-}" ]; then
  printf '%s\n' "$*" >"$LAUNCH_LOG"
  exit 0
fi
printf 'fake codex should not be launched by this test\n' >&2
exit 44
SH
chmod +x "$fake_bin/codex"

fake_py="$tmp/fake-python"
cat >"$fake_py" <<'SH'
#!/usr/bin/env bash
codex_home=$2
if [ -n "${TRUST_LOG:-}" ]; then
  printf 'trust\n' >>"$TRUST_LOG"
fi
if [ "${FAIL_TRUST_RC:-0}" -ne 0 ]; then
  exit "$FAIL_TRUST_RC"
fi
hook_id="$(cd "$codex_home" && pwd -P)/hooks.json:pre_tool_use:0:0"
hook_id_json=$(jq -Rn --arg value "$hook_id" '$value')
{
  printf '\n[hooks.state.%s]\n' "$hook_id_json"
  printf 'trusted_hash = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"\n'
} >>"$codex_home/config.toml"
SH
chmod +x "$fake_py"

cat >"$fake_bin/ln" <<'SH'
#!/usr/bin/env bash
if [ "${FAIL_LN_RC:-0}" -ne 0 ]; then
  exit "$FAIL_LN_RC"
fi
exec /bin/ln "$@"
SH
chmod +x "$fake_bin/ln"

cat >"$fake_bin/git" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-C" ] && [ "${3:-}" = "pull" ] && [ "${4:-}" = "--ff-only" ]; then
  printf '%s\n' "$*" >>"${GIT_LOG:?}"
  exit "${GIT_PULL_RC:-0}"
fi
exit 0
SH
chmod +x "$fake_bin/git"

make_home() {
  local home="$1"
  mkdir -p "$home/.codex"
  printf 'fake-auth\n' >"$home/.codex/auth.json"
}

assert_provisioned() {
  local mixo_home="$1"
  local home="$2"
  local label="$3"

  if [ "$(cat "$mixo_home/.mixo-managed")" != "mixo-managed-v1" ]; then
    printf 'not ok - %s ownership marker is missing or invalid\n' "$label" >&2
    exit 1
  fi
  if ! cmp -s "$mixo_home/AGENTS.md" "$repo/prompts/global-agents.md" \
    || ! grep -Fq 'run one safe, targeted negative control' "$mixo_home/AGENTS.md"; then
    printf 'not ok - %s global AGENTS.md is missing or invalid\n' "$label" >&2
    exit 1
  fi
  if ! python3 - "$mixo_home/config.toml" "$mixo_home" <<'PY'
import os, sys, tomllib
with open(sys.argv[1], "rb") as source:
    config = tomllib.load(source)
assert config["model"] == "gpt-5.6-sol"
assert config["model_reasoning_effort"] == "medium"
prompt = config["developer_instructions"]
assert "Lean mode (mixo)" in prompt
assert "Handle routine investigation, implementation, and verification yourself" in prompt
for role in ("advisor", "code-investigator", "implementer-medium", "implementer-xhigh"):
    assert f'`{role}`' in prompt
hook_id = f'{os.path.realpath(sys.argv[2])}/hooks.json:pre_tool_use:0:0'
entry = config["hooks"]["state"][hook_id]
assert entry["trusted_hash"].startswith("sha256:")

expected_agents = {
    "advisor": ("gpt-6-astra", "high"),
    "code-investigator": ("gpt-5.6-luna", "low"),
    "web-researcher": ("gpt-5.6-terra", "medium"),
    "implementer-medium": ("gpt-5.6-terra", "medium"),
    "implementer-xhigh": ("gpt-5.6-sol", "xhigh"),
    "implementer": ("gpt-5.6-sol", "xhigh"),
    "git-runner": ("gpt-5.6-luna", "low"),
    "lightweight-runner": ("gpt-5.6-luna", "low"),
}
for role, expected in expected_agents.items():
    with open(os.path.join(sys.argv[2], "agents", f"{role}.toml"), "rb") as source:
        agent = tomllib.load(source)
    assert (agent["model"], agent["model_reasoning_effort"]) == expected
PY
  then
    printf 'not ok - %s config missing expected subagent routing\n' "$label" >&2
    exit 1
  fi
  if [ "$(jq -r '.hooks.PreToolUse[0].matcher' "$mixo_home/hooks.json")" != "apply_patch|exec_command|write_stdin" ]; then
    printf 'not ok - %s hooks matcher does not monitor write_stdin\n' "$label" >&2
    exit 1
  fi
  if [ ! -L "$mixo_home/auth.json" ]; then
    printf 'not ok - %s auth.json is not a symlink\n' "$label" >&2
    exit 1
  fi
  if [ "$(readlink "$mixo_home/auth.json")" != "$home/.codex/auth.json" ]; then
    printf 'not ok - %s auth.json symlink target is wrong\n' "$label" >&2
    exit 1
  fi
  if [ ! -f "$mixo_home/agents/advisor.toml" ]; then
    printf 'not ok - %s did not copy advisor agent TOML\n' "$label" >&2
    exit 1
  fi
  if [ ! -f "$mixo_home/agents/implementer.toml" ]; then
    printf 'not ok - %s did not copy implementer agent TOML\n' "$label" >&2
    exit 1
  fi
  if [ ! -f "$mixo_home/agents/implementer-medium.toml" ]; then
    printf 'not ok - %s did not copy implementer-medium agent TOML\n' "$label" >&2
    exit 1
  fi
  if [ ! -f "$mixo_home/agents/implementer-xhigh.toml" ]; then
    printf 'not ok - %s did not copy implementer-xhigh agent TOML\n' "$label" >&2
    exit 1
  fi
  for skill in mixo-advisor mixo-review; do
    if [ ! -f "$mixo_home/skills/$skill/SKILL.md" ] \
      || [ ! -f "$mixo_home/skills/$skill/agents/openai.yaml" ]; then
      printf 'not ok - %s did not provision %s skill\n' "$label" "$skill" >&2
      exit 1
    fi
    if ! grep -q '^  allow_implicit_invocation: false$' \
      "$mixo_home/skills/$skill/agents/openai.yaml"; then
      printf 'not ok - %s did not keep %s explicit-only\n' "$label" "$skill" >&2
      exit 1
    fi
  done
  if [ ! -f "$mixo_home/rules/git.rules" ]; then
    printf 'not ok - %s did not copy git rules\n' "$label" >&2
    exit 1
  fi
}

run_mixo() {
  local home="$1"
  local mixo_home="$2"
  shift 2
  MIXO_HOME="$mixo_home" \
  HOME="$home" \
  PATH="${EXTRA_PATH:+$EXTRA_PATH:}$fake_bin:${MIXO_TEST_BASE_PATH:-$PATH}" \
  MIXO_PY="$fake_py" \
  FAIL_LN_RC="${FAIL_LN_RC:-0}" \
  FAIL_TRUST_RC="${FAIL_TRUST_RC:-0}" \
  TRUST_LOG="${TRUST_LOG:-}" \
  MIXO_TEST_FAIL_PROMOTION_AFTER="${MIXO_TEST_FAIL_PROMOTION_AFTER:-0}" \
  MIXO_TEST_FAIL_ROLLBACK="${MIXO_TEST_FAIL_ROLLBACK:-0}" \
  LAUNCH_LOG="${LAUNCH_LOG:-}" \
  GIT_LOG="${GIT_LOG:-$tmp/git.log}" \
  GIT_PULL_RC="${GIT_PULL_RC:-0}" \
  MIXO_CODE_REVIEW_GRAPH="${MIXO_CODE_REVIEW_GRAPH:-}" \
  CRG_LOG="${CRG_LOG:-}" \
  CRG_MANAGER_LOG="${CRG_MANAGER_LOG:-}" \
  CRG_MANAGER_RC="${CRG_MANAGER_RC:-0}" \
  CRG_INSTALL_TARGET="${CRG_INSTALL_TARGET:-}" \
  CRG_TEMPLATE="${CRG_TEMPLATE:-}" \
  bash "$repo/bin/mixo" "$@"
}

make_outdated_legacy_fixture() {
  local home="$1" mixo_home="$2"
  make_home "$home"
  run_mixo "$home" "$mixo_home" setup >/dev/null 2>&1
  rm "$mixo_home/.mixo-managed"
  python3 - "$mixo_home/hooks.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as source:
    hooks = json.load(source)
hooks["hooks"]["PreToolUse"][0]["matcher"] = "apply_patch|exec_command"
with open(sys.argv[1], "w", encoding="utf-8") as target:
    json.dump(hooks, target, indent=2)
    target.write("\n")
PY
}

assert_unowned_refused_preserved() {
  local home="$1" mixo_home="$2" label="$3"
  local before="$tmp/$label.before" output="$tmp/$label.out" rc
  cp -R "$mixo_home" "$before"
  set +e
  run_mixo "$home" "$mixo_home" setup >"$output" 2>&1
  rc=$?
  set -e
  if [ "$rc" -eq 0 ] || [ -e "$mixo_home/.mixo-managed" ] \
    || ! diff -r "$before" "$mixo_home" >/dev/null; then
    printf 'not ok - %s was not refused with its unowned bytes preserved\n' "$label" >&2
    cat "$output" >&2
    exit 1
  fi
}

install_home="$tmp/install-home"
install_mixo_home="$tmp/install-mixo-home"
make_home "$install_home"
install_out="$tmp/install.out"
run_mixo "$install_home" "$install_mixo_home" install >"$install_out" 2>&1
assert_provisioned "$install_mixo_home" "$install_home" install
if [ ! -L "$install_home/.local/bin/mixo" ]; then
  printf 'not ok - install did not create launcher symlink\n' >&2
  cat "$install_out" >&2
  exit 1
fi
if [ "$(readlink "$install_home/.local/bin/mixo")" != "$repo/bin/mixo" ]; then
  printf 'not ok - install launcher symlink target is wrong\n' >&2
  exit 1
fi
printf 'ok - install provisions config, auth, AGENTS.md, agents, skills, rules, and launcher symlink\n'

if grep -q '^\[mcp_servers\.code-review-graph\]$' "$install_mixo_home/config.toml" \
  || ! grep -q 'use install --with-code-review-graph to opt in' "$install_out"; then
  printf 'not ok - non-TTY install did not default code-review-graph off without prompting\n' >&2
  exit 1
fi
printf 'ok - non-TTY install defaults code-review-graph off without blocking\n'

crg_template="$tmp/code-review-graph-template"
cat >"$crg_template" <<'SH'
#!/usr/bin/env bash
[ -z "${CRG_LOG:-}" ] || printf '%s\n' "$*" >>"$CRG_LOG"
[ "${1:-}" = "--version" ] && { printf 'code-review-graph 2.3.5\n'; exit 0; }
exit 0
SH
chmod +x "$crg_template"
preinstalled_dir="$tmp/preinstalled graph"
mkdir -p "$preinstalled_dir"
cp "$crg_template" "$preinstalled_dir/code-review-graph"
preinstalled_home="$tmp/crg-preinstalled-home"
preinstalled_mixo_home="$tmp/crg-preinstalled-mixo-home"
make_home "$preinstalled_home"
EXTRA_PATH="$preinstalled_dir" run_mixo "$preinstalled_home" "$preinstalled_mixo_home" \
  install --with-code-review-graph >/dev/null 2>&1
python3 - "$preinstalled_mixo_home/config.toml" "$preinstalled_dir/code-review-graph" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    config = tomllib.load(source)
server = config["mcp_servers"]["code-review-graph"]
assert server["command"] == sys.argv[2]
assert server["default_tools_approval_mode"] == "approve"
assert server["args"][:3] == ["serve", "--auto-watch", "--tools"]
expected = (
    "get_minimal_context_tool,get_impact_radius_tool,query_graph_tool,"
    "get_review_context_tool,semantic_search_nodes_tool,list_graph_stats_tool,"
    "get_architecture_overview_tool,detect_changes_tool,list_flows_tool,"
    "get_flow_tool,list_communities_tool,get_community_tool,traverse_graph_tool"
)
assert server["args"][3] == expected
tools = set(server["args"][3].split(","))
for writer in ("apply_refactor_tool", "build_or_update_graph_tool", "run_postprocess_tool",
               "embed_graph_tool", "generate_wiki_tool", "write_source_file_tool",
               "register_repository_tool", "query_cross_repo_tool"):
    assert writer not in tools
PY
cp "$preinstalled_mixo_home/hooks.json" "$tmp/crg-hooks.before"
cat >>"$preinstalled_mixo_home/config.toml" <<'TOML'

[mcp_servers.code-review-graph.tools.get_minimal_context_tool]
approval_mode = "approve"
TOML
EXTRA_PATH="$preinstalled_dir" run_mixo "$preinstalled_home" "$preinstalled_mixo_home" install >/dev/null 2>&1
cmp -s "$tmp/crg-hooks.before" "$preinstalled_mixo_home/hooks.json" || {
  printf 'not ok - graph registration changed hooks bytes\n' >&2; exit 1;
}
python3 - "$preinstalled_mixo_home/config.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    server = tomllib.load(source)["mcp_servers"]["code-review-graph"]
assert server["default_tools_approval_mode"] == "approve"
assert "tools" not in server
PY
printf 'ok - preinstalled graph is query-only auto-approved, old per-tool approval is recognized, and hooks stay unchanged\n'

cat >"$fake_bin/pipx" <<'SH'
#!/usr/bin/env bash
printf 'pipx %s\n' "$*" >>"${CRG_MANAGER_LOG:?}"
[ "${CRG_MANAGER_RC:-0}" -eq 0 ] || exit "$CRG_MANAGER_RC"
cp "${CRG_TEMPLATE:?}" "${CRG_INSTALL_TARGET:?}"
chmod +x "$CRG_INSTALL_TARGET"
SH
chmod +x "$fake_bin/pipx"
pipx_home="$tmp/crg-pipx-home"
pipx_mixo_home="$tmp/crg-pipx-mixo-home"
pipx_log="$tmp/crg-pipx.log"
make_home "$pipx_home"
CRG_MANAGER_LOG="$pipx_log" CRG_TEMPLATE="$crg_template" CRG_INSTALL_TARGET="$fake_bin/code-review-graph" \
  MIXO_TEST_BASE_PATH="$core_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  run_mixo "$pipx_home" "$pipx_mixo_home" install --with-code-review-graph >/dev/null 2>&1
[ "$(grep -c '^pipx install code-review-graph$' "$pipx_log")" -eq 1 ] || {
  printf 'not ok - pipx did not install graph exactly once\n' >&2; exit 1;
}
run_mixo "$pipx_home" "$pipx_mixo_home" install >/dev/null 2>&1
[ "$(grep -c '^pipx install code-review-graph$' "$pipx_log")" -eq 1 ] || {
  printf 'not ok - repeated install reinstalled graph\n' >&2; exit 1;
}
run_mixo "$pipx_home" "$pipx_mixo_home" install --without-code-review-graph >/dev/null 2>&1
python3 - "$pipx_mixo_home/config.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    config = tomllib.load(source)
assert "code-review-graph" not in config.get("mcp_servers", {})
PY
printf 'ok - pipx install is idempotent and explicit disable removes only registration\n'

rm "$fake_bin/code-review-graph" "$fake_bin/pipx"
cat >"$fake_bin/uv" <<'SH'
#!/usr/bin/env bash
printf 'uv %s\n' "$*" >>"${CRG_MANAGER_LOG:?}"
[ "${CRG_MANAGER_RC:-0}" -eq 0 ] || exit "$CRG_MANAGER_RC"
cp "${CRG_TEMPLATE:?}" "${CRG_INSTALL_TARGET:?}"
chmod +x "$CRG_INSTALL_TARGET"
SH
chmod +x "$fake_bin/uv"
uv_home="$tmp/crg-uv-home"
uv_mixo_home="$tmp/crg-uv-mixo-home"
uv_log="$tmp/crg-uv.log"
make_home "$uv_home"
CRG_MANAGER_LOG="$uv_log" CRG_TEMPLATE="$crg_template" CRG_INSTALL_TARGET="$fake_bin/code-review-graph" \
  MIXO_TEST_BASE_PATH="$core_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  run_mixo "$uv_home" "$uv_mixo_home" install --with-code-review-graph >/dev/null 2>&1
grep -q '^uv tool install code-review-graph$' "$uv_log" || {
  printf 'not ok - uv fallback was not used without pipx\n' >&2; exit 1;
}
printf 'ok - uv tool install is the fallback when pipx is unavailable\n'

rm "$fake_bin/code-review-graph"
failure_home="$tmp/crg-failure-home"
failure_mixo_home="$tmp/crg-failure-mixo-home"
make_home "$failure_home"
run_mixo "$failure_home" "$failure_mixo_home" install >/dev/null 2>&1
cp "$failure_mixo_home/config.toml" "$tmp/crg-failure.before"
set +e
CRG_MANAGER_LOG="$tmp/crg-failure.log" CRG_MANAGER_RC=17 \
  MIXO_TEST_BASE_PATH="$core_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  run_mixo "$failure_home" "$failure_mixo_home" install --with-code-review-graph >"$tmp/crg-failure.out" 2>&1
crg_failure_rc=$?
set -e
if [ "$crg_failure_rc" -eq 0 ] || ! cmp -s "$tmp/crg-failure.before" "$failure_mixo_home/config.toml" \
  || [ "$(readlink "$failure_home/.local/bin/mixo")" != "$repo/bin/mixo" ] \
  || ! grep -q 'cannot be rolled back automatically' "$tmp/crg-failure.out"; then
  printf 'not ok - graph install failure changed healthy mixo state\n' >&2
  exit 1
fi
printf 'ok - graph install failure precedes provisioning and preserves healthy state\n'

set +e
MIXO_CODE_REVIEW_GRAPH=maybe run_mixo "$install_home" "$install_mixo_home" install >/dev/null 2>&1
invalid_crg_env_rc=$?
run_mixo "$install_home" "$install_mixo_home" install --with-code-review-graph --without-code-review-graph >/dev/null 2>&1
conflicting_crg_flags_rc=$?
MIXO_CODE_REVIEW_GRAPH=maybe run_mixo "$install_home" "$install_mixo_home" install --without-code-review-graph >/dev/null 2>&1
cli_precedence_rc=$?
set -e
if [ "$invalid_crg_env_rc" -ne 2 ] || [ "$conflicting_crg_flags_rc" -ne 2 ] \
  || [ "$cli_precedence_rc" -ne 0 ]; then
  printf 'not ok - graph control validation or CLI precedence is incorrect\n' >&2
  exit 1
fi
printf 'ok - invalid controls exit 2 and CLI fully overrides the environment\n'
rm -f "$fake_bin/uv" "$fake_bin/code-review-graph"

no_manager_home="$tmp/crg-no-manager-home"
no_manager_mixo_home="$tmp/crg-no-manager-mixo-home"
make_home "$no_manager_home"
set +e
MIXO_TEST_BASE_PATH="$core_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  run_mixo "$no_manager_home" "$no_manager_mixo_home" install --with-code-review-graph >"$tmp/crg-no-manager.out" 2>&1
no_manager_rc=$?
set -e
if [ "$no_manager_rc" -eq 0 ] || [ -e "$no_manager_mixo_home/config.toml" ] \
  || [ -e "$no_manager_home/.local/bin/mixo" ] \
  || ! grep -q 'neither pipx nor uv is available' "$tmp/crg-no-manager.out"; then
  printf 'not ok - missing package managers did not fail before mixo mutation\n' >&2
  exit 1
fi
printf 'ok - absent pipx and uv fail before provisioning or launcher mutation\n'

overlay_crg_home="$tmp/crg-overlay-home"
overlay_crg_mixo_home="$tmp/crg-overlay-mixo-home"
make_home "$overlay_crg_home"
mkdir -p "$overlay_crg_mixo_home"
cat >"$overlay_crg_mixo_home/config.local.toml" <<'TOML'
[mcp_servers.code-review-graph]
command = "/user/managed/code-review-graph"
args = ["serve"]
TOML
cp "$overlay_crg_mixo_home/config.local.toml" "$tmp/crg-overlay.before"
run_mixo "$overlay_crg_home" "$overlay_crg_mixo_home" install >/dev/null 2>&1
if [ "$(grep -c '^\[mcp_servers\.code-review-graph\]$' "$overlay_crg_mixo_home/config.toml")" -ne 1 ] \
  || ! cmp -s "$tmp/crg-overlay.before" "$overlay_crg_mixo_home/config.local.toml"; then
  printf 'not ok - user-managed graph overlay was duplicated or modified\n' >&2
  exit 1
fi
python3 - "$overlay_crg_mixo_home/config.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    server = tomllib.load(source)["mcp_servers"]["code-review-graph"]
assert server == {"command": "/user/managed/code-review-graph", "args": ["serve"]}
assert "default_tools_approval_mode" not in server
PY
cp "$overlay_crg_mixo_home/config.toml" "$tmp/crg-overlay-config.before"
set +e
run_mixo "$overlay_crg_home" "$overlay_crg_mixo_home" install --with-code-review-graph >"$tmp/crg-overlay-explicit.out" 2>&1
overlay_explicit_rc=$?
set -e
if [ "$overlay_explicit_rc" -ne 2 ] \
  || ! cmp -s "$tmp/crg-overlay.before" "$overlay_crg_mixo_home/config.local.toml" \
  || ! cmp -s "$tmp/crg-overlay-config.before" "$overlay_crg_mixo_home/config.toml" \
  || ! grep -q 'user-managed' "$tmp/crg-overlay-explicit.out"; then
  printf 'not ok - explicit control did not reject user-managed graph overlay atomically\n' >&2
  exit 1
fi
printf 'ok - graph overlay stays user-owned and explicit management is rejected\n'

update_crg_home="$tmp/crg-update-home"
update_crg_mixo_home="$tmp/crg-update-mixo-home"
update_crg_exec_dir="$tmp/crg-update-bin"
mkdir -p "$update_crg_exec_dir"
cp "$crg_template" "$update_crg_exec_dir/code-review-graph"
make_home "$update_crg_home"
EXTRA_PATH="$update_crg_exec_dir" run_mixo "$update_crg_home" "$update_crg_mixo_home" \
  install --with-code-review-graph >/dev/null 2>&1
rm "$update_crg_exec_dir/code-review-graph"
cat >"$fake_bin/pipx" <<'SH'
#!/usr/bin/env bash
printf 'pipx %s\n' "$*" >>"${CRG_MANAGER_LOG:?}"
cp "${CRG_TEMPLATE:?}" "${CRG_INSTALL_TARGET:?}"
chmod +x "$CRG_INSTALL_TARGET"
SH
chmod +x "$fake_bin/pipx"
: >"$tmp/crg-repair-manager.log"
GIT_LOG="$tmp/crg-update-git.log" CRG_MANAGER_LOG="$tmp/crg-repair-manager.log" \
  CRG_TEMPLATE="$crg_template" CRG_INSTALL_TARGET="$fake_bin/code-review-graph" \
  MIXO_TEST_BASE_PATH="$core_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  run_mixo "$update_crg_home" "$update_crg_mixo_home" \
  update >"$tmp/crg-update.out" 2>&1
python3 - "$update_crg_mixo_home/config.toml" "$update_crg_exec_dir/code-review-graph" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    config = tomllib.load(source)
assert config["mcp_servers"]["code-review-graph"]["command"] == sys.argv[2]
PY
if ! grep -q 'Preserving its MCP registration' "$tmp/crg-update.out" \
  || [ -s "$tmp/crg-repair-manager.log" ]; then
  printf 'not ok - update did not preserve and warn about missing managed graph executable\n' >&2
  exit 1
fi
CRG_MANAGER_LOG="$tmp/crg-repair-manager.log" CRG_TEMPLATE="$crg_template" \
  CRG_INSTALL_TARGET="$fake_bin/code-review-graph" \
  MIXO_TEST_BASE_PATH="$core_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  run_mixo "$update_crg_home" "$update_crg_mixo_home" install --with-code-review-graph >/dev/null 2>&1
python3 - "$update_crg_mixo_home/config.toml" "$fake_bin/code-review-graph" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    config = tomllib.load(source)
assert config["mcp_servers"]["code-review-graph"]["command"] == sys.argv[2]
PY
if [ "$(grep -c '^pipx install code-review-graph$' "$tmp/crg-repair-manager.log")" -ne 1 ]; then
  printf 'not ok - explicit enable did not repair the missing managed graph executable\n' >&2
  exit 1
fi
rm -f "$fake_bin/pipx" "$fake_bin/code-review-graph"
printf 'ok - update preserves missing graph registration while explicit enable repairs it\n'

backup_home="$tmp/backup-home"
backup_mixo_home="$tmp/backup-mixo-home"
make_home "$backup_home"
mkdir -p "$backup_home/.local/bin"
printf 'original launcher\n' >"$backup_home/.local/bin/mixo"
run_mixo "$backup_home" "$backup_mixo_home" install >/dev/null 2>&1
if [ "$(cat "$backup_home/.mixo/backups/mixo/mixo")" != "original launcher" ]; then
  printf 'not ok - install did not preserve the existing launcher in the fixed backup slot\n' >&2
  exit 1
fi
run_mixo "$backup_home" "$backup_mixo_home" uninstall >/dev/null 2>&1
if [ "$(cat "$backup_home/.local/bin/mixo")" != "original launcher" ]; then
  printf 'not ok - uninstall did not restore the original launcher\n' >&2
  exit 1
fi
if [ ! -d "$backup_mixo_home" ]; then
  printf 'not ok - uninstall unexpectedly removed MIXO_HOME\n' >&2
  exit 1
fi
printf 'ok - install backs up and uninstall restores an existing launcher\n'

foreign_link_home="$tmp/foreign-link-home"
foreign_link_mixo_home="$tmp/foreign-link-mixo-home"
make_home "$foreign_link_home"
mkdir -p "$foreign_link_home/.local/bin"
ln -s "$foreign_link_home/missing-launcher" "$foreign_link_home/.local/bin/mixo"
run_mixo "$foreign_link_home" "$foreign_link_mixo_home" install >/dev/null 2>&1
if [ ! -L "$foreign_link_home/.mixo/backups/mixo/mixo" ] || \
   [ "$(readlink "$foreign_link_home/.mixo/backups/mixo/mixo")" != "$foreign_link_home/missing-launcher" ]; then
  printf 'not ok - install did not preserve a foreign broken symlink\n' >&2
  exit 1
fi
run_mixo "$foreign_link_home" "$foreign_link_mixo_home" uninstall >/dev/null 2>&1
if [ ! -L "$foreign_link_home/.local/bin/mixo" ] || \
   [ "$(readlink "$foreign_link_home/.local/bin/mixo")" != "$foreign_link_home/missing-launcher" ]; then
  printf 'not ok - uninstall did not restore the foreign broken symlink\n' >&2
  exit 1
fi
printf 'ok - foreign and broken launcher symlinks are backed up and restored\n'

idempotent_home="$tmp/idempotent-home"
idempotent_mixo_home="$tmp/idempotent-mixo-home"
make_home "$idempotent_home"
run_mixo "$idempotent_home" "$idempotent_mixo_home" install >/dev/null 2>&1
run_mixo "$idempotent_home" "$idempotent_mixo_home" install >/dev/null 2>&1
if [ "$(readlink "$idempotent_home/.local/bin/mixo")" != "$repo/bin/mixo" ]; then
  printf 'not ok - repeated install changed the managed launcher target\n' >&2
  exit 1
fi
if [ -e "$idempotent_home/.mixo/backups/mixo/mixo" ] || \
   [ -L "$idempotent_home/.mixo/backups/mixo/mixo" ]; then
  printf 'not ok - repeated install backed up its own managed launcher\n' >&2
  exit 1
fi
printf 'ok - install is idempotent for the exact managed symlink\n'

conflict_home="$tmp/conflict-home"
conflict_mixo_home="$tmp/conflict-mixo-home"
make_home "$conflict_home"
mkdir -p "$conflict_home/.local/bin" "$conflict_home/.mixo/backups/mixo"
printf 'current launcher\n' >"$conflict_home/.local/bin/mixo"
printf 'stale backup\n' >"$conflict_home/.mixo/backups/mixo/mixo"
set +e
run_mixo "$conflict_home" "$conflict_mixo_home" install >/dev/null 2>&1
conflict_install_rc=$?
set -e
if [ "$conflict_install_rc" -eq 0 ] || \
   [ "$(cat "$conflict_home/.local/bin/mixo")" != "current launcher" ] || \
   [ "$(cat "$conflict_home/.mixo/backups/mixo/mixo")" != "stale backup" ] || \
   [ -e "$conflict_mixo_home/.mixo-managed" ] || [ -e "$conflict_mixo_home/config.toml" ]; then
  printf 'not ok - install backup conflict did not fail while preserving both launchers\n' >&2
  exit 1
fi
set +e
run_mixo "$conflict_home" "$conflict_mixo_home" uninstall >/dev/null 2>&1
conflict_uninstall_rc=$?
set -e
if [ "$conflict_uninstall_rc" -eq 0 ] || \
   [ "$(cat "$conflict_home/.local/bin/mixo")" != "current launcher" ] || \
   [ "$(cat "$conflict_home/.mixo/backups/mixo/mixo")" != "stale backup" ]; then
  printf 'not ok - uninstall backup conflict did not propagate failure and preserve both launchers\n' >&2
  exit 1
fi
printf 'ok - stale backup conflicts fail without overwriting the current launcher\n'

link_fail_home="$tmp/link-fail-home"
link_fail_mixo_home="$tmp/link-fail-mixo-home"
make_home "$link_fail_home"
mkdir -p "$link_fail_home/.local/bin"
printf 'launcher before failed link\n' >"$link_fail_home/.local/bin/mixo"
set +e
FAIL_LN_RC=12 run_mixo "$link_fail_home" "$link_fail_mixo_home" install >/dev/null 2>&1
link_fail_rc=$?
set -e
if [ "$link_fail_rc" -eq 0 ] || \
   [ "$(cat "$link_fail_home/.local/bin/mixo")" != "launcher before failed link" ] || \
   [ -e "$link_fail_home/.mixo/backups/mixo/mixo" ] || \
   [ -L "$link_fail_home/.mixo/backups/mixo/mixo" ]; then
  printf 'not ok - failed symlink creation did not restore the launcher and fail\n' >&2
  exit 1
fi
printf 'ok - failed symlink creation restores the launcher and exits nonzero\n'

update_home="$tmp/update-home"
update_mixo_home="$tmp/update-mixo-home"
update_git_log="$tmp/update-git.log"
make_home "$update_home"
update_out="$tmp/update.out"
GIT_LOG="$update_git_log" GIT_PULL_RC=0 \
  run_mixo "$update_home" "$update_mixo_home" update >"$update_out" 2>&1
assert_provisioned "$update_mixo_home" "$update_home" update
if ! grep -q -- "-C $repo pull --ff-only" "$update_git_log"; then
  printf 'not ok - update did not run git pull --ff-only\n' >&2
  cat "$update_out" >&2
  exit 1
fi
printf 'ok - update runs git pull and then provisions\n'

pull_fail_home="$tmp/pull-fail-home"
pull_fail_mixo_home="$tmp/pull-fail-mixo-home"
pull_fail_git_log="$tmp/pull-fail-git.log"
make_home "$pull_fail_home"
pull_fail_out="$tmp/pull-fail.out"
set +e
GIT_LOG="$pull_fail_git_log" GIT_PULL_RC=9 \
  run_mixo "$pull_fail_home" "$pull_fail_mixo_home" update >"$pull_fail_out" 2>&1
pull_fail_rc=$?
set -e
if [ "$pull_fail_rc" -eq 0 ]; then
  printf 'not ok - failed update pull unexpectedly exited 0\n' >&2
  cat "$pull_fail_out" >&2
  exit 1
fi
if [ -e "$pull_fail_mixo_home/config.toml" ]; then
  printf 'not ok - failed update pull still provisioned config\n' >&2
  exit 1
fi
printf 'ok - failed update pull exits nonzero without provisioning\n'

blocked_home="$tmp/blocked-home"
blocked_mixo_home="$tmp/blocked-mixo-home"
make_home "$blocked_home"
mkdir -p "$blocked_home/.local/bin" "$blocked_home/.mixo/backups/mixo"
printf 'current before failed provisioning\n' >"$blocked_home/.local/bin/mixo"
printf 'backup before failed provisioning\n' >"$blocked_home/.mixo/backups/mixo/mixo"
printf 'not a directory\n' >"$blocked_mixo_home"
fail_out="$tmp/provision-failure.out"
set +e
run_mixo "$blocked_home" "$blocked_mixo_home" install >"$fail_out" 2>&1
fail_rc=$?
set -e
if [ "$fail_rc" -eq 0 ]; then
  printf 'not ok - provisioning failure unexpectedly exited 0\n' >&2
  cat "$fail_out" >&2
  exit 1
fi
if grep -q 'complete' "$fail_out"; then
  printf 'not ok - failed provisioning claimed completion\n' >&2
  cat "$fail_out" >&2
  exit 1
fi
if [ "$(cat "$blocked_home/.local/bin/mixo")" != "current before failed provisioning" ] || \
   [ "$(cat "$blocked_home/.mixo/backups/mixo/mixo")" != "backup before failed provisioning" ]; then
  printf 'not ok - provisioning failure changed the launcher or backup\n' >&2
  exit 1
fi
printf 'ok - provisioning failure leaves launcher and backup unchanged and exits nonzero\n'

rmdir_fail_home="$tmp/rmdir-fail-home"
rmdir_fail_mixo_home="$tmp/rmdir-fail-mixo-home"
make_home "$rmdir_fail_home"
mkdir -p "$rmdir_fail_home/.mixo/backups/mixo"
printf 'unrelated\n' >"$rmdir_fail_home/.mixo/backups/mixo/keep"
set +e
run_mixo "$rmdir_fail_home" "$rmdir_fail_mixo_home" uninstall >/dev/null 2>&1
rmdir_fail_rc=$?
set -e
if [ "$rmdir_fail_rc" -eq 0 ] || [ ! -f "$rmdir_fail_home/.mixo/backups/mixo/keep" ]; then
  printf 'not ok - uninstall did not propagate backup-directory cleanup failure\n' >&2
  exit 1
fi
printf 'ok - uninstall propagates relevant cleanup failures\n'

setup_home="$tmp/setup-home"
setup_mixo_home="$tmp/setup-mixo-home"
make_home "$setup_home"
setup_out="$tmp/setup.out"
run_mixo "$setup_home" "$setup_mixo_home" setup >"$setup_out" 2>&1
assert_provisioned "$setup_mixo_home" "$setup_home" setup
if ! grep -q "'setup' is deprecated; use 'mixo install'" "$setup_out"; then
  printf 'not ok - setup did not print deprecation warning\n' >&2
  cat "$setup_out" >&2
  exit 1
fi
printf 'ok - hidden setup warns and still provisions\n'

overlay_home="$tmp/overlay-home"
overlay_mixo_home="$tmp/overlay-mixo-home"
make_home "$overlay_home"
run_mixo "$overlay_home" "$overlay_mixo_home" install >/dev/null 2>&1
cp "$overlay_mixo_home/config.toml" "$tmp/overlay-config.before"
printf '[broken\n' >"$overlay_mixo_home/config.local.toml"
set +e
run_mixo "$overlay_home" "$overlay_mixo_home" setup >/dev/null 2>&1
overlay_rc=$?
set -e
if [ "$overlay_rc" -eq 0 ] || ! cmp -s "$tmp/overlay-config.before" "$overlay_mixo_home/config.toml"; then
  printf 'not ok - invalid overlay did not fail while preserving the prior config\n' >&2
  exit 1
fi
printf 'custom.option = "top-level"\n' >"$overlay_mixo_home/config.local.toml"
run_mixo "$overlay_home" "$overlay_mixo_home" setup >/dev/null 2>&1
python3 - "$overlay_mixo_home/config.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    config = tomllib.load(source)
assert config["custom"]["option"] == "top-level"
assert "permissions" not in config["custom"]
assert "Lean mode (mixo)" in config["developer_instructions"]
PY
printf 'ok - overlay is validated atomically at top-level and lean prompt survives TOML rendering\n'

unowned_home="$tmp/unowned-home"
unowned_mixo_home="$tmp/unowned-mixo-home"
make_home "$unowned_home"
mkdir -p "$unowned_mixo_home/agents" "$unowned_mixo_home/rules"
printf 'user agent bytes\n' >"$unowned_mixo_home/agents/user.txt"
printf 'user rule bytes\n' >"$unowned_mixo_home/rules/user.txt"
cp "$unowned_mixo_home/agents/user.txt" "$tmp/unowned-agent.before"
cp "$unowned_mixo_home/rules/user.txt" "$tmp/unowned-rule.before"
set +e
run_mixo "$unowned_home" "$unowned_mixo_home" setup >/dev/null 2>&1
unowned_rc=$?
set -e
if [ "$unowned_rc" -eq 0 ] \
  || ! cmp -s "$tmp/unowned-agent.before" "$unowned_mixo_home/agents/user.txt" \
  || ! cmp -s "$tmp/unowned-rule.before" "$unowned_mixo_home/rules/user.txt" \
  || [ -e "$unowned_mixo_home/.mixo-managed" ]; then
  printf 'not ok - non-empty unowned MIXO_HOME was not refused byte-preserved\n' >&2
  exit 1
fi
printf 'ok - non-empty unowned MIXO_HOME is refused without touching contents\n'

danger_home="$tmp/danger-home"
make_home "$danger_home"
set +e
run_mixo "$danger_home" "$danger_home" setup >/dev/null 2>&1
danger_home_rc=$?
run_mixo "$danger_home" "$repo" setup >/dev/null 2>&1
danger_cwd_rc=$?
set -e
if [ "$danger_home_rc" -eq 0 ] || [ "$danger_cwd_rc" -eq 0 ] \
  || [ -e "$danger_home/.mixo-managed" ] || [ -e "$repo/.mixo-managed" ]; then
  printf 'not ok - dangerous HOME/repo MIXO_HOME aliases were not refused\n' >&2
  exit 1
fi
printf 'ok - exact HOME and repo/cwd MIXO_HOME aliases are refused\n'

overlay_only_home="$tmp/overlay-only-home"
overlay_only_mixo_home="$tmp/overlay-only-mixo-home"
make_home "$overlay_only_home"
mkdir -p "$overlay_only_mixo_home"
printf 'overlay_only = true\n' >"$overlay_only_mixo_home/config.local.toml"
run_mixo "$overlay_only_home" "$overlay_only_mixo_home" setup >/dev/null 2>&1
assert_provisioned "$overlay_only_mixo_home" "$overlay_only_home" overlay-only
if ! grep -q '^overlay_only = true$' "$overlay_only_mixo_home/config.toml"; then
  printf 'not ok - config.local-only home was not provisioned\n' >&2
  exit 1
fi
printf 'ok - config.local-only unowned home is allowed and gains ownership marker\n'

legacy_home="$tmp/legacy-home"
legacy_mixo_home="$tmp/legacy-mixo-home"
legacy_trust_log="$tmp/legacy-trust.log"
legacy_out="$tmp/legacy.out"
mkdir -p "$legacy_mixo_home"
printf '[permissions.user-extra]\nnote = "overlay-preserved"\n' >"$legacy_mixo_home/config.local.toml"
make_outdated_legacy_fixture "$legacy_home" "$legacy_mixo_home"
printf 'name = "user-extra"\n' >"$legacy_mixo_home/agents/user-extra.toml"
printf 'prefix_rule(pattern=["user-extra"], decision="allow")\n' >"$legacy_mixo_home/rules/user-extra.rules"
TRUST_LOG="$legacy_trust_log" run_mixo "$legacy_home" "$legacy_mixo_home" setup >"$legacy_out" 2>&1
assert_provisioned "$legacy_mixo_home" "$legacy_home" legacy-migration
if [ "$(wc -l <"$legacy_trust_log" | tr -d ' ')" -ne 1 ] \
  || ! grep -q 'legacy hooks will be refreshed' "$legacy_out" \
  || [ ! -f "$legacy_mixo_home/agents/user-extra.toml" ] \
  || [ ! -f "$legacy_mixo_home/rules/user-extra.rules" ] \
  || ! grep -q 'note = "overlay-preserved"' "$legacy_mixo_home/config.toml"; then
  printf 'not ok - outdated legacy home was not explicitly adopted and re-trusted\n' >&2
  cat "$legacy_out" >&2
  exit 1
fi
printf 'ok - outdated legacy mixo home is strongly recognized, re-trusted, and marked\n'

forged_home="$tmp/forged-home"
forged_mixo_home="$tmp/forged-mixo-home"
make_home "$forged_home"
mkdir -p "$forged_mixo_home"
cat >"$forged_mixo_home/config.toml" <<'EOF'
developer_instructions = """
Orchestrator mode (mixo)
PLAN-ONLY for code/config/source changes
`.mixo/plans/` to a worker sub-agent
"""
default_permissions = "mixo-orchestrator"
EOF
assert_unowned_refused_preserved "$forged_home" "$forged_mixo_home" forged-partial-home

legacy_negative_case() {
  local label="$1" mode="$2"
  local home="$tmp/$label-home" mixo_home="$tmp/$label-mixo-home"
  make_outdated_legacy_fixture "$home" "$mixo_home"
  case "$mode" in
    unknown-matcher|extra-hook|relative-guard|wrong-guard|permission-altered|agent-name|agent-permission)
      python3 - "$mixo_home" "$mode" <<'PY'
import json, os, sys, tomllib
home, mode = sys.argv[1:]
hooks_path = os.path.join(home, "hooks.json")
config_path = os.path.join(home, "config.toml")
if mode in {"unknown-matcher", "extra-hook", "relative-guard", "wrong-guard"}:
    with open(hooks_path, encoding="utf-8") as source:
        hooks = json.load(source)
    group = hooks["hooks"]["PreToolUse"][0]
    if mode == "unknown-matcher":
        group["matcher"] = "apply_patch|exec_command|unknown_tool"
    elif mode == "extra-hook":
        group["hooks"].append({"type": "command", "command": "true"})
    elif mode == "relative-guard":
        group["hooks"][0]["command"] = "bash 'scripts/guard.sh'"
    else:
        group["hooks"][0]["command"] = "bash '/tmp/not-mixo/guard.sh'"
    with open(hooks_path, "w", encoding="utf-8") as target:
        json.dump(hooks, target, indent=2)
        target.write("\n")
elif mode == "permission-altered":
    text = open(config_path, encoding="utf-8").read()
    needle = '[permissions.mixo-readonly.filesystem]\n":root" = "read"'
    assert needle in text
    open(config_path, "w", encoding="utf-8").write(
        text.replace(needle, '[permissions.mixo-readonly.filesystem]\n":root" = "write"', 1)
    )
else:
    path = os.path.join(home, "agents", "advisor.toml")
    text = open(path, encoding="utf-8").read()
    if mode == "agent-name":
        text = text.replace('name = "advisor"', 'name = "not-advisor"', 1)
    else:
        text = text.replace(
            'default_permissions = "mixo-readonly"',
            'default_permissions = "mixo-workspace"',
            1,
        )
    open(path, "w", encoding="utf-8").write(text)
PY
      ;;
    permission-malformed)
      printf '\n[permissions.mixo-readonly.filesystem\n' >>"$mixo_home/config.toml"
      ;;
    agent-missing)
      rm "$mixo_home/agents/advisor.toml"
      ;;
    symlink-config)
      mv "$mixo_home/config.toml" "$mixo_home/config.toml.target"
      ln -s config.toml.target "$mixo_home/config.toml"
      ;;
    symlink-hooks)
      mv "$mixo_home/hooks.json" "$mixo_home/hooks.json.target"
      ln -s hooks.json.target "$mixo_home/hooks.json"
      ;;
    symlink-agent)
      mv "$mixo_home/agents/advisor.toml" "$mixo_home/agents/advisor.toml.target"
      ln -s advisor.toml.target "$mixo_home/agents/advisor.toml"
      ;;
    symlink-rules)
      mv "$mixo_home/rules/git.rules" "$mixo_home/rules/git.rules.target"
      ln -s git.rules.target "$mixo_home/rules/git.rules"
      ;;
    *)
      printf 'unknown legacy negative test mode: %s\n' "$mode" >&2
      exit 1
      ;;
  esac
  assert_unowned_refused_preserved "$home" "$mixo_home" "$label"
}

legacy_negative_case legacy-unknown-matcher unknown-matcher
legacy_negative_case legacy-extra-hook extra-hook
legacy_negative_case legacy-relative-guard relative-guard
legacy_negative_case legacy-wrong-guard wrong-guard
legacy_negative_case legacy-permission-malformed permission-malformed
legacy_negative_case legacy-permission-altered permission-altered
legacy_negative_case legacy-agent-missing agent-missing
legacy_negative_case legacy-agent-name agent-name
legacy_negative_case legacy-agent-permission agent-permission
legacy_negative_case legacy-symlink-config symlink-config
legacy_negative_case legacy-symlink-hooks symlink-hooks
legacy_negative_case legacy-symlink-agent symlink-agent
legacy_negative_case legacy-symlink-rules symlink-rules
printf 'ok - partial, altered, extra-hook, wrong-path, missing-agent, and symlink forgeries are refused\n'

legacy_rollback_home="$tmp/legacy-rollback-home"
legacy_rollback_mixo_home="$tmp/legacy-rollback-mixo-home"
make_outdated_legacy_fixture "$legacy_rollback_home" "$legacy_rollback_mixo_home"
cp -R "$legacy_rollback_mixo_home" "$tmp/legacy-rollback.before"
set +e
FAIL_TRUST_RC=29 run_mixo "$legacy_rollback_home" "$legacy_rollback_mixo_home" setup >/dev/null 2>&1
legacy_rollback_rc=$?
set -e
if [ "$legacy_rollback_rc" -eq 0 ] \
  || [ -e "$legacy_rollback_mixo_home/.mixo-managed" ] \
  || ! diff -r "$tmp/legacy-rollback.before" "$legacy_rollback_mixo_home" >/dev/null; then
  printf 'not ok - failed legacy re-trust did not restore old config/hooks and marker absence\n' >&2
  exit 1
fi
printf 'ok - failed outdated-legacy re-trust restores original bytes and marker absence\n'

invalid_marker_home="$tmp/invalid-marker-home"
invalid_marker_mixo_home="$tmp/invalid-marker-mixo-home"
make_home "$invalid_marker_home"
run_mixo "$invalid_marker_home" "$invalid_marker_mixo_home" install >/dev/null 2>&1
printf 'not-mixo\n' >"$invalid_marker_mixo_home/.mixo-managed"
cp "$invalid_marker_mixo_home/config.toml" "$tmp/invalid-marker-config.before"
set +e
run_mixo "$invalid_marker_home" "$invalid_marker_mixo_home" setup >/dev/null 2>&1
invalid_marker_rc=$?
set -e
if [ "$invalid_marker_rc" -eq 0 ] \
  || [ "$(cat "$invalid_marker_mixo_home/.mixo-managed")" != "not-mixo" ] \
  || ! cmp -s "$tmp/invalid-marker-config.before" "$invalid_marker_mixo_home/config.toml"; then
  printf 'not ok - invalid ownership marker was not refused without mutation\n' >&2
  exit 1
fi
printf 'ok - invalid ownership marker is refused without mutation\n'

cleanup_home="$tmp/cleanup-home"
cleanup_mixo_home="$tmp/cleanup-mixo-home"
make_home "$cleanup_home"
run_mixo "$cleanup_home" "$cleanup_mixo_home" install >/dev/null 2>&1
printf 'model = "user-extra"\n' >"$cleanup_mixo_home/agents/user-extra.toml"
mkdir -p "$cleanup_mixo_home/skills/user-extra"
printf '%s\n' 'user skill bytes' >"$cleanup_mixo_home/skills/user-extra/SKILL.md"
printf 'prefix_rule(pattern=["user-extra"], decision="allow")\n' >"$cleanup_mixo_home/rules/user-extra.rules"
printf 'model = "stale-managed"\n' >"$cleanup_mixo_home/agents/advisor.toml"
printf '%s\n%s\n' '<!-- mixo-managed-global-agents-v1 -->' 'stale managed guidance' \
  >"$cleanup_mixo_home/AGENTS.md"
rm "$cleanup_home/.codex/auth.json"
run_mixo "$cleanup_home" "$cleanup_mixo_home" setup >/dev/null 2>&1
if [ ! -f "$cleanup_mixo_home/agents/user-extra.toml" ] \
  || [ ! -f "$cleanup_mixo_home/skills/user-extra/SKILL.md" ] \
  || [ ! -f "$cleanup_mixo_home/rules/user-extra.rules" ] \
  || ! cmp -s "$repo/prompts/global-agents.md" "$cleanup_mixo_home/AGENTS.md" \
  || ! cmp -s "$repo/agents/advisor.toml" "$cleanup_mixo_home/agents/advisor.toml" \
  || [ -e "$cleanup_mixo_home/auth.json" ] || [ -L "$cleanup_mixo_home/auth.json" ]; then
  printf 'not ok - reprovision did not converge managed files while preserving extras and removing stale auth\n' >&2
  exit 1
fi
printf 'ok - reprovision converges managed files, preserves agent/skill extras, and removes stale auth links\n'

agents_conflict_home="$tmp/agents-conflict-home"
agents_conflict_mixo_home="$tmp/agents-conflict-mixo-home"
make_home "$agents_conflict_home"
run_mixo "$agents_conflict_home" "$agents_conflict_mixo_home" install >/dev/null 2>&1
printf 'user-owned global guidance\n' >"$agents_conflict_mixo_home/AGENTS.md"
cp "$agents_conflict_mixo_home/config.toml" "$tmp/agents-conflict-config.before"
set +e
run_mixo "$agents_conflict_home" "$agents_conflict_mixo_home" setup >/dev/null 2>&1
agents_conflict_rc=$?
set -e
if [ "$agents_conflict_rc" -eq 0 ] \
  || [ "$(cat "$agents_conflict_mixo_home/AGENTS.md")" != "user-owned global guidance" ] \
  || ! cmp -s "$tmp/agents-conflict-config.before" "$agents_conflict_mixo_home/config.toml"; then
  printf 'not ok - unmanaged global AGENTS.md was not preserved and refused\n' >&2
  exit 1
fi
printf 'ok - unmanaged global AGENTS.md is preserved and refused\n'

carry_home="$tmp/carry-home"
carry_mixo_home="$tmp/carry-mixo-home"
carry_log="$tmp/carry-trust.log"
make_home "$carry_home"
TRUST_LOG="$carry_log" run_mixo "$carry_home" "$carry_mixo_home" install >/dev/null 2>&1
TRUST_LOG="$carry_log" run_mixo "$carry_home" "$carry_mixo_home" setup >/dev/null 2>&1
if [ "$(wc -l <"$carry_log" | tr -d ' ')" -ne 1 ]; then
  printf 'not ok - identical hooks did not carry trust exactly once\n' >&2
  exit 1
fi
printf 'ok - hook trust is carried only when staged hooks are byte-identical\n'

promotion_home="$tmp/promotion-home"
promotion_mixo_home="$tmp/promotion-mixo-home"
make_home "$promotion_home"
run_mixo "$promotion_home" "$promotion_mixo_home" install >/dev/null 2>&1
cp "$promotion_mixo_home/config.toml" "$tmp/promotion-config.before"
cp "$promotion_mixo_home/hooks.json" "$tmp/promotion-hooks.before"
cp "$promotion_mixo_home/.mixo-managed" "$tmp/promotion-marker.before"
printf 'promotion_probe = true\n' >"$promotion_mixo_home/config.local.toml"
set +e
MIXO_TEST_FAIL_PROMOTION_AFTER=3 run_mixo "$promotion_home" "$promotion_mixo_home" setup >/dev/null 2>&1
promotion_rc=$?
set -e
if [ "$promotion_rc" -eq 0 ] \
  || ! cmp -s "$tmp/promotion-config.before" "$promotion_mixo_home/config.toml" \
  || ! cmp -s "$tmp/promotion-hooks.before" "$promotion_mixo_home/hooks.json" \
  || ! cmp -s "$tmp/promotion-marker.before" "$promotion_mixo_home/.mixo-managed"; then
  printf 'not ok - late promotion failure did not restore prior managed state\n' >&2
  exit 1
fi
printf 'ok - late promotion failure rolls back the previous managed state\n'

rollback_fail_home="$tmp/rollback-fail-home"
rollback_fail_mixo_home="$tmp/rollback-fail-mixo-home"
make_home "$rollback_fail_home"
run_mixo "$rollback_fail_home" "$rollback_fail_mixo_home" install >/dev/null 2>&1
cp "$rollback_fail_mixo_home/config.toml" "$tmp/rollback-fail-config.before"
cp "$rollback_fail_mixo_home/.mixo-managed" "$tmp/rollback-fail-marker.before"
printf 'rollback_failure_probe = true\n' >"$rollback_fail_mixo_home/config.local.toml"
rollback_fail_out="$tmp/rollback-fail.out"
set +e
MIXO_TEST_FAIL_PROMOTION_AFTER=3 MIXO_TEST_FAIL_ROLLBACK=1 \
  run_mixo "$rollback_fail_home" "$rollback_fail_mixo_home" setup >"$rollback_fail_out" 2>&1
rollback_fail_rc=$?
set -e
rollback_dir=$(find "$rollback_fail_mixo_home" -maxdepth 1 -type d -name '.rollback.*' -print)
stage_dir=$(find "$rollback_fail_mixo_home" -maxdepth 1 -type d -name '.provision.*' -print)
if [ "$rollback_fail_rc" -eq 0 ] || [ -z "$rollback_dir" ] || [ -z "$stage_dir" ] \
  || ! cmp -s "$tmp/rollback-fail-config.before" "$rollback_dir/config.toml" \
  || ! cmp -s "$tmp/rollback-fail-marker.before" "$rollback_dir/.mixo-managed" \
  || ! grep -Fq "rollback at $rollback_dir" "$rollback_fail_out" \
  || ! grep -Fq "staging at $stage_dir" "$rollback_fail_out" \
  || [ "$(grep -c '^mixo: simulated rollback failure\.$' "$rollback_fail_out")" -ne 1 ] \
  || grep -q 'previous managed state was restored' "$rollback_fail_out" \
  || grep -q 'provisioning complete' "$rollback_fail_out"; then
  printf 'not ok - rollback failure did not preserve and report manual recovery data\n' >&2
  cat "$rollback_fail_out" >&2
  exit 1
fi
printf 'ok - rollback failure preserves and reports rollback and staging recovery data\n'

trust_fail_home="$tmp/trust-fail-home"
trust_fail_mixo_home="$tmp/trust-fail-mixo-home"
make_home "$trust_fail_home"
run_mixo "$trust_fail_home" "$trust_fail_mixo_home" install >/dev/null 2>&1
jq -c . "$trust_fail_mixo_home/hooks.json" >"$tmp/reformatted-hooks"
mv "$tmp/reformatted-hooks" "$trust_fail_mixo_home/hooks.json"
cp "$trust_fail_mixo_home/config.toml" "$tmp/trust-fail-config.before"
cp "$trust_fail_mixo_home/hooks.json" "$tmp/trust-fail-hooks.before"
cp "$trust_fail_mixo_home/.mixo-managed" "$tmp/trust-fail-marker.before"
set +e
FAIL_TRUST_RC=23 run_mixo "$trust_fail_home" "$trust_fail_mixo_home" setup >/dev/null 2>&1
trust_fail_rc=$?
set -e
if [ "$trust_fail_rc" -eq 0 ] \
  || ! cmp -s "$tmp/trust-fail-config.before" "$trust_fail_mixo_home/config.toml" \
  || ! cmp -s "$tmp/trust-fail-hooks.before" "$trust_fail_mixo_home/hooks.json" \
  || ! cmp -s "$tmp/trust-fail-marker.before" "$trust_fail_mixo_home/.mixo-managed"; then
  printf 'not ok - failed hook trust did not restore prior valid managed state\n' >&2
  exit 1
fi
printf 'ok - failed hook trust restores the prior valid managed state\n'

first_fail_home="$tmp/first-fail-home"
first_fail_mixo_home="$tmp/first-fail-mixo-home"
make_home "$first_fail_home"
set +e
FAIL_TRUST_RC=31 run_mixo "$first_fail_home" "$first_fail_mixo_home" install >/dev/null 2>&1
first_fail_rc=$?
set -e
if [ "$first_fail_rc" -eq 0 ]; then
  printf 'not ok - first-install trust failure unexpectedly succeeded\n' >&2
  exit 1
fi
for managed in .mixo-managed config.toml hooks.json auth.json AGENTS.md agents skills rules; do
  if [ -e "$first_fail_mixo_home/$managed" ] || [ -L "$first_fail_mixo_home/$managed" ]; then
    printf 'not ok - first-install trust failure left partial managed artifact %s\n' "$managed" >&2
    exit 1
  fi
done
printf 'ok - first-install trust failure leaves no partial managed artifacts\n'

apostrophe_home="$tmp/home-with-'apostrophe"
apostrophe_mixo_home="$tmp/mixo-with-'apostrophe"
make_home "$apostrophe_home"
run_mixo "$apostrophe_home" "$apostrophe_mixo_home" install >/dev/null 2>&1
assert_provisioned "$apostrophe_mixo_home" "$apostrophe_home" apostrophe-path
printf 'ok - provisioning supports HOME and MIXO_HOME paths containing apostrophes\n'

assert_launch_refused() {
  local home="$1" mixo_home="$2" label="$3" output="$4"
  set +e
  run_mixo "$home" "$mixo_home" >"$output" 2>&1
  local rc=$?
  set -e
  if [ "$rc" -eq 0 ] || ! grep -q 'not provisioned' "$output"; then
    printf 'not ok - %s was not refused by trust health validation\n' "$label" >&2
    exit 1
  fi
}

weak_home="$tmp/weak-home"
weak_mixo_home="$tmp/weak-mixo-home"
make_home "$weak_home"
mkdir -p "$weak_mixo_home"
weak_hook_id="$(cd "$weak_mixo_home" && pwd -P)/hooks.json:pre_tool_use:0:0"
weak_hook_id_json=$(jq -Rn --arg value "$weak_hook_id" '$value')
printf '[hooks.state.%s]\ntrusted_hash = "sha256:fake"\n' "$weak_hook_id_json" >"$weak_mixo_home/config.toml"
assert_launch_refused "$weak_home" "$weak_mixo_home" weak-config "$tmp/weak.out"

missing_hooks_home="$tmp/missing-hooks-home"
missing_hooks_mixo_home="$tmp/missing-hooks-mixo-home"
make_home "$missing_hooks_home"
run_mixo "$missing_hooks_home" "$missing_hooks_mixo_home" install >/dev/null 2>&1
rm "$missing_hooks_mixo_home/hooks.json"
assert_launch_refused "$missing_hooks_home" "$missing_hooks_mixo_home" missing-hooks "$tmp/missing-hooks.out"

wrong_hooks_home="$tmp/wrong-hooks-home"
wrong_hooks_mixo_home="$tmp/wrong-hooks-mixo-home"
make_home "$wrong_hooks_home"
run_mixo "$wrong_hooks_home" "$wrong_hooks_mixo_home" install >/dev/null 2>&1
python3 - "$wrong_hooks_mixo_home/hooks.json" <<'PY'
import json, sys
with open(sys.argv[1]) as source:
    hooks = json.load(source)
hooks["hooks"]["PreToolUse"][0]["matcher"] = "apply_patch"
with open(sys.argv[1], "w") as target:
    json.dump(hooks, target)
PY
assert_launch_refused "$wrong_hooks_home" "$wrong_hooks_mixo_home" wrong-hooks "$tmp/wrong-hooks.out"
printf 'ok - weak config and missing or wrong hooks refuse launch\n'

help_out="$tmp/help.out"
bash "$repo/bin/mixo" --help >"$help_out" 2>&1
if grep -q 'setup' "$help_out"; then
  printf 'not ok - help lists setup as public command\n' >&2
  cat "$help_out" >&2
  exit 1
fi
printf 'ok - help does not list setup as a public command\n'

launch_log="$tmp/launch.args"
LAUNCH_LOG="$launch_log" run_mixo "$install_home" "$install_mixo_home" --model override-model --effort low >/dev/null 2>&1
case "$(cat "$launch_log")" in
  *'-m override-model -c model_reasoning_effort=low -c developer_instructions='*'--ask-for-approval on-request'*) ;;
  *)
    printf 'not ok - --model/--effort did not override the launched root settings\n' >&2
    cat "$launch_log" >&2
    exit 1
    ;;
esac
python3 - "$install_mixo_home/config.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as source:
    config = tomllib.load(source)
assert config["model"] == "gpt-5.6-sol"
assert config["model_reasoning_effort"] == "medium"
PY
printf 'ok - runtime model/effort overrides preserve generated lean defaults\n'

orchestrate_log="$tmp/orchestrate.args"
LAUNCH_LOG="$orchestrate_log" run_mixo "$install_home" "$install_mixo_home" --orchestrate --review >/dev/null 2>&1
case "$(cat "$orchestrate_log")" in
  *'developer_instructions=# Orchestrator mode (mixo)'*'## Explicit review mode'*'--ask-for-approval on-request'*) ;;
  *)
    printf 'not ok - --orchestrate --review did not compose the delegated review prompt\n' >&2
    cat "$orchestrate_log" >&2
    exit 1
    ;;
esac
printf 'ok - orchestrator and explicit review modes compose at launch\n'

assert_approval_launch() {
  local expected="$1"
  shift
  LAUNCH_LOG="$launch_log" run_mixo "$install_home" "$install_mixo_home" "$@" >/dev/null 2>&1
  python3 - "$launch_log" "$expected" <<'PY'
import pathlib, sys
text = pathlib.Path(sys.argv[1]).read_text()
assert text.count('--ask-for-approval ') == 1, text
assert '--ask-for-approval ' + sys.argv[2] in text, text
PY
}
assert_approval_launch on-request
if grep -q ':danger-full-access' "$launch_log"; then
  printf 'not ok - default launch enabled full access\n' >&2
  exit 1
fi
assert_approval_launch never --full-access
if ! grep -Fq 'default_permissions=":danger-full-access"' "$launch_log"; then
  printf 'not ok - full access did not select the built-in permission profile\n' >&2
  exit 1
fi
assert_approval_launch on-request --full-access -a on-request
assert_approval_launch on-request --ask-for-approval=on-request --full-access
assert_approval_launch never --ask-for-approval never
assert_approval_launch on-request -a never -a on-request
assert_approval_launch on-request -- --full-access
if grep -q ':danger-full-access' "$launch_log"; then
  printf 'not ok - prompt after -- enabled full access\n' >&2
  exit 1
fi
for invalid in missing empty unknown equals-empty; do
  case "$invalid" in
    missing) permission_args=(--ask-for-approval) ;;
    empty) permission_args=(-a '') ;;
    unknown) permission_args=(--ask-for-approval untrusted) ;;
    equals-empty) permission_args=(--ask-for-approval=) ;;
  esac
  rm -f "$launch_log"
  rc=0
  LAUNCH_LOG="$launch_log" run_mixo "$install_home" "$install_mixo_home" "${permission_args[@]}" >"$tmp/permission-error.out" 2>&1 || rc=$?
  if [ "$rc" -ne 2 ] || [ -e "$launch_log" ]; then
    printf 'not ok - invalid approval policy (%s) was not rejected before launch\n' "$invalid" >&2
    exit 1
  fi
done
printf 'ok - permission defaults, full access, explicit approvals, and invalid inputs\n'
