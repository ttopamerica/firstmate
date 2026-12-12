#!/usr/bin/env bash
# Behavioral coverage for bin/fm-harness-sim.sh: append-only SIM ledger,
# outcome folding, cross-model provenance, grouping/filtering, summary counts,
# zero startup-memory budget impact, and fail-closed validation.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-harness-sim)
SIM="$ROOT/bin/fm-harness-sim.sh"
BUDGET="$ROOT/bin/fm-startup-memory-budget.sh"

expect_exit2() {
  local label=$1 expected_err=$2 out rc
  shift 2
  set +e
  out=$("$@" 2>&1)
  rc=$?
  set -e
  expect_code 2 "$rc" "$label"
  assert_contains "$out" "$expected_err" "$label: diagnostic mismatch"
}

test_record_and_auto_ids() {
  local home data_override root_override id1 id2 id3 today ledger
  home="$TMP_ROOT/record-home"
  today=$(date -u +%Y%m%d)

  id1=$(FM_HOME="$home" "$SIM" record \
    --problem "wedge-alarm-flaky" \
    --root-cause "idle poll raced with pane output" \
    --target "bin/fm-wedge.sh" \
    --change "debounce pane check by 2s" \
    --rationale "eliminates false wedges on bursty output" \
    --predicted "zero false wedge wakes over 20 runs" \
    --model "claude-opus-4-6" \
    --harness "claude" \
    --domain "supervision" \
    --pr "#101" \
    --commit "abc1234")
  assert_equals "${today}-r01" "$id1" "first auto-generated id should be YYYYMMDD-r01"

  id2=$(FM_HOME="$home" "$SIM" record \
    --problem "wedge-alarm-flaky" \
    --root-cause "second cause" \
    --target "bin/fm-wedge.sh" \
    --change "tighten threshold" \
    --rationale "narrower heuristic" \
    --predicted "stable idle detection" \
    --model "gpt-5.4" \
    --harness "codex" \
    --domain "supervision")
  assert_equals "${today}-r02" "$id2" "second auto-generated id should increment to YYYYMMDD-r02"

  id3=$(FM_HOME="$home" "$SIM" record \
    --id "custom-01" \
    --problem "review-bounce.ci" \
    --root-cause "lint not run before push" \
    --target ".agents/skills/evolve-harness/SKILL.md" \
    --change "require pre-push lint check" \
    --rationale "catches shellcheck before CI" \
    --predicted "fewer CI retries" \
    --model "claude-sonnet-4-6" \
    --harness "claude" \
    --domain "delivery" \
    --status "confirmed")
  assert_equals "custom-01" "$id3" "explicit --id should be returned verbatim"

  ledger="$home/data/harness-sim.jsonl"
  assert_present "$ledger" "ledger file should be created under FM_HOME/data"
  assert_equals "3" "$(wc -l < "$ledger" | tr -d ' ')" "ledger should contain 3 JSONL lines"
  assert_equals "1" "$(sed -n '1p' "$ledger" | jq -r '.schema_version')" "schema_version should be 1"
  assert_equals "attempt" "$(sed -n '1p' "$ledger" | jq -r '.kind')" "kind should be attempt"
  assert_equals "pending" "$(sed -n '1p' "$ledger" | jq -r '.status')" "default status should be pending"
  assert_equals "#101" "$(sed -n '1p' "$ledger" | jq -r '.pr')" "optional --pr should be stored"
  assert_equals "abc1234" "$(sed -n '1p' "$ledger" | jq -r '.commit')" "optional --commit should be stored"

  data_override="$TMP_ROOT/custom-data"
  FM_HOME="$home" FM_DATA_OVERRIDE="$data_override" "$SIM" record \
    --id "override-data-1" \
    --problem "data-override-check" \
    --root-cause "cause" \
    --target "bin/fm-harness-sim.sh" \
    --change "change" \
    --rationale "rationale" \
    --predicted "predicted" \
    --model "gpt-5.4" \
    --harness "codex" \
    --domain "core" >/dev/null
  assert_present "$data_override/harness-sim.jsonl" "FM_DATA_OVERRIDE should redirect ledger location"

  root_override="$TMP_ROOT/custom-root"
  FM_ROOT_OVERRIDE="$root_override" "$SIM" record \
    --id "override-root-1" \
    --problem "root-override-check" \
    --root-cause "cause" \
    --target "bin/fm-harness-sim.sh" \
    --change "change" \
    --rationale "rationale" \
    --predicted "predicted" \
    --model "gpt-5.4" \
    --harness "codex" \
    --domain "core" >/dev/null
  assert_present "$root_override/data/harness-sim.jsonl" "FM_ROOT_OVERRIDE should redirect default home data dir"

  pass "record appends schema_version 1 attempts, auto-generates ids, and respects path overrides"
}

