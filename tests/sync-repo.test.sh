#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/.."

SCRIPT=scripts/sync-repo.sh
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export PATH="$PWD/tests/fake-gh:$PATH" FAKE_GH_LOG="$TMP/log"
. tests/fake-gh/fixtures.sh
failures=0
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
pass() { echo "ok: $1"; }
run() { : >"$FAKE_GH_LOG"; FAKE_GH_DIR="$1" bash "$SCRIPT" --kit-ref worktree "${@:2}" 2>&1; }
has() { grep -qF -- "$2" <<<"$1" && pass "$3" || fail "$3: $1"; }
lacks() { ! grep -qF -- "$2" <<<"$1" && pass "$3" || fail "$3: $1"; }
written() { grep -F "$1" "$FAKE_GH_LOG" || true; }

file_json() { # path to a file whose content is served
  jq -n --arg content "$(base64 -w0 "$1")" --arg sha "sha-$(basename "$1")" '{content: $content, sha: $sha}'
}
serve() { # dir, repository path, local file
  file_json "$3" >"$1/contents_${2//\//_}.json"
}
conforming() { # dir: a repository in line with the kit
  settings_fixture "$1" public
  echo '{"object": {"sha": "develop-sha"}}' >"$1/git_ref_heads_develop.json"
  jq 'map(. + {color: (.color | ascii_upcase), id: 1})' labels.json >"$1/labels.json"
  serve "$1" .github/repo-kit.md claude-block.md
  printf '# Project\n\n@.github/repo-kit.md\n' >"$TMP/claude-ok.md"
  serve "$1" CLAUDE.md "$TMP/claude-ok.md"
  for template in templates/workflows/*.yml; do
    serve "$1" ".github/workflows/$(basename "$template")" "$template"
  done
  ls templates/workflows | jq -R '{name: .}' | jq -s . >"$1/contents_.github_workflows.json"
  echo '[{"id": 7, "name": "Main/Develop"}]' >"$1/rulesets.json"
  jq '. + {id: 7, source: "owner/repo", node_id: "RRS_7"}
    | .rules |= map(if .type == "pull_request" then .parameters.automatic_copilot_code_review_enabled = false else . end)' \
    rulesets/main-develop.json >"$1/rulesets_7.json"
}

conforming "$TMP/ok"
out="$(run "$TMP/ok" owner/repo)" || fail "conforming repository exits 0"
has "$out" "block: up to date" "block up to date"
has "$out" "CLAUDE.md: imports .github/repo-kit.md" "import found"
lacks "$out" "differs" "workflows and ruleset match, ignoring the fields GitHub adds"
has "$out" "settings: match" "settings match"
has "$out" "labels: match" "labels match, whatever the case of the color"
[ ! -s "$FAKE_GH_LOG" ] && pass "conforming repository: no write" || fail "wrote: $(cat "$FAKE_GH_LOG")"
out="$(run "$TMP/ok" --apply kit owner/repo)"
has "$out" "kit: up to date, no pull request" "kit up to date: no pull request"
[ ! -s "$FAKE_GH_LOG" ] && pass "kit up to date: no write" || fail "wrote: $(cat "$FAKE_GH_LOG")"

conforming "$TMP/drift"
sed 's/repo-kit:start [0-9.]*/repo-kit:start 1.0.0/; s/single line/two lines/' claude-block.md >"$TMP/old-block.md"
serve "$TMP/drift" .github/repo-kit.md "$TMP/old-block.md"
{ printf '# Project\n\n'; cat "$TMP/old-block.md"; printf '\nOwn rules\n'; } >"$TMP/claude-pasted.md"
serve "$TMP/drift" CLAUDE.md "$TMP/claude-pasted.md"
sed 's#ci.yml@[0-9.]*#ci.yml@0.9.0#' templates/workflows/ci.yml >"$TMP/ci-old-ref.yml"
serve "$TMP/drift" .github/workflows/ci.yml "$TMP/ci-old-ref.yml"
{ cat templates/workflows/close-issues.yml; echo '# local change'; } >"$TMP/close-issues.yml"
serve "$TMP/drift" .github/workflows/close-issues.yml "$TMP/close-issues.yml"
rm "$TMP/drift/contents_.github_workflows_scheduled.yml.json"
jq '.bypass_actors[0].bypass_mode = "pull_request"' "$TMP/drift/rulesets_7.json" >"$TMP/r" && mv "$TMP/r" "$TMP/drift/rulesets_7.json"
jq '.allow_merge_commit = true' "$TMP/drift/repo.json" >"$TMP/r" && mv "$TMP/r" "$TMP/drift/repo.json"
jq 'map(select(.name != "agent-log") | if .name == "bug" then .color = "000000" else . end)' "$TMP/drift/labels.json" >"$TMP/r" && mv "$TMP/r" "$TMP/drift/labels.json"
echo '{"url": "protection"}' >"$TMP/drift/branches_develop_protection.json"
printf '{\n  "extends": ["github>Navino16/.github#0.9.0"]\n}\n' >"$TMP/renovate.json"
serve "$TMP/drift" renovate.json "$TMP/renovate.json"
git show 1.2.0:templates/workflows/labels.yml >"$TMP/labels-1.2.0.yml"
serve "$TMP/drift" .github/workflows/labels.yml "$TMP/labels-1.2.0.yml"

for flags in "" "--dry-run"; do
  out="$(run "$TMP/drift" $flags owner/repo)"
  [ ! -s "$FAKE_GH_LOG" ] && pass "report only${flags:+ with $flags}: no write" || fail "report wrote: $(cat "$FAKE_GH_LOG")"
done
out="$(run "$TMP/drift" --dry-run --apply labels,kit,ruleset,settings owner/repo)" || fail "--dry-run --apply exits 0"
[ ! -s "$FAKE_GH_LOG" ] && pass "--dry-run --apply: no write" || fail "--dry-run --apply wrote: $(cat "$FAKE_GH_LOG")"
has "$out" "labels: would sync (--dry-run)" "labels not synced under --dry-run"
has "$out" "kit: would open a pull request with 5 files (--dry-run)" "kit pull request not opened under --dry-run"
has "$out" "    .github/repo-kit.md" "files of the kit pull request listed under --dry-run"
has "$out" "settings: would apply (--dry-run)" "settings not applied under --dry-run"
has "$out" "ruleset: would apply (--dry-run)" "ruleset not applied under --dry-run"
has "$out" "block: 1.0.0 -> $(cat VERSION)" "outdated block"
has "$out" "CLAUDE.md: does not import" "missing import"
has "$out" "workflows/ci.yml: matches the template (references the kit at 0.9.0)" "kit reference left to Renovate"
has "$out" "workflows/close-issues.yml: differs" "changed workflow"
has "$out" "+# local change" "workflow diff shown"
has "$out" "workflows/scheduled.yml: missing" "missing workflow"
has "$out" "ruleset: differs" "ruleset drift"
has "$out" "ruleset: classic branch protection on develop" "classic protection reported"
lacks "$out" "protection on main" "branch without classic protection not reported"
has "$out" "allow_merge_commit: true -> false" "settings drift"
has "$out" "agent-log (missing)" "missing label"
has "$out" "bug (color or description)" "changed label"

out="$(run "$TMP/drift" --apply kit owner/repo)" || fail "--apply kit exits 0"
branch="fix/repo-kit-$(cat VERSION)"
has "$(written 'POST git/refs')" "\"ref\":\"refs/heads/$branch\",\"sha\":\"develop-sha\"" "branch created from develop"
block_put="$(written 'PUT contents/.github/repo-kit.md')"
[ "$(sed 's/^PUT [^ ]* //' <<<"$block_put" | jq -r .content | base64 -d)" = "$(cat claude-block.md)" ] \
  && pass "block written as the kit's" || fail "block content: $block_put"
has "$block_put" "\"sha\":\"sha-old-block.md\"" "block update carries the file sha"
claude="$(written 'PUT contents/CLAUDE.md' | sed 's/^PUT [^ ]* //' | jq -r .content | base64 -d)"
[ "$claude" = "$(printf '# Project\n\n@.github/repo-kit.md\n\nOwn rules')" ] \
  && pass "pasted block replaced by the import" || fail "CLAUDE.md: $claude"
has "$(written 'POST pulls')" "\"base\":\"develop\"" "pull request to develop"
put_content() { written "PUT contents/$1" | sed 's/^PUT [^ ]* //' | jq -r .content | base64 -d; }
has "$(put_content .github/workflows/ci.yml)" "ci.yml@$(cat VERSION)" "workflow reference moved"
has "$(put_content renovate.json)" "github>Navino16/.github#$(cat VERSION)" "Renovate preset moved"
[ "$(put_content .github/workflows/labels.yml)" = "$(cat templates/workflows/labels.yml)" ] \
  && pass "copy of an old template replaced by the new one" || fail "labels.yml: $(put_content .github/workflows/labels.yml)"
lacks "$(written 'PUT contents')" "close-issues.yml" "workflow with local changes and current references left alone"
lacks "$(cat "$FAKE_GH_LOG")" "rulesets" "--apply kit leaves the ruleset"
lacks "$(cat "$FAKE_GH_LOG")" "PATCH repo" "--apply kit leaves the settings"
lacks "$(cat "$FAKE_GH_LOG")" "DELETE" "--apply kit leaves the classic protection"

touch "$TMP/drift/fail_POST_git_refs"
out="$(run "$TMP/drift" --apply kit owner/repo)"
has "$out" "may already exist" "existing branch reported"
lacks "$(cat "$FAKE_GH_LOG")" "PUT contents" "existing branch: nothing pushed"
rm "$TMP/drift/fail_POST_git_refs"

out="$(run "$TMP/drift" --apply ruleset,settings owner/repo)" || fail "--apply ruleset,settings exits 0"
has "$(written 'PUT rulesets/7')" '"bypass_mode":"always"' "ruleset applied"
has "$(written 'PATCH repo')" '"allow_merge_commit":false' "settings applied"
has "$(written 'DELETE branches')" "DELETE branches/develop/protection" "classic protection removed with the ruleset"
lacks "$(cat "$FAKE_GH_LOG")" "git/refs" "--apply ruleset,settings leaves the kit pull request"
lacks "$(cat "$FAKE_GH_LOG")" "LABEL" "--apply ruleset,settings leaves the labels"

out="$(run "$TMP/drift" --apply labels owner/repo)" || fail "--apply labels exits 0"
[ "$(grep -c '^LABEL label create' "$FAKE_GH_LOG")" -eq "$(jq length labels.json)" ] && pass "every kit label synced" || fail "labels: $(cat "$FAKE_GH_LOG")"
has "$(cat "$FAKE_GH_LOG")" "LABEL label create agent-log" "missing label created"
lacks "$(cat "$FAKE_GH_LOG")" "git/refs" "--apply labels leaves the kit pull request"

conforming "$TMP/e2e"
jq '.rules |= map(if .type == "required_status_checks"
  then .parameters.required_status_checks += [{context: "ci / E2E", integration_id: 15368}, {context: "Integration", integration_id: 15368}] else . end)' \
  "$TMP/e2e/rulesets_7.json" >"$TMP/r" && mv "$TMP/r" "$TMP/e2e/rulesets_7.json"
