#!/usr/bin/env bash
# Manage the append-only Self-Improvement Memory (SIM) harness ledger.
# Usage:
#   fm-harness-sim.sh record --problem <slug> --root-cause <text> --target <path> \
#     --change <text> --rationale <text> --predicted <text> \
#     --model <name> --harness <name> --domain <name> \
#     [--scope <invariant|domain>] \
#     [--component <prompt|guardrail|memory|tool-guidance|subagent|skill|script|plugin>] \
#     [--pr <ref>] [--commit <sha>] [--status <status>] [--id <id>]
#   fm-harness-sim.sh outcome <attempt-id> --observed <text> \
#     --status <confirmed|revised|regressed|reverted> \
#     [--model <name>] [--harness <name>] [--domain <name>]
#   fm-harness-sim.sh list [--problem <slug>] [--model <name>] [--harness <name>] \
#     [--domain <name>] [--scope <invariant|domain>] \
#     [--component <prompt|guardrail|memory|tool-guidance|subagent|skill|script|plugin>] \
#     [--pending] [--json]
#   fm-harness-sim.sh summary [--json]
#   fm-harness-sim.sh --help
#
# Single owner of data/harness-sim.jsonl (schema_version 1, append-only JSONL).
# Stored outside data/captain.md, data/captain-shared.md, and data/learnings.md
# so it adds zero tokens to the startup-memory budget.
# Respects FM_ROOT_OVERRIDE, FM_HOME, and FM_DATA_OVERRIDE.
# Fails closed with exit code 2 on missing required flags, invalid slugs,
# invalid scopes or components, duplicate attempt ids, invalid statuses,
# unknown attempt ids, or symlinked data/ or data/harness-sim.jsonl paths.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
LEDGER="$DATA/harness-sim.jsonl"

usage() {
  sed -n '2,26{s/^# \{0,1\}//;p;}' "$0"
}

die() {
  printf 'harness-sim: %s\n' "$1" >&2
  exit 2
}

require_jq() {
  command -v jq >/dev/null 2>&1 || die "jq is required"
}

check_data_dir_safe() {
  if [ -L "$DATA" ]; then
    die "data directory is symlinked: $DATA"
  fi
  if [ -e "$DATA" ] && [ ! -d "$DATA" ]; then
    die "data path is not a directory: $DATA"
  fi
}

check_ledger_path_safe() {
  check_data_dir_safe
  if [ -L "$LEDGER" ]; then
    die "ledger file is symlinked: $LEDGER"
  fi
  if [ -e "$LEDGER" ] && [ ! -f "$LEDGER" ]; then
    die "ledger path is not a regular file: $LEDGER"
  fi
}

validate_slug() {
  local val=$1 label=$2
  [ -n "$val" ] || die "$label is required"
  if [[ ! "$val" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
    die "invalid $label '$val' (must match ^[a-z0-9][a-z0-9._-]*$)"
  fi
}

validate_id() {
  local val=$1
  [ -n "$val" ] || die "attempt id is required"
  if [[ ! "$val" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    die "invalid attempt id '$val'"
  fi
}

validate_record_status() {
  case "$1" in
    pending|confirmed|revised|regressed|reverted) return 0 ;;
    *) die "invalid status '$1' (expected pending, confirmed, revised, regressed, or reverted)" ;;
  esac
}

validate_outcome_status() {
  case "$1" in
    confirmed|revised|regressed|reverted) return 0 ;;
    *) die "invalid outcome status '$1' (expected confirmed, revised, regressed, or reverted)" ;;
  esac
}

validate_scope() {
  case "$1" in
    invariant|domain) return 0 ;;
    *) die "invalid scope '$1' (expected invariant or domain)" ;;
  esac
}

validate_component() {
  case "$1" in
    prompt|guardrail|memory|tool-guidance|subagent|skill|script|plugin) return 0 ;;
    *) die "invalid component '$1' (expected prompt, guardrail, memory, tool-guidance, subagent, skill, script, or plugin)" ;;
  esac
}

require_flag_value() {
  local flag=$1 count=$2
  [ "$count" -ge 2 ] || die "missing value for $flag"
}

attempt_exists() {
  local target_id=$1 rc=0
  [ -f "$LEDGER" ] || return 1
  jq -es --arg id "$target_id" \
    'any(.[]; .kind == "attempt" and .id == $id)' \
    "$LEDGER" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) return 1 ;;
    *) die "failed to parse existing ledger: $LEDGER" ;;
  esac
}

