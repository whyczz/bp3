# bp3 bash completion: static verbs/edges/flags, dynamic quest/node names.
# Candidates come from _bp3_candidates (words after bp3, last word is the
# current one); completion fails silently on any error.
# shellcheck shell=bash

_bp3_flags='--format --reason --commit --verdict --verify-verdict --mechanical --target --type --kind --allow-protected --max-iterations --outcome --note --file --fast --depends-on --mode --chapter --rule-ids --prepare-desk --base --prepare-grades --attempt --release-desk --show --expect-seq --skip-verify --skip-verify-map --skip-verify-reason'
_bp3_edges='handoff grade land approve iterate block resume'
_bp3_quest_verbs='c r d create read delete check'
_bp3_chapter_values='shape scope contract design decisions red_chair nodes'
_bp3_node_verbs='c r u d create read update delete dep approve diagram metrics scratchpad n'
_bp3_format_values='json table tree'
_bp3_sp_format_values='json md'
_bp3_verdict_values='ship needs_fix pass fail'
_bp3_kind_values='code direct research explore human-gate human-actor'
_bp3_sp_kind_values='fact gotcha handoff todo decision'
_bp3_sp_flags='--node --kind --key --id --refs --ref --author --body --json --reason --active --format -h --help'
_bp3_outcome_values='hit missed inconclusive'
_bp3_lifecycle_values='alpha beta prod'
_bp3_domain_values='llm-tool web-automation rich-web-ui'
_bp3_harness_values='pi claude codex muse agy all'
_bp3_tool_fmt_values='json table'
_bp3_collection_fmt_values='json table list'
_bp3_map_diagram_fmt_values='ascii mermaid json'
_bp3_teach_fmt_values='md json'
_bp3_red_ink_fmt_values='json table handoff'
_bp3_registry_type_values='tool service'
_bp3_role_values='correctness craft red-chair'
_bp3_stage_values='entry exit'
_bp3_pass_skills='quest map red-ink'
_bp3_brief_flags='--role --desk --out -h --help'

_bp3_words() {
  # Print the words of a space-separated list, one per line.
  local w
  # shellcheck disable=SC2086 # the list is split on purpose
  for w in $1; do printf '%s\n' "$w"; done
}

_bp3_filter() {
  # _bp3_filter <current>: print stdin lines starting with <current>.
  local cur="$1" line
  while IFS= read -r line; do
    case "$line" in
      "$cur"*) printf '%s\n' "$line" ;;
    esac
  done
}

_bp3_cmd() {
  if [ -n "${BP3_COMPLETION_BP3:-}" ]; then
    [ -x "$BP3_COMPLETION_BP3" ] || return 1
    printf '%s\n' "$BP3_COMPLETION_BP3"
  elif command -v bp3 >/dev/null 2>&1; then
    printf '%s\n' 'bp3'
  elif [ -x ./bin/bp3 ]; then
    printf '%s\n' './bin/bp3'
  else
    return 1
  fi
}

_bp3_quests() {
  local cmd
  cmd="$(_bp3_cmd)" || return 0
  command -v jq >/dev/null 2>&1 || return 0
  if [ "${#_bp3_cwd_args[@]}" -gt 0 ]; then
    "$cmd" "${_bp3_cwd_args[@]}" q r --format json 2>/dev/null | jq -r '.quests[]?.quest // empty' 2>/dev/null || true
  else
    "$cmd" q r --format json 2>/dev/null | jq -r '.quests[]?.quest // empty' 2>/dev/null || true
  fi
}

_bp3_nodes() {
  local cmd quest="$1"
  cmd="$(_bp3_cmd)" || return 0
  command -v jq >/dev/null 2>&1 || return 0
  if [ "${#_bp3_cwd_args[@]}" -gt 0 ]; then
    "$cmd" "${_bp3_cwd_args[@]}" q "$quest" r --format json 2>/dev/null | jq -r '.nodes[]?.node // empty' 2>/dev/null || true
  else
    "$cmd" q "$quest" r --format json 2>/dev/null | jq -r '.nodes[]?.node // empty' 2>/dev/null || true
  fi
}

_bp3_maps() {
  local cmd
  cmd="$(_bp3_cmd)" || return 0
  command -v jq >/dev/null 2>&1 || return 0
  if [ "${#_bp3_cwd_args[@]}" -gt 0 ]; then
    "$cmd" "${_bp3_cwd_args[@]}" map list --format json 2>/dev/null | jq -r '.maps[]?.id // empty' 2>/dev/null || true
  else
    "$cmd" map list --format json 2>/dev/null | jq -r '.maps[]?.id // empty' 2>/dev/null || true
  fi
}

