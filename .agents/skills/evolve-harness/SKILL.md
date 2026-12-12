---
name: evolve-harness
description: >-
  Propose, backfill, audit, and contrastively probe harness improvements backed by the append-only Self-Improvement Memory (SIM) ledger.
  Use when the captain invokes /evolve-harness (plain, backfill, audit <model-or-harness>, or probe <task-id>) or asks to review harness friction, backfill a harness-edit outcome, audit cross-model transfer, or run a contrastive probe on a wedged task.
user-invocable: true
metadata:
  internal: true
---

# evolve-harness

Run a lightweight Self-Improvement Memory (SIM) loop for Firstmate harness changes using the append-only ledger at `data/harness-sim.jsonl`.
`bin/fm-harness-sim.sh` (see `bin/fm-harness-sim.sh --help`) is the single owner of the ledger schema, flags, and fail-closed validation.
Because `data/harness-sim.jsonl` lives outside `data/captain.md`, `data/captain-shared.md`, and `data/learnings.md`, it adds zero tokens to the `/stow` startup-memory budget.

## Mode 1: Plain `/evolve-harness` (Proposer and Selector)

Use this mode when the captain invokes `/evolve-harness` with no subcommand or asks to review harness friction.

1. Read existing SIM state by running `bin/fm-harness-sim.sh summary` and `bin/fm-harness-sim.sh list --json`.
   Inspect `by_scope` and `by_component` alongside `regressed`, `reverted`, and `pending` attempts so you do not re-propose a known dead end or stack unverified edits onto the same problem slug.
2. Gather bounded fleet friction signals from existing durable records - wedges, review bounces, CI retries, and captain holds.
   Stay bounded to recent, concrete evidence rather than launching an open-ended audit sweep.
3. Act as **Proposer** and pair 1 `--scope invariant` proposal (universal contract or safety fix) with 1 `--scope domain` proposal (bounded domain-specific improvement) addressing the highest-leverage recurring friction.
   For each candidate diff, state:
   - `problem`: canonical problem slug matching `^[a-z0-9][a-z0-9._-]*$`.
   - `scope`: `invariant` or `domain`.
   - `component`: one of `script`, `guardrail`, `skill`, `subagent`, `tool-guidance`, `memory`, `plugin`, or `prompt`.
   - `root_cause`: concrete mechanism causing the friction.
   - `target`: exact tracked file path to modify.
   - `rationale`: why this change fixes the root cause without weakening safety invariants.
   - `predicted`: falsifiable outcome expected after landing.
4. Act as **Selector** and screen each draft against the SIM history before showing it to the captain.
   Enforce the 8-component hierarchy: prefer `script` or `guardrail` over `skill`, `subagent`, `tool-guidance`, `memory`, or `plugin`, and prefer all of those over `prompt`.
   Check `bin/fm-harness-sim.sh summary` (`by_component` and `by_scope`) for prompt-bloat drift and reject any `prompt` addition when a deterministic script, guardrail, or on-demand skill can own the invariant.
   When a different model provider is available, run the Selector screening on that second provider to reduce self-confirmation bias and catch model-specific overfits.
   Reject or revise any draft that repeats a `regressed` or `reverted` approach without a concrete new mechanism.
5. Present the screened proposals and exact diffs to the captain for decision.
   Do not mutate any tracked file until the captain explicitly approves the change.
6. After the captain approves an edit, apply and ship it through the normal repository workflow, then log the accepted attempt with `bin/fm-harness-sim.sh record` including `--scope` and `--component`.

## Mode 2: `/evolve-harness backfill`

Use this mode when the captain invokes `/evolve-harness backfill` or asks to backfill observed outcomes for earlier harness edits.

1. Run `bin/fm-harness-sim.sh list --pending` to enumerate every attempt whose effective status is still `pending`.
2. For each pending attempt, compare its `predicted` outcome against concrete post-landing fleet evidence (subsequent runs, CI results, review cycles, or wedges).
3. Record each observed outcome via `bin/fm-harness-sim.sh outcome <attempt-id> --observed <text> --status <confirmed|revised|regressed|reverted>`.
   Pass `--model`, `--harness`, and `--domain` whenever the observing session differs from the authoring provenance so cross-model transfer evidence stays inspectable.
4. Never delete, truncate, or edit earlier lines in `data/harness-sim.jsonl`.
   `regressed` and `reverted` outcomes are high-value negative memory that prevents future Proposer passes from repeating failed changes.

## Mode 3: `/evolve-harness audit <model-or-harness>`

Use this mode when the captain invokes `/evolve-harness audit <model-or-harness>` or asks to audit cross-model transfer after switching models or harnesses.

1. Run `bin/fm-harness-sim.sh list --json` and inspect inherited SIM entries authored or observed under other models or harnesses relative to `<model-or-harness>`.
2. Evaluate each relevant entry against the current model or harness and classify it into exactly one disposition:
   - **Retain**: model-agnostic contract, safety boundary, or structural fix that remains valid across models.
   - **Revise**: the underlying friction still exists, but the rule or implementation should be adapted for the target model or harness.
   - **Remove or scope**: a model-specific workaround that no longer helps globally and should be removed or scoped narrowly to the affected harness.
3. Present the audit findings and recommended dispositions to the captain without mutating tracked files until approved.
4. After captain approval, record any follow-up outcomes or replacement attempts via `bin/fm-harness-sim.sh outcome` or `bin/fm-harness-sim.sh record` with the current model and harness provenance.

## Mode 4: `/evolve-harness probe <task-id>`

Use this mode only when the captain explicitly approves a 2-worktree contrastive probe for a wedged or twice-bounced high-value task.
Never launch a speculative probe on routine work or without explicit captain approval.

1. Confirm `<task-id>` meets the high-value gate (currently wedged or bounced at least twice in review or CI) and review existing SIM history via `bin/fm-harness-sim.sh list --json` so the candidate change does not repeat a `regressed` or `reverted` attempt.
2. State the single candidate harness hypothesis with its `--scope` (`invariant` or `domain`), `--component` (respecting the 8-component hierarchy), and falsifiable `predicted` difference, and get captain approval before spawning probe worktrees.
3. Run the contrastive experiment across two isolated worktrees on the same `<task-id>` baseline:
   - Control worktree: current unmodified harness.
   - Treatment worktree: baseline plus the single candidate harness change.
4. Compare concrete outcomes between control and treatment (completion, wedge recurrence, review bounce count, and CI pass rate) and present the evidence to the captain without mutating tracked files until approved.
5. After captain approval, ship the winning change through the normal workflow and log the attempt and observed contrastive result via `bin/fm-harness-sim.sh record` and `bin/fm-harness-sim.sh outcome`, or discard the losing hypothesis and record why it failed if an attempt was already logged.