has "$(run "$TMP/e2e" owner/repo)" "ruleset: matches (repository checks kept: ci / E2E,Integration)" "repository checks kept"

conforming "$TMP/legacy"
echo '{"url": "protection"}' >"$TMP/legacy/branches_main_protection.json"
out="$(run "$TMP/legacy" owner/repo)"
has "$out" "ruleset: matches" "matching ruleset still reported"
has "$out" "ruleset: classic branch protection on main" "classic protection next to a matching ruleset"
out="$(run "$TMP/legacy" --apply ruleset owner/repo)" || fail "--apply ruleset with a matching ruleset exits 0"
has "$(written 'DELETE')" "DELETE branches/main/protection" "classic protection removed next to a matching ruleset"

conforming "$TMP/develop-default"
jq '.default_branch = "develop" | .allow_merge_commit = true' "$TMP/develop-default/repo.json" >"$TMP/r" && mv "$TMP/r" "$TMP/develop-default/repo.json"
out="$(run "$TMP/develop-default" owner/repo)"
lacks "$out" "default_branch" "default branch other than main kept in the report"
has "$out" "allow_merge_commit: true -> false" "other settings still reported"
run "$TMP/develop-default" --apply settings owner/repo >/dev/null
lacks "$(written 'PATCH repo')" "default_branch" "--apply settings keeps the default branch"