test_append_only_outcome_and_cross_model_provenance() {
  local home ledger line1_before line1_after out1 out2
  home="$TMP_ROOT/outcome-home"
  ledger="$home/data/harness-sim.jsonl"

  FM_HOME="$home" "$SIM" record \
    --id "att-1" \
    --problem "trust-prompt-stall" \
    --root-cause "banner missed on stderr" \
    --target "bin/fm-spawn.sh" \
    --change "match stderr trust banner" \
    --rationale "unblocks non-interactive spawn" \
    --predicted "spawns succeed without manual confirm" \
    --model "claude-opus-4-6" \
    --harness "claude" \
    --domain "dispatch" >/dev/null

  line1_before=$(sed -n '1p' "$ledger")

  out1=$(FM_HOME="$home" "$SIM" outcome "att-1" \
    --observed "regressed under codex because banner text changed" \
    --status "regressed" \
    --model "gpt-5.4" \
    --harness "codex" \
    --domain "dispatch-audit")
  assert_equals "att-1:regressed" "$out1" "outcome should print <attempt-id>:<status>"

  out2=$(FM_HOME="$home" "$SIM" outcome "att-1" \
    --observed "reverted after confirming regression" \
    --status "reverted" \
    --model "gemini-2.5-pro" \
    --harness "gemini")
  assert_equals "att-1:reverted" "$out2" "second outcome should print <attempt-id>:<status>"

  line1_after=$(sed -n '1p' "$ledger")
  assert_equals "$line1_before" "$line1_after" "outcome must be strictly append-only and never mutate earlier lines"
  assert_equals "3" "$(wc -l < "$ledger" | tr -d ' ')" "ledger should contain 1 attempt + 2 appended outcomes"
  assert_equals "outcome" "$(sed -n '2p' "$ledger" | jq -r '.kind')" "appended record kind should be outcome"
  assert_equals "regressed" "$(sed -n '2p' "$ledger" | jq -r '.status')" "regressed outcome should be preserved"
  assert_equals "gpt-5.4" "$(sed -n '2p' "$ledger" | jq -r '.model')" "cross-model provenance should be stored on outcome"

  pass "outcome appends without mutating earlier lines and preserves regressed history and cross-model provenance"
}

