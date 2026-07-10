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
check_forbidden "forced branch rename" git branch -M old new
check_forbidden "forced branch copy" git branch -C old new
check_forbidden "leading short remote delete" git push -d origin feature
check_forbidden "clean files" git clean -fd
check_forbidden "restore worktree" git restore .
check_forbidden "update-ref delete" git update-ref -d refs/heads/feature
check_forbidden "mirror push" git push --mirror origin
check_forbidden "prune push" git push --prune origin

check_not_forbidden() {
  local name="$1"
  shift
  local out
  out=$(codex execpolicy check --pretty --rules "$rules" -- "$@")
  if printf '%s\n' "$out" | grep -q '"decision": "forbidden"'; then
    printf 'not ok - %s should not be forbidden\n%s\n' "$name" "$out" >&2
    exit 1
  fi
  printf 'ok - %s not forbidden\n' "$name"
}

check_not_forbidden "normal status" git status --short
check_not_forbidden "non-hard reset" git reset --soft HEAD~1
check_not_forbidden "branch rename" git branch -m old new
check_not_forbidden "branch copy" git branch -c old new
check_not_forbidden "normal push" git push origin main
check_not_forbidden "safe refspec" git push origin main:review
check_not_forbidden "URL push" git push https://example.com/org/repo.git main
