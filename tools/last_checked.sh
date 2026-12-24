#!/usr/bin/env bash
# Fail if no run of the API check has reached INE in the last DAYS days.
#
#     GH_REPO=randsley/PortugalINE.jl tools/last_checked.sh [DAYS]
#
# tools/check_api.jl does not fail when INE cannot be reached, so something else
# has to notice when that goes on for too long. The default, 20 days, makes the
# third weekly miss in a row fail whatever hour the scheduled runs start.
#
# A run reached INE if its step "INE was checked" succeeded. Runs from before
# that step existed count if they passed.
set -euo pipefail
days="${1:-20}"
since="$(jq -rn --argjson d "$days" 'now - $d * 86400 | floor | todate')"
ids="$(gh api "repos/$GH_REPO/actions/workflows/api-check.yml/runs?created=%3E%3D$since&per_page=100" \
         --jq '.workflow_runs[] | "\(.id) \(.created_at)"')"
while read -r id created; do
  [ -n "$id" ] || continue
  n="$(gh api "repos/$GH_REPO/actions/runs/$id/jobs?filter=all" --jq '
    [.jobs[] | select(
       any(.steps[]; .name == "INE was checked" and .conclusion == "success") or
       (.conclusion == "success" and all(.steps[]; .name != "INE was checked")))] | length')"
  if [ "$n" -gt 0 ]; then
    echo "INE's API was last checked by run $id, started $created."
    exit 0
  fi
done <<< "$ids"
echo "::error::INE's API has not been checked since before $since: no run could reach INE. Run tools/check_api.jl from another network."
exit 1