test_list_grouping_and_filtering() {
  local home json_all json_pending json_model json_problem human
  home="$TMP_ROOT/list-home"

  FM_HOME="$home" "$SIM" record \
    --id "p1-a1" \
    --problem "alpha-issue" \
    --root-cause "cause 1" \
    --target "bin/a.sh" \
    --change "fix 1" \
    --rationale "why 1" \
    --predicted "pred 1" \
    --model "claude-opus-4-6" \
    --harness "claude" \
    --domain "supervision" >/dev/null

  FM_HOME="$home" "$SIM" record \
    --id "p1-a2" \
    --problem "alpha-issue" \
    --root-cause "cause 2" \
    --target "bin/a.sh" \
    --change "fix 2" \
    --rationale "why 2" \
    --predicted "pred 2" \
    --model "claude-opus-4-6" \
    --harness "claude" \
    --domain "supervision" >/dev/null

  FM_HOME="$home" "$SIM" record \
    --id "p2-a1" \
    --problem "beta-issue" \
    --root-cause "cause 3" \
    --target "bin/b.sh" \
    --change "fix 3" \
    --rationale "why 3" \
    --predicted "pred 3" \
    --model "gpt-5.4" \
    --harness "codex" \
    --domain "delivery" >/dev/null

  FM_HOME="$home" "$SIM" outcome "p1-a1" \
    --observed "regressed on codex" \
    --status "regressed" \
    --model "gpt-5.4" \
    --harness "codex" \
    --domain "audit" >/dev/null

  json_all=$(FM_HOME="$home" "$SIM" list --json)
  assert_equals "2" "$(printf '%s\n' "$json_all" | jq 'length')" "list --json should group into 2 problem slugs"
  assert_equals "alpha-issue" "$(printf '%s\n' "$json_all" | jq -r '.[0].problem')" "first group should be alpha-issue"
  assert_equals "2" "$(printf '%s\n' "$json_all" | jq '.[0].attempts | length')" "alpha-issue should have 2 attempts"
  assert_equals "regressed" "$(printf '%s\n' "$json_all" | jq -r '.[0].attempts[0].status')" "outcome status should fold onto attempt"
  assert_equals "1" "$(printf '%s\n' "$json_all" | jq '.[0].attempts[0].outcomes | length')" "folded outcomes array should be preserved"

  json_pending=$(FM_HOME="$home" "$SIM" list --pending --json)
  assert_equals "2" "$(printf '%s\n' "$json_pending" | jq '[.[].attempts[]] | length')" "--pending should exclude regressed attempt"
  assert_equals "p1-a2,p2-a1" "$(printf '%s\n' "$json_pending" | jq -r '[.[].attempts[].id] | join(",")')" "--pending should return only pending attempts"

  json_model=$(FM_HOME="$home" "$SIM" list --model "gpt-5.4" --json)
  assert_equals "p1-a1,p2-a1" "$(printf '%s\n' "$json_model" | jq -r '[.[].attempts[].id] | join(",")')" "--model should match both authored and outcome provenance"

  assert_equals "p1-a1" "$(FM_HOME="$home" "$SIM" list --domain "audit" --json | jq -r '[.[].attempts[].id] | join(",")')" "--domain should match outcome provenance"
  assert_equals "p1-a1,p2-a1" "$(FM_HOME="$home" "$SIM" list --harness "codex" --json | jq -r '[.[].attempts[].id] | join(",")')" "--harness should match authored and outcome provenance"

  json_problem=$(FM_HOME="$home" "$SIM" list --problem "beta-issue" --json)
  assert_equals "1" "$(printf '%s\n' "$json_problem" | jq 'length')" "--problem should filter to one problem group"
  assert_equals "p2-a1" "$(printf '%s\n' "$json_problem" | jq -r '.[0].attempts[0].id')" "--problem should contain beta-issue attempt"

  human=$(FM_HOME="$home" "$SIM" list)
  assert_contains "$human" "problem: alpha-issue (2 attempts)" "human list should render problem heading"
  assert_contains "$human" "p1-a1 [regressed]" "human list should render folded status"
  assert_contains "$human" "model=gpt-5.4, harness=codex, domain=audit" "human list should render cross-model outcome provenance"

  pass "list folds outcomes, groups by problem, and filters by pending, problem, model, harness, and domain"
}

