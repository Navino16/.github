#!/usr/bin/env bash
# Usage: scripts/apply-ruleset.sh [--dry-run] [--e2e] [--check NAME]... <owner/repo>
# Creates or updates the repository's ruleset from rulesets/main-develop.json (matched by name),
# then removes any classic branch protection of main and develop, which the ruleset replaces.
# --check adds a required check of the repository's own GitHub Actions jobs, such as Integration.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { echo "usage: $0 [--dry-run] [--e2e] [--check NAME]... <owner/repo>" >&2; exit 2; }

dry_run=false
checks=()
repo=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=true; shift ;;
    --e2e) checks+=("ci / E2E"); shift ;;
    --check) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; checks+=("$2"); shift 2 ;;
    -*) usage ;;
    *) [ -z "$repo" ] || usage; repo="$1"; shift ;;
  esac
done
[ -n "$repo" ] || usage

# 15368 is the GitHub Actions app, which publishes the checks of workflow jobs.
ruleset="$(jq '
  .rules |= map(if .type == "required_status_checks"
    then .parameters.required_status_checks += ([$ARGS.positional[] | {context: ., integration_id: 15368}])
      | .parameters.required_status_checks |= unique_by(.context)
    else . end)
' --args "${checks[@]}" <rulesets/main-develop.json)"

if $dry_run; then
  echo "$ruleset"
  exit 0
fi

name="$(jq -r .name <<<"$ruleset")"
if ! existing="$(gh api "repos/$repo/rulesets" 2>&1)"; then
  echo "::error::Cannot read the rulesets of $repo: $existing" >&2
  echo "Rulesets on a private repository need GitHub Pro." >&2
  exit 1
fi
id="$(jq -r --arg name "$name" '.[] | select(.name == $name) | .id' <<<"$existing")"

# The ruleset requires the CodeQL check, which only runs once apply-settings.sh has turned on the default setup.
if [ "$(gh api "repos/$repo/code-scanning/default-setup" --jq .state 2>/dev/null)" != configured ]; then
  echo "::warning::CodeQL default setup is not configured on $repo: run apply-settings.sh first, or pull requests wait for a CodeQL check that never runs" >&2
fi

if [ -n "$id" ]; then
  gh api -X PUT "repos/$repo/rulesets/$id" --input - <<<"$ruleset" >/dev/null
  echo "Updated ruleset '$name' ($id) on $repo"
else
  id="$(gh api -X POST "repos/$repo/rulesets" --input - --jq .id <<<"$ruleset")"
  echo "Created ruleset '$name' ($id) on $repo"
fi

# A classic protection left in place keeps requiring the checks of the old CI, which no job publishes any more.
for branch in main develop; do
  if gh api "repos/$repo/branches/$branch/protection" >/dev/null 2>&1; then
    gh api -X DELETE "repos/$repo/branches/$branch/protection" >/dev/null
    echo "Removed the classic branch protection of $branch on $repo"
  fi
done