next_attempt_id() {
  local today prefix max_n next_n
  today=$(date -u +%Y%m%d)
  prefix="${today}-r"
  max_n=0
  if [ -f "$LEDGER" ] && [ -s "$LEDGER" ]; then
    max_n=$(jq -sr --arg p "$prefix" '
      [ .[]
        | select(.kind == "attempt" and (.id | type == "string") and (.id | startswith($p)))
        | .id[$p | length:]
        | select(test("^[0-9]+$"))
        | tonumber
      ] | if length == 0 then 0 else max end
    ' "$LEDGER") || die "failed to parse existing ledger: $LEDGER"
  fi
  next_n=$((max_n + 1))
  printf '%s%02d\n' "$prefix" "$next_n"
}

cmd_record() {
  local problem="" root_cause="" target="" change="" rationale="" predicted=""
  local model="" harness="" domain="" scope="" component="" pr="" commit=""
  local status="pending" id=""
  local ts line

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --problem)    require_flag_value "$1" "$#"; problem=$2; shift 2 ;;
      --root-cause) require_flag_value "$1" "$#"; root_cause=$2; shift 2 ;;
      --target)     require_flag_value "$1" "$#"; target=$2; shift 2 ;;
      --change)     require_flag_value "$1" "$#"; change=$2; shift 2 ;;
      --rationale)  require_flag_value "$1" "$#"; rationale=$2; shift 2 ;;
      --predicted)  require_flag_value "$1" "$#"; predicted=$2; shift 2 ;;
      --model)      require_flag_value "$1" "$#"; model=$2; shift 2 ;;
      --harness)    require_flag_value "$1" "$#"; harness=$2; shift 2 ;;
      --domain)     require_flag_value "$1" "$#"; domain=$2; shift 2 ;;
      --scope)      require_flag_value "$1" "$#"; scope=$2; shift 2 ;;
      --component)  require_flag_value "$1" "$#"; component=$2; shift 2 ;;
      --pr)         require_flag_value "$1" "$#"; pr=$2; shift 2 ;;
      --commit)     require_flag_value "$1" "$#"; commit=$2; shift 2 ;;
      --status)     require_flag_value "$1" "$#"; status=$2; shift 2 ;;
      --id)         require_flag_value "$1" "$#"; id=$2; shift 2 ;;
      -h|--help)    usage; exit 0 ;;
      *)            die "unknown option for record: $1" ;;
    esac
  done

  validate_slug "$problem" "problem slug"
  [ -n "$root_cause" ] || die "--root-cause is required"
  [ -n "$target" ]     || die "--target is required"
  [ -n "$change" ]     || die "--change is required"
  [ -n "$rationale" ]  || die "--rationale is required"
  [ -n "$predicted" ]  || die "--predicted is required"
  [ -n "$model" ]      || die "--model is required"
  [ -n "$harness" ]    || die "--harness is required"
  [ -n "$domain" ]     || die "--domain is required"
  validate_record_status "$status"
  if [ -n "$scope" ]; then
    validate_scope "$scope"
  fi
  if [ -n "$component" ]; then
    validate_component "$component"
  fi

  require_jq
  check_ledger_path_safe

  if [ -n "$id" ]; then
    validate_id "$id"
    if attempt_exists "$id"; then
      die "duplicate attempt id: $id"
    fi
  else
    id=$(next_attempt_id)
    if attempt_exists "$id"; then
      die "duplicate attempt id: $id"
    fi
  fi

  if [ ! -e "$DATA" ]; then
    mkdir -p "$DATA" || die "could not create data directory: $DATA"
  fi
  check_ledger_path_safe

  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  line=$(jq -cn \
    --arg id "$id" \
    --arg ts "$ts" \
    --arg problem "$problem" \
    --arg root_cause "$root_cause" \
    --arg target "$target" \
    --arg change "$change" \
    --arg rationale "$rationale" \
    --arg predicted "$predicted" \
    --arg model "$model" \
    --arg harness "$harness" \
    --arg domain "$domain" \
    --arg scope "$scope" \
    --arg component "$component" \
    --arg pr "$pr" \
    --arg commit "$commit" \
    --arg status "$status" \
    '{
      schema_version: 1,
      kind: "attempt",
      id: $id,
      ts: $ts,
      problem: $problem,
      root_cause: $root_cause,
      target: $target,
      change: $change,
      rationale: $rationale,
      predicted: $predicted,
      model: $model,
      harness: $harness,
      domain: $domain,
      scope: (if $scope == "" then null else $scope end),
      component: (if $component == "" then null else $component end),
      status: $status
    }
    + (if $pr != "" then {pr: $pr} else {} end)
    + (if $commit != "" then {commit: $commit} else {} end)') \
    || die "failed to encode attempt record"

  printf '%s\n' "$line" >> "$LEDGER" || die "failed to append to ledger: $LEDGER"
  printf '%s\n' "$id"
}