test_summary_counts_and_unique_provenance() {
  local home empty_json summary_json summary_human
  home="$TMP_ROOT/summary-home"

  empty_json=$(FM_HOME="$home" "$SIM" summary --json)
  assert_equals "0" "$(printf '%s\n' "$empty_json" | jq '.problems')" "empty summary problems should be 0"
  assert_equals "0" "$(printf '%s\n' "$empty_json" | jq '.attempts')" "empty summary attempts should be 0"

  FM_HOME="$home" "$SIM" record --id "s1" --problem "p1" --root-cause "r" --target "t" --change "c" --rationale "w" --predicted "p" --model "claude-opus-4-6" --harness "claude" --domain "d" >/dev/null
  FM_HOME="$home" "$SIM" record --id "s2" --problem "p1" --root-cause "r" --target "t" --change "c" --rationale "w" --predicted "p" --model "claude-opus-4-6" --harness "claude" --domain "d" >/dev/null
  FM_HOME="$home" "$SIM" record --id "s3" --problem "p2" --root-cause "r" --target "t" --change "c" --rationale "w" --predicted "p" --model "gpt-5.4" --harness "codex" --domain "d" >/dev/null
  FM_HOME="$home" "$SIM" record --id "s4" --problem "p3" --root-cause "r" --target "t" --change "c" --rationale "w" --predicted "p" --model "gpt-5.4" --harness "codex" --domain "d" >/dev/null
  FM_HOME="$home" "$SIM" record --id "s5" --problem "p4" --root-cause "r" --target "t" --change "c" --rationale "w" --predicted "p" --model "claude-sonnet-4-6" --harness "claude" --domain "d" >/dev/null

  FM_HOME="$home" "$SIM" outcome "s2" --observed "ok" --status "confirmed" >/dev/null
  FM_HOME="$home" "$SIM" outcome "s3" --observed "tweaked" --status "revised" >/dev/null
  FM_HOME="$home" "$SIM" outcome "s4" --observed "worse" --status "regressed" --model "gemini-2.5-pro" --harness "gemini" >/dev/null
  FM_HOME="$home" "$SIM" outcome "s5" --observed "rolled back" --status "reverted" >/dev/null

  summary_json=$(FM_HOME="$home" "$SIM" summary --json)
  assert_equals "4" "$(printf '%s\n' "$summary_json" | jq '.problems')" "summary problems count"
  assert_equals "5" "$(printf '%s\n' "$summary_json" | jq '.attempts')" "summary attempts count"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.pending')" "summary pending count"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.confirmed')" "summary confirmed count"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.revised')" "summary revised count"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.regressed')" "summary regressed count"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.reverted')" "summary reverted count"
  assert_equals "claude-opus-4-6,claude-sonnet-4-6,gemini-2.5-pro,gpt-5.4" \
    "$(printf '%s\n' "$summary_json" | jq -r '.models | join(",")')" "summary unique models should include outcome models"
  assert_equals "claude,codex,gemini" \
    "$(printf '%s\n' "$summary_json" | jq -r '.harnesses | join(",")')" "summary unique harnesses should include outcome harnesses"

  summary_human=$(FM_HOME="$home" "$SIM" summary)
  assert_contains "$summary_human" "problems=4" "human summary should print problems count"
  assert_contains "$summary_human" "attempts=5" "human summary should print attempts count"
  assert_contains "$summary_human" "regressed=1" "human summary should print regressed count"
  assert_contains "$summary_human" "harnesses=claude,codex,gemini" "human summary should print unique harnesses"

  pass "summary reports exact folded status counts and unique models/harnesses"
}

test_zero_startup_memory_budget_impact() {
  local home before after
  home="$TMP_ROOT/budget-home"
  mkdir -p "$home/config" "$home/data"
  printf '7500\n' > "$home/config/startup-memory-budget"
  printf '# Captain\n- Prefer concise diffs.\n' > "$home/data/captain.md"
  printf '# Learnings\n- Always run tests.\n' > "$home/data/learnings.md"

  before=$(FM_HOME="$home" "$BUDGET" report)

  FM_HOME="$home" "$SIM" record \
    --id "budget-1" \
    --problem "large-sim-payload" \
    --root-cause "lots of diagnostic context that should never consume startup memory tokens" \
    --target "bin/fm-harness-sim.sh" \
    --change "store SIM entries in data/harness-sim.jsonl outside startup memory files" \
    --rationale "keeps always-loaded context lean while preserving full history" \
    --predicted "zero increase in fm-startup-memory-budget.sh report" \
    --model "claude-opus-4-6" \
    --harness "claude" \
    --domain "memory" >/dev/null
  FM_HOME="$home" "$SIM" outcome "budget-1" \
    --observed "confirmed zero token delta across startup memory files" \
    --status "confirmed" >/dev/null

  after=$(FM_HOME="$home" "$BUDGET" report)
  assert_equals "$before" "$after" "data/harness-sim.jsonl must add 0 tokens to fm-startup-memory-budget.sh report"

  pass "data/harness-sim.jsonl adds 0 tokens to startup-memory budget"
}

