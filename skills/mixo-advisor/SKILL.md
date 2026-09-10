---
name: mixo-advisor
description: Ask the configured read-only Astra advisor for one focused second opinion without leaving the current mixo session. Use when explicitly invoked with a decision, plan, risk, or question to review.
---

# Mixo Advisor

Remain in the current root session and invoke `spawn_agent(agent_type="advisor")`
exactly once. Do not start another `mixo` or `codex` process.

Give the advisor a concise, self-contained package containing the user's question,
the current approach or decision, only the relevant files or evidence, known
constraints, and the exact advice requested. Ask for a read-only assessment; do
not authorize implementation or further delegation.

Return the advisor's conclusion and material reasoning to the user. Distinguish
its recommendation from verified facts. If the call fails, report the failure
instead of silently substituting the root's own opinion or retrying.