_bp3_tools() {
  local cmd
  cmd="$(_bp3_cmd)" || return 0
  command -v jq >/dev/null 2>&1 || return 0
  if [ "${#_bp3_cwd_args[@]}" -gt 0 ]; then
    "$cmd" "${_bp3_cwd_args[@]}" tool list --format json 2>/dev/null | jq -r '.tools[]?.name // empty' 2>/dev/null || true
  else
    "$cmd" tool list --format json 2>/dev/null | jq -r '.tools[]?.name // empty' 2>/dev/null || true
  fi
}

_bp3_taste_flags() {
  case "$1:$2" in list:|status:|compare:) printf '%s\n' --format ;; esac
  printf '%s\n' -h --help
}

_bp3_taste_targets() {
  local cmd
  cmd="$(_bp3_cmd)" || return 0
  command -v jq >/dev/null 2>&1 || return 0
  if [ "${#_bp3_cwd_args[@]}" -gt 0 ]; then
    "$cmd" "${_bp3_cwd_args[@]}" taste list --format json 2>/dev/null |
      jq -r --arg verb "$1" '.providers[]? | if $verb=="status" then .repo else .tastes[] end' 2>/dev/null || true
  else
    "$cmd" taste list --format json 2>/dev/null |
      jq -r --arg verb "$1" '.providers[]? | if $verb=="status" then .repo else .tastes[] end' 2>/dev/null || true
  fi
}

_bp3_registry_entries() {
  local cmd
  cmd="$(_bp3_cmd)" || return 0
  command -v jq >/dev/null 2>&1 || return 0
  if [ "${#_bp3_cwd_args[@]}" -gt 0 ]; then
    "$cmd" "${_bp3_cwd_args[@]}" registry list --format json 2>/dev/null | jq -r '.entries[]?.name // empty' 2>/dev/null || true
  else
    "$cmd" registry list --format json 2>/dev/null | jq -r '.entries[]?.name // empty' 2>/dev/null || true
  fi
}

_bp3_is_verb() {
  case "$1" in
    c|create|r|read|u|update|d|delete) return 0 ;;
    *) return 1 ;;
  esac
}

_bp3_has_positional_after() {
  # _bp3_has_positional_after <start_idx> <end_idx> <words...> (0-based bash indices)
  local start="$1" end="$2"
  shift 2
  local -a ws=("$@")
  local i skip=0 tok
  for ((i = start; i <= end; i++)); do
    tok="${ws[$i]:-}"
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case "$tok" in
      --format|--reason|--commit|--verdict|--verify-verdict|--target|--type|--kind|--max-iterations|--outcome|--note|--file|--depends-on|--mode|--chapter|--rule-ids|--base|--attempt|--release-desk|--expect-seq|--skip-verify-map|--skip-verify-reason|--branch|--quest|--to|--from|--repo|--limit|--keep|--provides|--last|--ticket)
        skip=1 ;;
      -*|'') ;;
      *) return 0 ;;
    esac
  done
  return 1
}