cmd_outcome() {
  local attempt_id="" observed="" status="" model="" harness="" domain=""
  local ts line

  if [ "$#" -lt 1 ]; then
    die "outcome requires <attempt-id>"
  fi
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -*) die "outcome requires positional <attempt-id> before options" ;;
    *) attempt_id=$1; shift ;;
  esac

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --observed) require_flag_value "$1" "$#"; observed=$2; shift 2 ;;
      --status)   require_flag_value "$1" "$#"; status=$2; shift 2 ;;
      --model)    require_flag_value "$1" "$#"; model=$2; shift 2 ;;
      --harness)  require_flag_value "$1" "$#"; harness=$2; shift 2 ;;
      --domain)   require_flag_value "$1" "$#"; domain=$2; shift 2 ;;
      -h|--help)  usage; exit 0 ;;
      *)          die "unknown option for outcome: $1" ;;
    esac
  done

  validate_id "$attempt_id"
  [ -n "$observed" ] || die "--observed is required"
  [ -n "$status" ]   || die "--status is required"
  validate_outcome_status "$status"

  require_jq
  check_ledger_path_safe

  if ! attempt_exists "$attempt_id"; then
    die "unknown attempt id: $attempt_id"
  fi

  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  line=$(jq -cn \
    --arg attempt_id "$attempt_id" \
    --arg ts "$ts" \
    --arg observed "$observed" \
    --arg status "$status" \
    --arg model "$model" \
    --arg harness "$harness" \
    --arg domain "$domain" \
    '{
      schema_version: 1,
      kind: "outcome",
      attempt_id: $attempt_id,
      ts: $ts,
      observed: $observed,
      status: $status
    }
    + (if $model != "" then {model: $model} else {} end)
    + (if $harness != "" then {harness: $harness} else {} end)
    + (if $domain != "" then {domain: $domain} else {} end)') \
    || die "failed to encode outcome record"

  printf '%s\n' "$line" >> "$LEDGER" || die "failed to append to ledger: $LEDGER"
  printf '%s:%s\n' "$attempt_id" "$status"
}

