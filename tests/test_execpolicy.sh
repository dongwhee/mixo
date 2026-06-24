#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
rules="$repo/rules/git.rules"

check_forbidden() {
  local name="$1"
  shift
  local out
  out=$(codex execpolicy check --pretty --rules "$rules" -- "$@")
  if ! printf '%s\n' "$out" | grep -q '"decision": "forbidden"'; then
    printf 'not ok - %s should be forbidden\n%s\n' "$name" "$out" >&2
    exit 1
  fi
  printf 'ok - %s forbidden\n' "$name"
}

check_forbidden "reset hard" git reset --hard
check_forbidden "leading force push" git push --force origin main
check_forbidden "trailing force push on main" git push origin main --force
check_forbidden "remote branch delete" git push origin --delete feature
check_forbidden "local branch delete" git branch -d feature