_bp3_format_values_for() {
  # Print allowed --format values for the command in words[0..end] (in_sp=$1 end=$2)
  local in_sp_flag="$1" end="$2"
  shift 2
  local -a ws=("$@")
  local w0="${ws[0]:-}" w1="${ws[1]:-}" w2="${ws[2]:-}"
  if [ "$in_sp_flag" -eq 1 ]; then
    _bp3_words "$_bp3_sp_format_values"
  elif [ "$w0" = 'taste' ]; then
    case "$w1" in
      list) _bp3_words "$_bp3_collection_fmt_values" ;;
      status)
        if _bp3_has_positional_after 2 "$end" "${ws[@]}"; then
          _bp3_words "$_bp3_tool_fmt_values"
        else
          _bp3_words "$_bp3_collection_fmt_values"
        fi ;;
      compare) _bp3_words "$_bp3_tool_fmt_values" ;;
    esac
  elif [ "$w0" = 'red-ink' ] && [ "$w1" = 'status' ]; then
    _bp3_words "$_bp3_red_ink_fmt_values"
  elif [ "$w0" = 'tool' ] && [ "$w1" = 'teach' ]; then
    _bp3_words "$_bp3_teach_fmt_values"
  elif [ "$w0" = 'map' ] && [ "$w1" = 'diagram' ]; then
    _bp3_words "$_bp3_map_diagram_fmt_values"
  elif { [ "$w0" = 'tool' ] && [ "$w1" = 'list' ]; } \
    || { [ "$w0" = 'registry' ] && { [ "$w1" = 'list' ] || [ "$w1" = 'find' ]; }; } \
    || { [ "$w0" = 'map' ] && { [ "$w1" = 'list' ] || [ "$w1" = 'ls' ]; }; } \
    || { [ "$w0" = 'repo' ] && [ "$w1" = 'list' ]; } \
    || { [ "$w0" = 'ticket' ] && [ "$w1" = 'list' ]; } \
    || { [ "$w0" = 'pass' ] && [ "$w1" = 'list' ]; } \
    || { [ "$w0" = 'harness' ] && { [ "$w1" = 'desk' ] || [ "$w1" = 'd' ]; } && [ "$w2" = 'list' ]; } \
    || { [ "$w0" = 'worktree' ] && [ "$w1" = 'list' ]; }; then
    _bp3_words "$_bp3_collection_fmt_values"
  elif [ "$w0" = 'q' ] && { [ "$w1" = 'r' ] || [ "$w1" = 'read' ]; }; then
    if _bp3_has_positional_after 2 "$end" "${ws[@]}"; then
      _bp3_words "$_bp3_format_values"
    else
      _bp3_words "$_bp3_collection_fmt_values"
    fi
  elif [ "$w0" = 'q' ] && [ "$w1" = 'icebox' ] && { [ "$w2" = 'r' ] || [ "$w2" = 'read' ]; }; then
    if _bp3_has_positional_after 3 "$end" "${ws[@]}"; then
      _bp3_words "$_bp3_tool_fmt_values"
    else
      _bp3_words "$_bp3_collection_fmt_values"
    fi
  elif [ "$w0" = 'tool' ] || [ "$w0" = 'registry' ] || [ "$w0" = 'log' ] || [ "$w0" = 'release' ] \
    || [ "$w0" = 'config' ] || [ "$w0" = 'db' ] || [ "$w0" = 'warden' ] || [ "$w0" = 'ticket' ] || [ "$w0" = 'map' ]; then
    _bp3_words "$_bp3_tool_fmt_values"
  elif [ "$w0" = 'q' ] && { [ "$w1" = 'check' ] || [ "$w1" = 'approve' ]; }; then
    _bp3_words "$_bp3_tool_fmt_values"
  else
    _bp3_words "$_bp3_format_values"
  fi
}

# Only completed tokens precede the last (partial) word. No live quest reads.
_bp3_code_candidates() {
  local verb="$1" quest=0 node=0 kind=0
  if [ "$#" -eq 1 ]; then printf '%s\n' list show -h --help; return 0; fi
  shift
  case "$verb" in
    list) if [ "$#" -eq 1 ]; then printf '%s\n' -h --help; fi ;;
    show)
      if [ "$#" -eq 1 ]; then printf '%s\n' -h --help; return 0; fi
      case "$1" in ''|-*) return 0 ;; esac
      shift ;;
    *) return 0 ;;
  esac
  while [ "$#" -gt 1 ]; do
    case "$1" in
      --quest) [ "$quest" = 0 ] || return 0; quest=1 ;;
      --node) [ "$node" = 0 ] || return 0; node=1 ;;
      --kind)
        [ "$verb" = list ] && [ "$kind" = 0 ] || return 0
        if [ "$#" -eq 2 ]; then printf '%s\n' coding testing profiling reference; return 0; fi
        case "$2" in coding|testing|profiling|reference) kind=1 ;; *) return 0 ;; esac ;;
      *) return 0 ;;
    esac
    if [ "$#" -eq 2 ]; then return 0; fi
    case "$2" in ''|-*) return 0 ;; esac
    shift 2
  done
  if [ "$quest" = 0 ]; then printf '%s\n' --quest
  elif [ "$node" = 0 ]; then printf '%s\n' --node; fi
  if [ "$verb" = list ] && [ "$kind" = 0 ]; then printf '%s\n' --kind; fi
}