conforming "$TMP/private"
rm "$TMP/private/rulesets.json" "$TMP/private/contents_CLAUDE.md.json"
out="$(run "$TMP/private" owner/repo)"
has "$out" "ruleset: unavailable" "private repository without rulesets"
has "$out" "CLAUDE.md: not in git" "CLAUDE.md outside git"

conforming "$TMP/head"
git show HEAD:claude-block.md >"$TMP/head-block.md"
serve "$TMP/head" .github/repo-kit.md "$TMP/head-block.md"
: >"$FAKE_GH_LOG"
has "$(FAKE_GH_DIR="$TMP/head" bash "$SCRIPT" --kit-ref HEAD owner/repo 2>&1)" "block: up to date" "--kit-ref reads the kit from git"
FAKE_GH_DIR="$TMP/ok" bash "$SCRIPT" --kit-ref no-such-ref owner/repo >/dev/null 2>&1
[ "$?" -eq 2 ] && pass "unknown kit ref exits 2" || fail "unknown kit ref did not exit 2"

mkdir -p "$TMP/all"
jq -n '[{full_name: "owner/a", name: "a"}, {full_name: "owner/b", name: "b"}, {full_name: "owner/c", name: "c", archived: true},
  {full_name: "owner/f", name: "f", fork: true}, {full_name: "owner/.github", name: ".github"}]
  | map({archived: false, fork: false} + .)' >"$TMP/all/user_repos.json"