test_fail_closed_validation_and_symlinks() {
  local home sym_home sym_data_home outside
  home="$TMP_ROOT/fail-home"

  expect_exit2 "missing required flags on record" "--root-cause is required" \
    env FM_HOME="$home" "$SIM" record --problem "ok-slug"

  expect_exit2 "uppercase problem slug rejected" "invalid problem slug" \
    env FM_HOME="$home" "$SIM" record \
      --problem "BadSlug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d"

  expect_exit2 "leading dash problem slug rejected" "invalid problem slug" \
    env FM_HOME="$home" "$SIM" record \
      --problem "-bad" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d"

  expect_exit2 "invalid record status rejected" "invalid status" \
    env FM_HOME="$home" "$SIM" record \
      --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d" \
      --status "bogus"

  FM_HOME="$home" "$SIM" record \
    --id "dup-1" --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
    --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d" >/dev/null

  expect_exit2 "duplicate --id rejected" "duplicate attempt id" \
    env FM_HOME="$home" "$SIM" record \
      --id "dup-1" --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d"

  expect_exit2 "outcome --status pending rejected" "invalid outcome status" \
    env FM_HOME="$home" "$SIM" outcome "dup-1" --observed "still waiting" --status "pending"

  expect_exit2 "outcome missing attempt id rejected" "outcome requires" \
    env FM_HOME="$home" "$SIM" outcome

  expect_exit2 "outcome unknown attempt id rejected" "unknown attempt id" \
    env FM_HOME="$home" "$SIM" outcome "does-not-exist" --observed "x" --status "confirmed"

  outside="$TMP_ROOT/outside-ledger.jsonl"
  : > "$outside"
  sym_home="$TMP_ROOT/sym-file-home"
  mkdir -p "$sym_home/data"
  ln -s "$outside" "$sym_home/data/harness-sim.jsonl"

  expect_exit2 "symlinked ledger rejected on record" "ledger file is symlinked" \
    env FM_HOME="$sym_home" "$SIM" record \
      --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d"
  expect_exit2 "symlinked ledger rejected on list" "ledger file is symlinked" \
    env FM_HOME="$sym_home" "$SIM" list
  expect_exit2 "symlinked ledger rejected on summary" "ledger file is symlinked" \
    env FM_HOME="$sym_home" "$SIM" summary

  sym_data_home="$TMP_ROOT/sym-dir-home"
  mkdir -p "$sym_data_home" "$TMP_ROOT/real-data-dir"
  ln -s "$TMP_ROOT/real-data-dir" "$sym_data_home/data"

  expect_exit2 "symlinked data/ dir rejected on record" "data directory is symlinked" \
    env FM_HOME="$sym_data_home" "$SIM" record \
      --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d"
  expect_exit2 "symlinked data/ dir rejected on summary" "data directory is symlinked" \
    env FM_HOME="$sym_data_home" "$SIM" summary

  expect_exit2 "invalid record --scope rejected" "invalid scope" \
    env FM_HOME="$home" "$SIM" record \
      --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d" \
      --scope "global"

  expect_exit2 "invalid record --component rejected" "invalid component" \
    env FM_HOME="$home" "$SIM" record \
      --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d" \
      --component "widget"

  expect_exit2 "invalid list --scope rejected" "invalid scope" \
    env FM_HOME="$home" "$SIM" list --scope "universal"

  expect_exit2 "invalid list --component rejected" "invalid component" \
    env FM_HOME="$home" "$SIM" list --component "unknown"

  local corrupt_home="$TMP_ROOT/corrupt-home"
  mkdir -p "$corrupt_home/data"
  printf '%s\n' '{not valid json' > "$corrupt_home/data/harness-sim.jsonl"

  expect_exit2 "corrupt ledger rejected on record --id" "failed to parse existing ledger" \
    env FM_HOME="$corrupt_home" "$SIM" record \
      --id "after-corrupt" --problem "ok-slug" --root-cause "r" --target "t" --change "c" \
      --rationale "w" --predicted "p" --model "m" --harness "h" --domain "d"
  expect_exit2 "corrupt ledger rejected on outcome" "failed to parse existing ledger" \
    env FM_HOME="$corrupt_home" "$SIM" outcome "after-corrupt" --observed "x" --status "confirmed"
  assert_equals "1" "$(wc -l < "$corrupt_home/data/harness-sim.jsonl" | tr -d ' ')" \
    "corrupt ledger must not be appended to"

  pass "fail-closed exit 2 on invalid flags, slugs, scopes, components, duplicate ids, pending outcome, unknown ids, symlinks, and corrupt JSONL"
}

