#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d -t mixo-provision-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fake_bin="$tmp/bin"
mkdir -p "$fake_bin"

cat >"$fake_bin/codex" <<'SH'
#!/usr/bin/env bash
printf 'fake codex should not be launched by this test\n' >&2
exit 44
SH
chmod +x "$fake_bin/codex"

fake_py="$tmp/fake-python"
cat >"$fake_py" <<'SH'
#!/usr/bin/env bash
codex_home=$2
cat >>"$codex_home/config.toml" <<'TOML'

[hooks.state]
trusted_hash = "fake"
TOML
SH
chmod +x "$fake_py"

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

  if ! grep -q 'spawn_agent(agent_type="advisor")' "$mixo_home/config.toml"; then
    printf 'not ok - %s config missing advisor subagent routing\n' "$label" >&2
    exit 1
  fi
  if ! grep -q 'spawn_agent(agent_type="implementer-medium")' "$mixo_home/config.toml"; then
    printf 'not ok - %s config missing implementer-medium subagent routing\n' "$label" >&2
    exit 1
  fi
  if ! grep -q 'spawn_agent(agent_type="implementer-xhigh")' "$mixo_home/config.toml"; then
    printf 'not ok - %s config missing implementer-xhigh subagent routing\n' "$label" >&2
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
  PATH="$fake_bin:$PATH" \
  MIXO_PY="$fake_py" \
  GIT_LOG="${GIT_LOG:-$tmp/git.log}" \
  GIT_PULL_RC="${GIT_PULL_RC:-0}" \
  bash "$repo/bin/mixo" "$@"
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
printf 'ok - install provisions config, auth, agents, rules, and launcher symlink\n'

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
printf 'ok - provisioning failure exits nonzero without completion message\n'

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

help_out="$tmp/help.out"
bash "$repo/bin/mixo" --help >"$help_out" 2>&1
if grep -q 'setup' "$help_out"; then
  printf 'not ok - help lists setup as public command\n' >&2
  cat "$help_out" >&2
  exit 1
fi
printf 'ok - help does not list setup as a public command\n'
