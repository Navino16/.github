#!/usr/bin/env bash
# Usage: scripts/sync-repo.sh [--dry-run] [--apply labels,kit,ruleset,settings] [--kit-ref REF|worktree] (--all | <owner/repo>...)
# Reports how each repository drifts from the kit; nothing is written unless --apply names the part and --dry-run is absent.
# The block and the caller workflows come from the last release tag (VERSION), whatever the checked out branch.
# Caller workflows are only reported: each repository sets its own inputs in them.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { echo "usage: $0 [--dry-run] [--apply labels,kit,ruleset,settings] [--kit-ref REF|worktree] (--all | <owner/repo>...)" >&2; exit 2; }

apply=""
dry_run=false
kit_ref="$(cat VERSION)"
all=false
repos=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=true; shift ;;
    --all) all=true; shift ;;
    --apply) [ "$#" -ge 2 ] || usage; apply="$2"; shift 2 ;;
    --kit-ref) [ "$#" -ge 2 ] || usage; kit_ref="$2"; shift 2 ;;
    -*) usage ;;
    *) repos+=("$1"); shift ;;
  esac
done
{ $all && [ "${#repos[@]}" -eq 0 ]; } || { ! $all && [ "${#repos[@]}" -gt 0 ]; } || usage
for part in ${apply//,/ }; do
  case "$part" in labels | kit | ruleset | settings) ;; *) usage ;; esac
done
applies() { [[ ",$apply," == *",$1,"* ]]; }
# Under --dry-run, an applied part only says what it would do.
would() { $dry_run && echo "  $1: would $2 (--dry-run)"; }

version="$(cat VERSION)"
block_path=.github/repo-kit.md
import_line="@$block_path"
ruleset_name="$(jq -r .name rulesets/main-develop.json)"

