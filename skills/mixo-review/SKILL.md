---
name: mixo-review
description: Run one independent Astra review of current work without leaving the current mixo session. Use only when explicitly invoked after changes or with a clearly identified review scope.
---

# Mixo Review

Review only; this invocation does not authorize fixes, commits, pushes, or other
mutations.

Inspect the requested scope. When no scope is supplied, use the current worktree
diff and relevant surrounding code. Gather the user goal, changed files, actual
diff, verification already run, failures, and unresolved risks. Avoid dumping
the full transcript or unrelated repository content.

Remain in the current root session and invoke `spawn_agent(agent_type="advisor")`
exactly once with that review package. Do not start another `mixo` or `codex`
process. Ask the advisor to prioritize correctness, security, regressions, and
missing tests; require findings ordered by severity with file and line evidence,
or an explicit no-findings result with remaining risk.

Report findings first. Do not implement them unless the user separately asks for
a fix. If the advisor call fails, report the failure without retrying or replacing
the independent review with a root self-review.