test_scope_and_component_record_list_summary() {
  local home list_human summary_json summary_human
  home="$TMP_ROOT/scope-component-home"

  FM_HOME="$home" "$SIM" record \
    --id "sc-1" --problem "guard-ci" --root-cause "r1" --target "bin/fm-lint.sh" \
    --change "c1" --rationale "w1" --predicted "p1" \
    --model "claude-opus-4-6" --harness "claude" --domain "ci" \
    --scope "invariant" --component "script" >/dev/null

  FM_HOME="$home" "$SIM" record \
    --id "sc-2" --problem "guard-ci" --root-cause "r2" --target ".agents/skills/evolve-harness/SKILL.md" \
    --change "c2" --rationale "w2" --predicted "p2" \
    --model "gpt-5.4" --harness "codex" --domain "delivery" \
    --scope "domain" --component "skill" >/dev/null

  FM_HOME="$home" "$SIM" record \
    --id "sc-3" --problem "prompt-check" --root-cause "r3" --target "docs/prompt.md" \
    --change "c3" --rationale "w3" --predicted "p3" \
    --model "gpt-5.4" --harness "codex" --domain "delivery" \
    --scope "domain" --component "tool-guidance" >/dev/null

  assert_equals "sc-1" \
    "$(FM_HOME="$home" "$SIM" list --scope "invariant" --json | jq -r '[.[].attempts[].id] | join(",")')" \
    "list --scope invariant should return only invariant attempts"
  assert_equals "sc-2,sc-3" \
    "$(FM_HOME="$home" "$SIM" list --scope "domain" --json | jq -r '[.[].attempts[].id] | join(",")')" \
    "list --scope domain should return only domain attempts"
  assert_equals "sc-3" \
    "$(FM_HOME="$home" "$SIM" list --component "tool-guidance" --json | jq -r '[.[].attempts[].id] | join(",")')" \
    "list --component tool-guidance should filter accurately"
  assert_equals "sc-2" \
    "$(FM_HOME="$home" "$SIM" list --scope "domain" --component "skill" --json | jq -r '[.[].attempts[].id] | join(",")')" \
    "list --scope + --component should compose filters"

  list_human=$(FM_HOME="$home" "$SIM" list)
  assert_contains "$list_human" "sc-1 [pending] {invariant/script}" "human list should render {invariant/script} tag"
  assert_contains "$list_human" "sc-2 [pending] {domain/skill}" "human list should render {domain/skill} tag"
  assert_contains "$list_human" "sc-3 [pending] {domain/tool-guidance}" "human list should render {domain/tool-guidance} tag"

  summary_json=$(FM_HOME="$home" "$SIM" summary --json)
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.by_scope.invariant')" "summary by_scope.invariant"
  assert_equals "2" "$(printf '%s\n' "$summary_json" | jq '.by_scope.domain')" "summary by_scope.domain"
  assert_equals "0" "$(printf '%s\n' "$summary_json" | jq '.by_scope.unclassified')" "summary by_scope.unclassified"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.by_component.script')" "summary by_component.script"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.by_component.skill')" "summary by_component.skill"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.by_component["tool-guidance"]')" "summary by_component.tool-guidance"
  assert_equals "0" "$(printf '%s\n' "$summary_json" | jq '.by_component.prompt')" "summary by_component.prompt"
  assert_equals "0" "$(printf '%s\n' "$summary_json" | jq '.by_component.unclassified')" "summary by_component.unclassified"

  summary_human=$(FM_HOME="$home" "$SIM" summary)
  assert_contains "$summary_human" "by_scope=invariant:1,domain:2,unclassified:0" "human summary should print by_scope breakdown"
  assert_contains "$summary_human" "by_component=prompt:0,guardrail:0,memory:0,tool-guidance:1,subagent:0,skill:1,script:1,plugin:0,unclassified:0" "human summary should print by_component breakdown"

  pass "record, list, and summary support --scope, --component, {scope/component} tags, and by_scope/by_component breakdowns"
}