if [ "$kit_ref" = worktree ]; then
  kit_file() { cat "$1"; }
  templates() { ls templates/workflows/*.yml; }
else
  git rev-parse --verify --quiet "$kit_ref^{commit}" >/dev/null \
    || { echo "error: $kit_ref not found; run git fetch --tags, or pass --kit-ref" >&2; exit 2; }
  kit_file() { git show "$kit_ref:$1"; }
  templates() { git ls-tree --name-only "$kit_ref" templates/workflows/ | grep '\.yml$'; }
  # apply-ruleset.sh and apply-settings.sh read this checkout, not the tag.
  if ! git diff --quiet "$kit_ref" -- rulesets settings; then
    echo "warning: rulesets/ or settings/ differ from $kit_ref; the ruleset and settings are compared with this checkout" >&2
    if applies ruleset || applies settings; then
      echo "error: --apply ruleset or settings would apply what $kit_ref does not hold" >&2
      exit 2
    fi
  fi
fi

# Compares a ruleset with the kit's on the fields the kit sets: GitHub adds ids, links and default parameters.
normalize='
def checks: if .type == "required_status_checks" then .parameters.required_status_checks |= sort_by(.context) else . end;
{enforcement, conditions,
 bypass_actors: ((.bypass_actors // []) | map({actor_id, actor_type, bypass_mode}) | sort_by(.actor_type, .actor_id)),
 rules: ([.rules[] | checks | . as $rule
   | ([$want.rules[] | select(.type == $rule.type)][0].parameters) as $keep
   | {type, parameters: (if $keep == null then .parameters
       else ((.parameters // {}) | with_entries(select(.key as $k | $keep | has($k)))) end)}] | sort_by(.type))}'

# The branch the kit is read from and pull requests go to: develop under git-flow, the default branch otherwise
# (a repository listed in STANDARDS.md without develop, such as datsite-docker on master).
base_branch() {
  if gh api "repos/$1/git/ref/heads/develop" >/dev/null 2>&1; then echo develop; else gh api "repos/$1" --jq .default_branch 2>/dev/null; fi
}
base=develop
contents() { gh api "repos/$repo/contents/$1?ref=$base" 2>/dev/null; }
decode() { jq -r .content | base64 -d; }

put_file() { # branch, path, content, message, sha of the file on the base branch or empty
  jq -n --arg branch "$1" --arg content "$(printf '%s\n' "$3" | base64 -w0)" --arg message "$4" --arg sha "$5" \
    '{branch: $branch, content: $content, message: $message} + (if $sha != "" then {sha: $sha} else {} end)' \
    | gh api -X PUT "repos/$repo/contents/$2" --input - >/dev/null
}

sync_labels() {
  local kit_labels current missing
  kit_labels="$(mktemp)"
  kit_file labels.json >"$kit_labels"
  current="$(gh api "repos/$repo/labels?per_page=100")"
  missing="$(jq -r --slurpfile kit "$kit_labels" '
    (map({key: (.name | ascii_downcase), value: .}) | from_entries) as $have
    | $kit[0][] | . as $want | $have[.name | ascii_downcase] as $got
    | if $got == null then "\(.name) (missing)"
      elif ($got.color | ascii_downcase) != ($want.color | ascii_downcase) or ($got.description // "") != ($want.description // "")
      then "\(.name) (color or description)"
      else empty end' <<<"$current")"
  if [ -z "$missing" ]; then
    echo "  labels: match"
  else
    echo "  labels: differ"
    sed 's/^/    /' <<<"$missing"
    if applies labels && ! would labels sync; then
      actions/sync-labels/sync-labels.sh "$kit_labels" "$repo" >/dev/null
      echo "  labels: synced"
    fi
  fi
  rm -f "$kit_labels"
}

# Set by sync_block for sync_kit: the block file and the CLAUDE.md to write, if any.
block_json=""
claude_json=""
new_claude=""

sync_block() {
  local current="" claude="" kit_block
  block_json=""
  claude_json=""
  new_claude=""
  kit_block="$(kit_file claude-block.md)"
  if block_json="$(contents "$block_path")"; then
    current="$(decode <<<"$block_json")"
    if [ "$current" = "$kit_block" ]; then
      echo "  block: up to date ($version)"
    else
      echo "  block: $(grep -oE 'repo-kit:start [^ ]+' <<<"$current" | cut -d' ' -f2 || echo unknown) -> $version"
    fi
  else
    block_json=""
    echo "  block: $block_path missing"
  fi

  if claude_json="$(contents CLAUDE.md)"; then
    claude="$(decode <<<"$claude_json")"
    if grep -qxF "$import_line" <<<"$claude"; then
      echo "  CLAUDE.md: imports $block_path"
    else
      echo "  CLAUDE.md: does not import $block_path"
      if grep -q '<!-- repo-kit:start' <<<"$claude"; then
        new_claude="$(awk -v line="$import_line" '
          /<!-- repo-kit:start/ { print line; skip = 1; next }
          /<!-- repo-kit:end -->/ { skip = 0; next }
          !skip' <<<"$claude")"
      else
        new_claude="$(printf '%s\n\n%s' "$claude" "$import_line")"
      fi
    fi
  else
    claude_json=""
    echo "  CLAUDE.md: not in git, check that the local copy imports the block ($import_line or its path from a parent folder)"
  fi

}

sync_workflows() {
  local template name json current refs diff_out
  for template in $(templates); do
    name="$(basename "$template")"
    if json="$(contents ".github/workflows/$name")"; then
      current="$(decode <<<"$json")"
      # Renovate moves the kit references: only the rest of the file is compared.
      refs="$(grep -oE 'Navino16/\.github[^@[:space:]]*@[0-9]+\.[0-9]+\.[0-9]+' <<<"$current" | sed 's/.*@//' | sort -u | paste -sd, || true)"
      case "$refs" in "" | "$version") refs="" ;; *) refs=" (references the kit at $refs)" ;; esac
      if diff_out="$(diff -u --label "kit/$name" --label "$repo/$name" <(kit_file "$template") \
        <(sed -E "s#(Navino16/\.github[^@[:space:]]*)@[0-9]+\.[0-9]+\.[0-9]+#\1@$version#g" <<<"$current"))"; then
        echo "  workflows/$name: matches the template$refs"
      else
        echo "  workflows/$name: differs from the template$refs"
        sed 's/^/    /' <<<"$diff_out"
      fi
    else
      echo "  workflows/$name: missing"
    fi
  done
}

# Every reference to the kit (workflows, Renovate preset) moved to $version.
kit_refs() {
  sed -E "s#(Navino16/\.github[^@[:space:]\"]*)@[0-9]+\.[0-9]+\.[0-9]+#\1@$version#g; s#(github>Navino16/\.github)\#[0-9]+\.[0-9]+\.[0-9]+#\1\#$version#g"
}

# One pull request with the block, the import and every kit reference at $version. A workflow that is an exact
# copy of a template at the kit version it references becomes the new template; the others only get new references.
sync_kit() {
  applies kit || return 0
  local paths=() shas=() path json current new name old dir
  dir="$(mktemp -d)"
  add() { paths+=("$1"); printf '%s' "$2" >"$dir/${#paths[@]}"; shas+=("$3"); }

  new="$(kit_file claude-block.md)"
  current=""
  [ -z "$block_json" ] || current="$(decode <<<"$block_json")"
  [ "$current" = "$new" ] || add "$block_path" "$new" "$([ -z "$block_json" ] || jq -r .sha <<<"$block_json")"
  [ -z "$new_claude" ] || add CLAUDE.md "$new_claude" "$(jq -r .sha <<<"$claude_json")"

  for path in renovate.json renovate.json5 .github/renovate.json .github/renovate.json5; do
    json="$(contents "$path")" || continue
    current="$(decode <<<"$json")"
    new="$(kit_refs <<<"$current")"
    [ "$current" = "$new" ] || add "$path" "$new" "$(jq -r .sha <<<"$json")"
  done

  for name in $(contents .github/workflows | jq -r '.[].name | select(test("\\.ya?ml$"))' || true); do
    path=".github/workflows/$name"
    json="$(contents "$path")" || continue
    current="$(decode <<<"$json")"
    new="$(kit_refs <<<"$current")"
    old="$(grep -oE 'Navino16/\.github[^@[:space:]]*@[0-9]+\.[0-9]+\.[0-9]+' <<<"$current" | sed 's/.*@//' | sort -u || true)"
    if [ -n "$old" ] && [ "$(wc -l <<<"$old")" -eq 1 ] && [ "$(git show "$old:templates/workflows/$name" 2>/dev/null)" = "$current" ]; then
      new="$(kit_file "templates/workflows/$name")"
    fi
    [ "$current" = "$new" ] || add "$path" "$new" "$(jq -r .sha <<<"$json")"
  done

  if [ "${#paths[@]}" -eq 0 ]; then
    echo "  kit: up to date, no pull request"
    rm -rf "$dir"
    return 0
  fi
  if would kit "open a pull request with ${#paths[@]} files"; then
    printf '    %s\n' "${paths[@]}"
    rm -rf "$dir"
    return 0
  fi
  # GitHub refuses a change to a workflow from a token without the workflow scope (HTTP 404).
  local scopes
  if printf '%s\n' "${paths[@]}" | grep -q '^\.github/workflows/' \
    && scopes="$(gh api -i user 2>/dev/null | tr -d '\r' | sed -n 's/^[Xx]-[Oo][Aa]uth-[Ss]copes: //p')" && [ -n "$scopes" ] \
    && ! grep -qw workflow <<<"${scopes//,/ }"; then
    echo "  kit: the gh token lacks the workflow scope, nothing pushed; run: gh auth refresh -h github.com -s workflow" >&2
    rm -rf "$dir"
    return 1
  fi
  local branch="fix/repo-kit-$version" base_sha i url
  base_sha="$(gh api "repos/$repo/git/ref/heads/$base" | jq -r .object.sha)"
  if ! jq -n --arg ref "refs/heads/$branch" --arg sha "$base_sha" '{ref: $ref, sha: $sha}' \
    | gh api -X POST "repos/$repo/git/refs" --input - >/dev/null 2>&1; then
    echo "  kit: cannot create $branch (it may already exist), nothing pushed"
    rm -rf "$dir"
    return 0
  fi
  for i in "${!paths[@]}"; do
    put_file "$branch" "${paths[$i]}" "$(cat "$dir/$((i + 1))")" "Move ${paths[$i]} to the Navino16/.github kit $version" "${shas[$i]}"
  done
  rm -rf "$dir"
  url="$(jq -n --arg head "$branch" --arg base "$base" --arg version "$version" --arg files "$(printf -- '- `%s`\n' "${paths[@]}")" \
    '{title: "ci: move to the Navino16/.github kit \($version)", head: $head, base: $base,
      body: "Generated by `scripts/sync-repo.sh` of Navino16/.github: moves the shared block, its import and every reference to the kit to \($version).\n\n\($files)"}' \
    | gh api -X POST "repos/$repo/pulls" --input - | jq -r '.html_url // empty')"
  echo "  kit: pull request opened ${url} (${#paths[@]} files)"
}

sync_ruleset() {
  local list id existing="" desired check kept=() extra=() diff_out branch protected=()
  if ! list="$(gh api "repos/$repo/rulesets" 2>/dev/null)"; then
    echo "  ruleset: unavailable (a private repository needs GitHub Pro)"
    return 0
  fi
  for branch in main develop; do
    if gh api "repos/$repo/branches/$branch/protection" >/dev/null 2>&1; then
      protected+=("$branch")
    fi
  done
  id="$(jq -r --arg name "$ruleset_name" '.[] | select(.name == $name) | .id' <<<"$list")"
  if [ -n "$id" ]; then
    existing="$(gh api "repos/$repo/rulesets/$id")"
    # Required checks beyond the kit's belong to the repository (ci / E2E, its own jobs) and are kept.
    while IFS= read -r check; do
      [ -n "$check" ] || continue
      kept+=("$check")
      extra+=(--check "$check")
    done < <(jq -r --slurpfile kit rulesets/main-develop.json '
      ([$kit[0].rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context]) as $base
      | .rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context
      | select(. as $c | $base | index($c) | not)' <<<"$existing")
  fi
  desired="$(scripts/apply-ruleset.sh --dry-run "${extra[@]}" "$repo")"
  if [ -z "$existing" ]; then
    echo "  ruleset: $ruleset_name missing"
  elif diff_out="$(diff -u --label kit --label "$repo" \
    <(jq -S --argjson want "$desired" "$normalize" <<<"$desired") \
    <(jq -S --argjson want "$desired" "$normalize" <<<"$existing"))"; then
    local IFS=,
    echo "  ruleset: matches${kept[*]:+ (repository checks kept: ${kept[*]})}"
    unset IFS
    [ "${#protected[@]}" -gt 0 ] || return 0
  else
    echo "  ruleset: differs"
    sed 's/^/    /' <<<"$diff_out"
  fi
  for branch in "${protected[@]}"; do
    echo "  ruleset: classic branch protection on $branch, which the ruleset replaces"
  done
  if applies ruleset && ! would ruleset apply; then
    scripts/apply-ruleset.sh "${extra[@]}" "$repo" | sed 's/^/  ruleset: /'
  fi
}

sync_settings() {
  local out branch
  # The default branch is chosen at the adoption (apply-settings.sh --default-branch): the report keeps it.
  branch="$(gh api "repos/$repo" --jq .default_branch)"
  out="$(scripts/apply-settings.sh --dry-run --default-branch "$branch" "$repo")"
  if grep -q 'already matches' <<<"$out"; then
    echo "  settings: match"
    return 0
  fi
  echo "  settings: differ"
  tail -n +2 <<<"$out" | sed 's/^/  /'
  if applies settings && ! would settings apply; then
    scripts/apply-settings.sh --default-branch "$branch" "$repo" | tail -n 1 | sed 's/^/  settings: /'
  fi
}

if $all; then
  adopted=()
  others=()
  while IFS= read -r candidate; do
    base="$(base_branch "$candidate" || true)"
    if repo="$candidate" contents "$block_path" >/dev/null; then adopted+=("$candidate"); else others+=("$candidate"); fi
  done < <(gh api --paginate "user/repos?affiliation=owner&per_page=100" \
    | jq -r '.[] | select((.archived or .fork) | not) | select(.name != ".github") | .full_name' | sort)
  echo "Repositories with $block_path: ${#adopted[@]}"
  [ "${#others[@]}" -eq 0 ] || echo "Not adopted: ${others[*]}"
  repos=("${adopted[@]}")
fi

failed=0
for repo in "${repos[@]}"; do
  echo "== $repo"
  base="$(base_branch "$repo" || true)"
  if [ -z "$base" ]; then
    echo "  error: cannot read the repository" >&2
    failed=1
    continue
  fi
  [ "$base" = develop ] || echo "  base: $base (no develop branch)"
  # A subshell on either side of || would run without errexit.
  # The settings turn on CodeQL, whose check the ruleset requires: they come first.
  set +e
  (set -e; sync_labels; sync_block; sync_workflows; sync_kit; sync_settings; sync_ruleset)
  status=$?
  set -e
  [ "$status" -eq 0 ] || { echo "  error: $repo stopped on a failure" >&2; failed=1; }
done
exit "$failed"