fold_attempts_json() {
  if [ ! -f "$LEDGER" ] || [ ! -s "$LEDGER" ]; then
    printf '[]\n'
    return 0
  fi
  jq -s '
    (map(select(.kind == "outcome"))
      | group_by(.attempt_id)
      | map({key: .[0].attempt_id, value: .})
      | from_entries) as $outcomes_by_id
    | [ .[]
        | select(.kind == "attempt")
        | ($outcomes_by_id[.id] // []) as $outs
        | . + {
            scope: (.scope // null),
            component: (.component // null),
            initial_status: .status,
            status: (if ($outs | length) > 0 then $outs[-1].status else .status end),
            outcomes: $outs
          }
      ]
  ' "$LEDGER" || die "failed to parse ledger: $LEDGER"
}

cmd_list() {
  local problem="" model="" harness="" domain="" scope="" component=""
  local pending=0 as_json=0
  local folded grouped

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --problem)   require_flag_value "$1" "$#"; problem=$2; shift 2 ;;
      --model)     require_flag_value "$1" "$#"; model=$2; shift 2 ;;
      --harness)   require_flag_value "$1" "$#"; harness=$2; shift 2 ;;
      --domain)    require_flag_value "$1" "$#"; domain=$2; shift 2 ;;
      --scope)     require_flag_value "$1" "$#"; scope=$2; shift 2 ;;
      --component) require_flag_value "$1" "$#"; component=$2; shift 2 ;;
      --pending)   pending=1; shift ;;
      --json)      as_json=1; shift ;;
      -h|--help)   usage; exit 0 ;;
      *)           die "unknown option for list: $1" ;;
    esac
  done

  if [ -n "$problem" ]; then
    validate_slug "$problem" "problem slug"
  fi
  if [ -n "$scope" ]; then
    validate_scope "$scope"
  fi
  if [ -n "$component" ]; then
    validate_component "$component"
  fi

  require_jq
  check_ledger_path_safe

  folded=$(fold_attempts_json)
  grouped=$(printf '%s\n' "$folded" | jq \
    --arg problem "$problem" \
    --arg model "$model" \
    --arg harness "$harness" \
    --arg domain "$domain" \
    --arg scope "$scope" \
    --arg component "$component" \
    --argjson pending "$pending" '
    [ .[]
      | select($problem == "" or .problem == $problem)
      | select($pending == 0 or .status == "pending")
      | select($model == "" or .model == $model or any(.outcomes[]; (.model // "") == $model))
      | select($harness == "" or .harness == $harness or any(.outcomes[]; (.harness // "") == $harness))
      | select($domain == "" or .domain == $domain or any(.outcomes[]; (.domain // "") == $domain))
      | select($scope == "" or (.scope // "") == $scope)
      | select($component == "" or (.component // "") == $component)
    ]
    | group_by(.problem)
    | map({problem: .[0].problem, attempts: .})
  ') || die "failed to filter ledger"

  if [ "$as_json" -eq 1 ]; then
    printf '%s\n' "$grouped"
    return 0
  fi

  printf '%s\n' "$grouped" | jq -r '
    if length == 0 then
      "No matching harness SIM attempts."
    else
      .[] |
      "problem: \(.problem) (\(.attempts | length) attempt\(if (.attempts | length) == 1 then "" else "s" end))",
      (.attempts[] |
        "  \(.id) [\(.status)]"
        + (if (.scope != null or .component != null) then " {\(.scope // "-")/\(.component // "-")}" else "" end)
        + " target=\(.target) model=\(.model) harness=\(.harness) domain=\(.domain)"
        + (if (.pr // "") != "" then " pr=\(.pr)" else "" end)
        + (if (.commit // "") != "" then " commit=\(.commit)" else "" end),
        "    root_cause: \(.root_cause)",
        "    change: \(.change)",
        "    rationale: \(.rationale)",
        "    predicted: \(.predicted)",
        (.outcomes[] |
          "    outcome [\(.status)] (\(.ts)"
          + (if (.model // "") != "" then ", model=\(.model)" else "" end)
          + (if (.harness // "") != "" then ", harness=\(.harness)" else "" end)
          + (if (.domain // "") != "" then ", domain=\(.domain)" else "" end)
          + "): \(.observed)"
        )
      )
    end
  '
}

cmd_summary() {
  local as_json=0 folded summary_json

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json)    as_json=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *)         die "unknown option for summary: $1" ;;
    esac
  done

  require_jq
  check_ledger_path_safe

  folded=$(fold_attempts_json)
  summary_json=$(printf '%s\n' "$folded" | jq '
    {
      problems: ([.[].problem] | unique | length),
      attempts: length,
      pending: ([.[] | select(.status == "pending")] | length),
      confirmed: ([.[] | select(.status == "confirmed")] | length),
      revised: ([.[] | select(.status == "revised")] | length),
      regressed: ([.[] | select(.status == "regressed")] | length),
      reverted: ([.[] | select(.status == "reverted")] | length),
      by_scope: {
        invariant: ([.[] | select(.scope == "invariant")] | length),
        domain: ([.[] | select(.scope == "domain")] | length),
        unclassified: ([.[] | select(.scope == null)] | length)
      },
      by_component: {
        prompt: ([.[] | select(.component == "prompt")] | length),
        guardrail: ([.[] | select(.component == "guardrail")] | length),
        memory: ([.[] | select(.component == "memory")] | length),
        "tool-guidance": ([.[] | select(.component == "tool-guidance")] | length),
        subagent: ([.[] | select(.component == "subagent")] | length),
        skill: ([.[] | select(.component == "skill")] | length),
        script: ([.[] | select(.component == "script")] | length),
        plugin: ([.[] | select(.component == "plugin")] | length),
        unclassified: ([.[] | select(.component == null)] | length)
      },
      models: (([.[].model] + [.[].outcomes[]?.model // empty]) | map(select(length > 0)) | unique),
      harnesses: (([.[].harness] + [.[].outcomes[]?.harness // empty]) | map(select(length > 0)) | unique)
    }
  ') || die "failed to compute summary"

  if [ "$as_json" -eq 1 ]; then
    printf '%s\n' "$summary_json"
    return 0
  fi

  printf '%s\n' "$summary_json" | jq -r '
    "problems=\(.problems)",
    "attempts=\(.attempts)",
    "pending=\(.pending)",
    "confirmed=\(.confirmed)",
    "revised=\(.revised)",
    "regressed=\(.regressed)",
    "reverted=\(.reverted)",
    "by_scope=invariant:\(.by_scope.invariant),domain:\(.by_scope.domain),unclassified:\(.by_scope.unclassified)",
    "by_component=prompt:\(.by_component.prompt),guardrail:\(.by_component.guardrail),memory:\(.by_component.memory),tool-guidance:\(.by_component["tool-guidance"]),subagent:\(.by_component.subagent),skill:\(.by_component.skill),script:\(.by_component.script),plugin:\(.by_component.plugin),unclassified:\(.by_component.unclassified)",
    "models=\(.models | join(","))",
    "harnesses=\(.harnesses | join(","))"
  '
}

case "${1:-}" in
  record)
    shift
    cmd_record "$@"
    ;;
  outcome)
    shift
    cmd_outcome "$@"
    ;;
  list)
    shift
    cmd_list "$@"
    ;;
  summary)
    shift
    cmd_summary "$@"
    ;;
  -h|--help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