_bp3_candidates() {
  local -a _bp3_cwd_args=()
  local -a words=("$@")
  local n=${#words[@]}
  while [ "$n" -gt 1 ]; do
    if [ "${words[0]}" = '-C' ]; then
      if [ "$n" -eq 2 ]; then return 0; fi
      _bp3_cwd_args+=(-C "${words[1]}")
      words=("${words[@]:2}")
      n=${#words[@]}
    elif [[ "${words[0]}" == -C=* ]]; then
      _bp3_cwd_args+=("${words[0]}")
      words=("${words[@]:1}")
      n=${#words[@]}
    else
      break
    fi
  done
  if [ "$n" -eq 1 ]; then
    case "${words[0]}" in
      -C=*) return 0 ;;
    esac
  fi
  set -- "${words[@]}"
  local cur='' prev_last=''
  if [ "$n" -gt 0 ]; then cur="${words[$((n - 1))]}"; fi
  if [ "$n" -gt 1 ]; then prev_last="${words[$((n - 2))]}"; fi

  if [ "$n" -gt 1 ] && [ "$1" = code ]; then
    shift
    _bp3_code_candidates "$@" | _bp3_filter "$cur"
    return 0
  fi

  local in_sp=0 in_brief=0 w taste_fmt='' i
  if [ "${words[0]:-}" = 'q' ]; then
    for w in "${words[@]}"; do
      if [ "$w" = 'scratchpad' ]; then in_sp=1; fi
      if [ "$w" = 'brief' ]; then in_brief=1; fi
    done
  elif [ "${words[0]:-}" = 'taste' ]; then
    # Only completed arguments count; --format= may itself be the current word.
    for ((i = 2; i < n - 1; i++)); do
      case "${words[$i]}" in
        --format) if ((i + 1 < n - 1)); then taste_fmt="${words[$((i + 1))]}"; fi ;;
        --format=*) taste_fmt="${words[$i]#--format=}" ;;
      esac
    done
    if [ -n "$taste_fmt" ]; then
      case "$cur" in --format=*) return 0 ;; esac
      if [ "$prev_last" = '--format' ]; then return 0; fi
    fi
  fi

  case "$prev_last" in
    --format)
      _bp3_format_values_for "$in_sp" "$((n - 3))" "${words[@]}" | _bp3_filter "$cur"
      return 0 ;;
    --type)
      if [ "${words[0]:-}" = 'registry' ]; then _bp3_words "$_bp3_registry_type_values" | _bp3_filter "$cur"; fi
      return 0 ;;
    --verdict) _bp3_words "$_bp3_verdict_values" | _bp3_filter "$cur"; return 0 ;;
    --kind)
      if [ "$in_sp" -eq 1 ]; then _bp3_words "$_bp3_sp_kind_values" | _bp3_filter "$cur"
      elif [ "${words[0]:-}" = 'log' ]; then printf '%s\n' release commit quest red_ink map deploy ticket | _bp3_filter "$cur"
      else _bp3_words "$_bp3_kind_values" | _bp3_filter "$cur"; fi
      return 0 ;;
    --branches)
      if [ "${words[0]:-}" = 'log' ]; then printf '%s\n' all default | _bp3_filter "$cur"; fi
      return 0 ;;
    --outcome) _bp3_words "$_bp3_outcome_values" | _bp3_filter "$cur"; return 0 ;;
    --lifecycle) _bp3_words "$_bp3_lifecycle_values" | _bp3_filter "$cur"; return 0 ;;
    --domain) _bp3_words "$_bp3_domain_values" | _bp3_filter "$cur"; return 0 ;;
    --harness) _bp3_words "$_bp3_harness_values" | _bp3_filter "$cur"; return 0 ;;
    --chapter) _bp3_words "$_bp3_chapter_values" | _bp3_filter "$cur"; return 0 ;;
    --role) _bp3_words "$_bp3_role_values" | _bp3_filter "$cur"; return 0 ;;
    --stage) _bp3_words "$_bp3_stage_values" | _bp3_filter "$cur"; return 0 ;;
    --map) _bp3_maps | _bp3_filter "$cur"; return 0 ;;
    --reason|--commit|--target|--depends-on|--max-iterations|--note|--file|--branch|--base|--after-step|--key|--id|--refs|--ref|--author|--body|--json|--node|--lifecycle-note|--rule-ids|--desk|--out|--attempt|--release-desk|--expect-seq|--skip-verify-map|--skip-verify-reason|--ack-session|--ack-step|--preview-digest|--to|--from|--repo|--limit|--keep|--quest|--wave|--pivot|--owner-quote|--owner-lgtm|--diagnosis|--intent|--provides|--last|--ticket) return 0 ;;
  esac

  case "$cur" in
    --format=*)
      local v
      while IFS= read -r v; do
        [ -n "$v" ] && printf '%s\n' "--format=$v"
      done < <(_bp3_format_values_for "$in_sp" "$((n - 2))" "${words[@]}") | _bp3_filter "$cur"
      return 0 ;;
    --harness=*)
      local v
      for v in $_bp3_harness_values; do printf '%s\n' "--harness=$v"; done | _bp3_filter "$cur"
      return 0 ;;
    --verdict=*)
      local v
      for v in $_bp3_verdict_values; do printf '%s\n' "--verdict=$v"; done | _bp3_filter "$cur"
      return 0 ;;
    --role=*)
      local v
      for v in $_bp3_role_values; do printf '%s\n' "--role=$v"; done | _bp3_filter "$cur"
      return 0 ;;
    --*|-*)
      if [ "${words[0]}" = 'init-repo' ]; then printf '%s\n' --lifecycle --lifecycle-note --domain -h --help | _bp3_filter "$cur"
      elif [ "${words[0]}" = 'tool' ]; then
        case "${words[1]:-}" in
          list|check) printf '%s\n' --format -h --help | _bp3_filter "$cur" ;;
          teach) printf '%s\n' --format --offline -h --help | _bp3_filter "$cur" ;;
          install) printf '%s\n' --harness -h --help | _bp3_filter "$cur" ;;
          *) printf '%s\n' -h --help | _bp3_filter "$cur" ;;
        esac
      elif [ "${words[0]}" = 'taste' ]; then
        _bp3_taste_flags "${words[1]:-}" "$taste_fmt" | _bp3_filter "$cur"
      elif [ "${words[0]}" = 'registry' ]; then
        case "${words[1]:-}" in
          list) printf '%s\n' --type --format -h --help | _bp3_filter "$cur" ;;
          find) printf '%s\n' --provides --type --format -h --help | _bp3_filter "$cur" ;;
          status) printf '%s\n' --type --probe --format -h --help | _bp3_filter "$cur" ;;
          up) printf '%s\n' --all --type --target --ref --build --force --harness --no-check --dry-run --format -h --help | _bp3_filter "$cur" ;;
          rollback) printf '%s\n' --target --to --dry-run --format -h --help | _bp3_filter "$cur" ;;
          history) printf '%s\n' --target --last --format -h --help | _bp3_filter "$cur" ;;
          *) printf '%s\n' -h --help | _bp3_filter "$cur" ;;
        esac
      elif [ "${words[0]}" = 'log' ]; then
        printf '%s\n' --last --from --to --repo --kind --milestones --branches --mine --author --limit --format -h --help | _bp3_filter "$cur"
      elif [ "${words[0]}" = 'release' ]; then
        printf '%s\n' --map --commit --bump --target --remote --reason --tag --ff-only --no-gh --no-deploy --no-install --dry-run --publish-only --progress --ack-session --ack-step --preview-digest --format -h --help | _bp3_filter "$cur"
      elif [ "${words[0]}" = 'red-ink' ]; then
        case "${words[1]:-}" in
          start) printf '%s\n' --quest --map --map-only -h --help | _bp3_filter "$cur" ;;
          tick) printf '%s\n' --pivot -h --help | _bp3_filter "$cur" ;;
          advance) printf '%s\n' --owner-quote --owner-lgtm -h --help | _bp3_filter "$cur" ;;
          back) printf '%s\n' --to --reason -h --help | _bp3_filter "$cur" ;;
          resume) printf '%s\n' --diagnosis --owner-quote -h --help | _bp3_filter "$cur" ;;
          status) printf '%s\n' --format -h --help | _bp3_filter "$cur" ;;
          finish) printf '%s\n' --cancel -h --help | _bp3_filter "$cur" ;;
          *) printf '%s\n' -h --help | _bp3_filter "$cur" ;;
        esac
      elif [ "${words[0]}" = 'pass' ]; then
        case "${words[1]:-}" in
          list) printf '%s\n' --format -h --help | _bp3_filter "$cur" ;;
          render) printf '%s\n' --stage --quest --map --intent --force -h --help | _bp3_filter "$cur" ;;
          *) printf '%s\n' -h --help | _bp3_filter "$cur" ;;
        esac
      elif [ "${words[0]}" = 'db' ] && [ "${words[1]:-}" = 'backup' ]; then printf '%s\n' --to --keep -h --help | _bp3_filter "$cur"
      elif { [ "${words[0]}" = 'harness' ] && { [ "${words[1]:-}" = 'desk' ] || [ "${words[1]:-}" = 'd' ]; } && [ "${words[2]:-}" = 'list' ]; } || { [ "${words[0]}" = 'worktree' ] && [ "${words[1]:-}" = 'list' ]; }; then
        printf '%s\n' --quest --all --format -h --help | _bp3_filter "$cur"
      elif [ "${words[0]}" = 'q' ] && [ "${words[1]:-}" = 'check' ]; then printf '%s\n' --file --chapter --probe --format -h --help | _bp3_filter "$cur"
      elif [ "${words[0]}" = 'q' ] && [ "${words[1]:-}" = 'approve' ]; then printf '%s\n' --show --expect-seq --commit --reason --format -h --help | _bp3_filter "$cur"
      elif [ "$in_sp" -eq 1 ]; then _bp3_words "$_bp3_sp_flags" | _bp3_filter "$cur"
      elif [ "$in_brief" -eq 1 ]; then _bp3_words "$_bp3_brief_flags" | _bp3_filter "$cur"
      else _bp3_words "$_bp3_flags" | _bp3_filter "$cur"; fi
      return 0 ;;
  esac

  # Completed words before the current one.
  local -a a=()
  for ((i = 0; i < n - 1; i++)); do a+=("${words[$i]}"); done

  local has_g=0
  if [ "${#a[@]}" -gt 0 ] && { [ "${a[0]}" = 'q' ]; }; then
    has_g=1
    local -a rest=()
    local j
    for ((j = 1; j < ${#a[@]}; j++)); do rest+=("${a[$j]}"); done
    a=()
    for ((j = 0; j < ${#rest[@]}; j++)); do a+=("${rest[$j]}"); done
  fi

  if [ "$has_g" -eq 0 ]; then
    if [ "${#a[@]}" -eq 0 ]; then
      printf '%s\n' q code map red-ink pass tool registry taste log warden release db repo ticket init init-repo skills harness worktree config | _bp3_filter "$cur"
    elif [ "${a[0]}" = 'taste' ]; then
      if [ "${#a[@]}" -eq 1 ]; then
        printf '%s\n' list status review compare -h --help | _bp3_filter "$cur"
      else
        {
          case "${a[1]}" in
            status|review|compare)
              if [ "$taste_fmt" != list ] && ! _bp3_has_positional_after 2 "$((n - 2))" "${a[@]}"; then
                _bp3_taste_targets "${a[1]}"
              fi ;;
          esac
          _bp3_taste_flags "${a[1]}" "$taste_fmt"
        } | _bp3_filter "$cur"
      fi
    elif [ "${#a[@]}" -ge 1 ] && [ "${a[0]}" = 'log' ]; then
      printf '%s\n' --last --from --to --repo --kind --milestones --branches --mine --author --limit --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'registry' ]; then
      printf '%s\n' list find status up rollback history -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'registry' ]; then
      case "${a[1]}" in
        list) printf '%s\n' --type --format -h --help | _bp3_filter "$cur" ;;
        find) printf '%s\n' --provides --type --format -h --help | _bp3_filter "$cur" ;;
        status) { _bp3_registry_entries; printf '%s\n' --type --probe --format -h --help; } | _bp3_filter "$cur" ;;
        up) { _bp3_registry_entries; printf '%s\n' --all --type --target --ref --build --force --harness --no-check --dry-run --format -h --help; } | _bp3_filter "$cur" ;;
        rollback) { _bp3_registry_entries; printf '%s\n' --target --to --dry-run --format -h --help; } | _bp3_filter "$cur" ;;
        history) { _bp3_registry_entries; printf '%s\n' --target --last --format -h --help; } | _bp3_filter "$cur" ;;
      esac
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'tool' ]; then
      printf '%s\n' list teach install check -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'tool' ]; then
      case "${a[1]}" in
        list) printf '%s\n' --format -h --help | _bp3_filter "$cur" ;;
        teach) { _bp3_tools; printf '%s\n' --format --offline -h --help; } | _bp3_filter "$cur" ;;
        install) { _bp3_tools; printf '%s\n' --harness -h --help; } | _bp3_filter "$cur" ;;
        check) { _bp3_tools; printf '%s\n' --format -h --help; } | _bp3_filter "$cur" ;;
      esac
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'pass' ]; then
      printf '%s\n' list render -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'pass' ]; then
      case "${a[1]}" in
        list) printf '%s\n' --format -h --help | _bp3_filter "$cur" ;;
        render)
          if [ "${#a[@]}" -eq 2 ]; then
            _bp3_words "$_bp3_pass_skills" | _bp3_filter "$cur"
          else
            printf '%s\n' --stage --quest --map --intent --force -h --help | _bp3_filter "$cur"
          fi ;;
      esac
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'red-ink' ]; then
      printf '%s\n' start tick advance back resume status finish -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'red-ink' ]; then
      case "${a[1]}" in
        start) printf '%s\n' --quest --map --map-only -h --help | _bp3_filter "$cur" ;;
        tick) { _bp3_quests; _bp3_maps; printf '%s\n' --pivot -h --help; } | _bp3_filter "$cur" ;;
        advance) { _bp3_quests; _bp3_maps; printf '%s\n' --owner-quote --owner-lgtm -h --help; } | _bp3_filter "$cur" ;;
        back) { _bp3_quests; _bp3_maps; printf '%s\n' --to --reason -h --help; } | _bp3_filter "$cur" ;;
        resume) { _bp3_quests; _bp3_maps; printf '%s\n' --diagnosis --owner-quote -h --help; } | _bp3_filter "$cur" ;;
        status) { _bp3_quests; _bp3_maps; printf '%s\n' --format -h --help; } | _bp3_filter "$cur" ;;
        finish) { _bp3_quests; _bp3_maps; printf '%s\n' --cancel -h --help; } | _bp3_filter "$cur" ;;
      esac
    elif [ "${#a[@]}" -ge 1 ] && [ "${a[0]}" = 'init-repo' ]; then
      printf '%s\n' --lifecycle --lifecycle-note --domain -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'map' ]; then
      printf '%s\n' list ls r read diagram check wave start unlock merged wave-pass cancel -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'map' ]; then
      case "${a[1]}" in
        list|ls) printf '%s\n' --format -h --help | _bp3_filter "$cur" ;;
        r|read) { _bp3_maps; printf '%s\n' --branch --file --format --fast -h --help; } | _bp3_filter "$cur" ;;
        diagram|check|wave) { _bp3_maps; printf '%s\n' --branch --file --format -h --help; } | _bp3_filter "$cur" ;;
        start) { _bp3_maps; printf '%s\n' --branch --reason -h --help; } | _bp3_filter "$cur" ;;
        unlock) { _bp3_maps; printf '%s\n' --quest --reason -h --help; } | _bp3_filter "$cur" ;;
        merged) { _bp3_maps; printf '%s\n' --quest --commit --reason -h --help; } | _bp3_filter "$cur" ;;
        wave-pass) { _bp3_maps; printf '%s\n' --wave --commit --skip-verify --reason -h --help; } | _bp3_filter "$cur" ;;
        cancel) { _bp3_maps; printf '%s\n' --reason -h --help; } | _bp3_filter "$cur" ;;
      esac
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'warden' ]; then
      { printf '%s\n' human-log query; _bp3_quests; _bp3_maps; printf '%s\n' --session --last --all --no-sessions --format -h --help; } | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'warden' ] && [ "${a[1]}" = 'human-log' ]; then
      { _bp3_quests; _bp3_maps; printf '%s\n' --session --phase --after-step --limit --format -h --help; } | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'warden' ] && [ "${a[1]}" = 'query' ]; then
      printf '%s\n' latest --around --window --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'release' ]; then
      { _bp3_quests; printf '%s\n' --map --commit --ticket --auto --bump --target --remote --reason --tag --ff-only --no-gh --no-deploy --no-install --dry-run --publish-only --ack-session --ack-step --preview-digest --format -h --help; } | _bp3_filter "$cur"
    # SQLite control-plane doors: bp3 db (info, check, bp3 db backup, config), bp3 repo, bp3 ticket
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'db' ]; then
      printf '%s\n' info check backup config -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'db' ] && { [ "${a[1]}" = 'info' ] || [ "${a[1]}" = 'check' ]; }; then
      printf '%s\n' --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'db' ] && [ "${a[1]}" = 'backup' ]; then
      printf '%s\n' --to --keep -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'db' ] && [ "${a[1]}" = 'config' ]; then
      printf '%s\n' get set unset --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 3 ] && [ "${a[0]}" = 'db' ] && [ "${a[1]}" = 'config' ] && { [ "${a[2]}" = 'get' ] || [ "${a[2]}" = 'set' ] || [ "${a[2]}" = 'unset' ]; }; then
      printf '%s\n' backup_dir backup_keep setup_slow_s depth_cap | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'repo' ]; then
      printf '%s\n' add list remove -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'repo' ] && [ "${a[1]}" = 'add' ]; then
      printf '%s\n' --name -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'repo' ] && [ "${a[1]}" = 'list' ]; then
      printf '%s\n' --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'ticket' ]; then
      printf '%s\n' add list read claim unclaim "done" dismiss auto-land -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'ticket' ] && [ "${a[1]}" = 'add' ]; then
      printf '%s\n' --to --from --kind --title --body --auto-land -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'ticket' ] && [ "${a[1]}" = 'auto-land' ]; then
      printf '%s\n' --on --off -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'ticket' ] && [ "${a[1]}" = 'list' ]; then
      printf '%s\n' --to --from --status --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'ticket' ] && [ "${a[1]}" = 'read' ]; then
      printf '%s\n' --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'ticket' ] && [ "${a[1]}" = 'claim' ]; then
      printf '%s\n' --by -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'ticket' ] && { [ "${a[1]}" = 'unclaim' ] || [ "${a[1]}" = 'done' ] || [ "${a[1]}" = 'dismiss' ]; }; then
      printf '%s\n' --reason -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'config' ]; then
      printf '%s\n' --source --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'skills' ]; then
      printf '%s\n' install check prune-local | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'harness' ]; then
      printf '%s\n' desk d | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ] && [ "${a[0]}" = 'harness' ] && { [ "${a[1]}" = 'desk' ] || [ "${a[1]}" = 'd' ]; }; then
      printf '%s\n' derive create inspect remove prepare check exit release land list prune | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 3 ] && [ "${a[0]}" = 'harness' ] && { [ "${a[1]}" = 'desk' ] || [ "${a[1]}" = 'd' ]; } && [ "${a[2]}" = 'list' ]; then
      printf '%s\n' --quest --all --format -h --help | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 1 ] && [ "${a[0]}" = 'worktree' ]; then
      printf '%s\n' derive create inspect remove prepare check exit release land list prune | _bp3_filter "$cur"
    elif [ "${#a[@]}" -ge 2 ] && [ "${a[0]}" = 'worktree' ] && [ "${a[1]}" = 'list' ]; then
      printf '%s\n' --quest --all --format -h --help | _bp3_filter "$cur"
    fi
    return 0
  fi

  _bp3_cmd >/dev/null 2>&1 || return 0

  if [ "${#a[@]}" -eq 0 ]; then
    { _bp3_quests; printf '%s\n' check approve; } | _bp3_filter "$cur"
    return 0
  fi

  if [ "${a[0]}" = 'approve' ]; then
    if [ "${#a[@]}" -eq 1 ]; then
      { _bp3_quests; printf '%s\n' --show --expect-seq --commit --reason --format -h --help; } | _bp3_filter "$cur"
    elif [ "${#a[@]}" -eq 2 ]; then
      { _bp3_nodes "${a[1]}"; printf '%s\n' --show --expect-seq --commit --reason --format -h --help; } | _bp3_filter "$cur"
    else
      printf '%s\n' --show --expect-seq --commit --reason --format -h --help | _bp3_filter "$cur"
    fi
    return 0
  fi

  if [ "${a[0]}" = 'check' ]; then
    if [ "${#a[@]}" -eq 1 ]; then
      _bp3_quests | _bp3_filter "$cur"
    else
      printf '%s\n' --file --chapter --probe --format -h --help | _bp3_filter "$cur"
    fi
    return 0
  fi

  if _bp3_is_verb "${a[0]}"; then
    if [ "${#a[@]}" -eq 1 ]; then
      case "${a[0]}" in
        r|read|d|delete) _bp3_quests | _bp3_filter "$cur" ;;
        *) : ;;
      esac
    fi
    return 0
  fi

  # a[0] is a quest name.
  if [ "${#a[@]}" -eq 1 ]; then
    _bp3_words "$_bp3_node_verbs" | _bp3_filter "$cur"
    return 0
  fi

  if [ "${#a[@]}" -eq 2 ] && [ "${a[1]}" = 'scratchpad' ]; then
    printf '%s\n' add resolve read -h --help | _bp3_filter "$cur"
    return 0
  fi

  if [ "${#a[@]}" -ge 3 ] && [ "${a[1]}" = 'scratchpad' ]; then
    case "${a[2]}" in
      add) printf '%s\n' --node --kind --key --refs --ref --author --body --json -h --help | _bp3_filter "$cur" ;;
      resolve) printf '%s\n' --key --id --reason --author -h --help | _bp3_filter "$cur" ;;
      read) printf '%s\n' --active --node --kind --format -h --help | _bp3_filter "$cur" ;;
    esac
    return 0
  fi

  if [ "${#a[@]}" -eq 2 ] && [ "${a[1]}" = 'n' ]; then
    _bp3_nodes "${a[0]}" | _bp3_filter "$cur"
    return 0
  fi

  if [ "${#a[@]}" -eq 3 ] && [ "${a[1]}" = 'n' ]; then
    printf '%s\n' r e brief | _bp3_filter "$cur"
    return 0
  fi

  if [ "${#a[@]}" -ge 4 ] && [ "${a[1]}" = 'n' ] && [ "${a[3]}" = 'brief' ]; then
    _bp3_words "$_bp3_brief_flags" | _bp3_filter "$cur"
    return 0
  fi

  if [ "${#a[@]}" -eq 4 ] && [ "${a[1]}" = 'n' ] && [ "${a[3]}" = 'e' ]; then
    _bp3_words "$_bp3_edges" | _bp3_filter "$cur"
    return 0
  fi

  if [ "${#a[@]}" -eq 2 ]; then
    case "${a[1]}" in
      r|read|d|delete|u|update|approve) _bp3_nodes "${a[0]}" | _bp3_filter "$cur" ;;
      *) : ;;
    esac
    return 0
  fi

  if [ "${#a[@]}" -eq 3 ] && { [ "${a[1]}" = 'u' ] || [ "${a[1]}" = 'update' ]; }; then
    _bp3_words "$_bp3_edges" | _bp3_filter "$cur"
    return 0
  fi

  return 0
}

_bp3() {
  local cur="${COMP_WORDS[COMP_CWORD]}"
  local -a cands=()
  local line
  while IFS= read -r line; do
    [ -n "$line" ] && cands+=("$line")
  done < <(_bp3_candidates "${COMP_WORDS[@]:1}" 2>/dev/null)
  COMPREPLY=()
  if [ "${#cands[@]}" -gt 0 ]; then
    # Candidates already match the current word; compgen keeps COMPREPLY exact.
    while IFS= read -r line; do
      COMPREPLY+=("$line")
    done < <(compgen -W "${cands[*]}" -- "$cur" 2>/dev/null)
  fi
  return 0
}

complete -F _bp3 bp3 2>/dev/null || true