test_legacy_schema_v1_compatibility() {
  local home ledger folded_json list_human summary_json
  home="$TMP_ROOT/legacy-home"
  mkdir -p "$home/data"
  ledger="$home/data/harness-sim.jsonl"

  printf '%s\n' '{"schema_version":1,"kind":"attempt","id":"legacy-1","ts":"2026-12-01T00:00:00Z","problem":"old-bug","root_cause":"r","target":"t","change":"c","rationale":"w","predicted":"p","model":"claude-opus-4-6","harness":"claude","domain":"core","status":"pending"}' > "$ledger"

  FM_HOME="$home" "$SIM" record \
    --id "default-null-1" --problem "old-bug" --root-cause "r2" --target "t2" \
    --change "c2" --rationale "w2" --predicted "p2" \
    --model "gpt-5.4" --harness "codex" --domain "core" >/dev/null

  FM_HOME="$home" "$SIM" record \
    --id "new-classified-1" --problem "old-bug" --root-cause "r3" --target "t3" \
    --change "c3" --rationale "w3" --predicted "p3" \
    --model "gpt-5.4" --harness "codex" --domain "core" \
    --scope "invariant" --component "guardrail" >/dev/null

  assert_equals "null" "$(sed -n '2p' "$ledger" | jq -r '.scope')" "omitted --scope should default to null"
  assert_equals "null" "$(sed -n '2p' "$ledger" | jq -r '.component')" "omitted --component should default to null"

  folded_json=$(FM_HOME="$home" "$SIM" list --json)
  assert_equals "null" "$(printf '%s\n' "$folded_json" | jq -r '.[0].attempts[0].scope')" "legacy entry without scope key should fold to null"
  assert_equals "null" "$(printf '%s\n' "$folded_json" | jq -r '.[0].attempts[0].component')" "legacy entry without component key should fold to null"
  assert_equals "new-classified-1" \
    "$(FM_HOME="$home" "$SIM" list --scope "invariant" --json | jq -r '[.[].attempts[].id] | join(",")')" \
    "scope filter should cleanly skip legacy entries"

  list_human=$(FM_HOME="$home" "$SIM" list)
  assert_contains "$list_human" "legacy-1 [pending] target=t" "legacy entry should omit {scope/component} tag when both are null"
  assert_contains "$list_human" "new-classified-1 [pending] {invariant/guardrail}" "classified entry should include {invariant/guardrail} tag"

  summary_json=$(FM_HOME="$home" "$SIM" summary --json)
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.by_scope.invariant')" "summary counts classified scope alongside legacy"
  assert_equals "2" "$(printf '%s\n' "$summary_json" | jq '.by_scope.unclassified')" "summary counts legacy and default-null under by_scope.unclassified"
  assert_equals "1" "$(printf '%s\n' "$summary_json" | jq '.by_component.guardrail')" "summary counts classified component alongside legacy"
  assert_equals "2" "$(printf '%s\n' "$summary_json" | jq '.by_component.unclassified')" "summary counts legacy and default-null under by_component.unclassified"

  pass "legacy schema_version 1 entries without scope/component remain fully compatible"
}

fm_test_run \
  test_record_and_auto_ids \
  test_append_only_outcome_and_cross_model_provenance \
  test_list_grouping_and_filtering \
  test_summary_counts_and_unique_provenance \
  test_zero_startup_memory_budget_impact \
  test_fail_closed_validation_and_symlinks \
  test_scope_and_component_record_list_summary \
  test_legacy_schema_v1_compatibility