conforming "$TMP/all/owner_a"
conforming "$TMP/all/owner_b"
rm "$TMP/all/owner_b/contents_.github_repo-kit.md.json"
out="$(run "$TMP/all" --all)" || fail "--all exits 0: $out"
has "$out" "Repositories with .github/repo-kit.md: 1" "--all counts the adopted repositories"
has "$out" "Not adopted: owner/b" "--all lists the others"
has "$out" "== owner/a" "--all reports the adopted repository"
lacks "$out" "== owner/b" "--all skips a repository without the block"
lacks "$out" "owner/c" "--all skips archived repositories"
lacks "$out" "owner/f" "--all skips forks"
run "$TMP/all" --all owner/a >/dev/null
[ "$?" -eq 2 ] && pass "--all with a repository exits 2" || fail "--all with a repository did not exit 2"

conforming "$TMP/master"
mv "$TMP/master/git_ref_heads_develop.json" "$TMP/master/git_ref_heads_master.json"
jq '.default_branch = "master"' "$TMP/master/repo.json" >"$TMP/r" && mv "$TMP/r" "$TMP/master/repo.json"
serve "$TMP/master" .github/repo-kit.md "$TMP/old-block.md"
out="$(run "$TMP/master" --apply kit owner/repo)" || fail "repository without develop exits 0: $out"
has "$out" "base: master (no develop branch)" "default branch used without develop"
has "$(written 'POST git/refs')" '"sha":"develop-sha"' "kit branch created from the default branch"
has "$(written 'POST pulls')" '"base":"master"' "kit pull request to the default branch"

mkdir -p "$TMP/nodevelop"
out="$(run "$TMP/nodevelop" owner/repo)"
[ "$?" -eq 1 ] && pass "unreadable repository exits 1" || fail "unreadable repository: $out"

for args in "" "--nope owner/repo" "--apply workflows owner/repo" "--apply"; do
  run "$TMP/ok" $args >/dev/null
  [ "$?" -eq 2 ] && pass "usage error exits 2: '$args'" || fail "usage error did not exit 2: '$args'"
done

[ "$failures" -eq 0 ] || { echo "$failures failure(s)"; exit 1; }
