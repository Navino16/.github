# Navino16/.github

Shared kit of Navino16's personal repositories: one place for the Renovate preset, the CI and build workflows, the labels, the issue and pull request templates and the standards every repository converges to.

Being the account's `.github` repository, it also gives its [default community health files](https://docs.github.com/en/communities/setting-up-your-project-for-healthy-contributions/creating-a-default-community-health-file) (issue forms, pull request template, security policy) to every repository that has none of its own.

Repositories always reference a release tag (`X.Y.Z`) of the kit, never a branch. Renovate moves these references in a single `repo-kit` pull request, at its next run after a kit release: the one-day wait and the Monday schedule of the preset do not apply to the kit.

What runs and when in an adopting repository: [docs/lifecycle.md](docs/lifecycle.md).

## Contents

| Path | What it is |
|---|---|
| `default.json` | Renovate preset: one-day minimum release age, patch, digest and pin updates grouped and auto-merged, minors grouped in one pull request to review, majors labelled `major`, vulnerability alerts at any time, dependency dashboard, schedules in Paris time, a patch proposed on its own while a minor of the same dependency waits for review, authenticated Docker Hub and ghcr.io lookups, `<service>-compose.yml` files read as compose files; updates without a release date (ghcr.io, quay.io) skip the release age but are never auto-merged, their patches grouped in `unaged-dependencies` |
| `.github/workflows/ci.yml` | Reusable CI: Lint, Build (build + type-check), Test (with Codecov), optional E2E (Playwright), for npm, pnpm or bun |
| `.github/workflows/build.yml` | Reusable build: multi-platform Docker image on ghcr.io, GitHub release with a changelog on tags, Discord notification |
| `.github/workflows/close-issues.yml` | Reusable workflow closing the issues a pull request references with a closing keyword (`Fixes #12`) when it merges into `develop`: GitHub only does it for the default branch. Bot pull requests, pull request numbers and closed issues are skipped |
| `labels.json`, `actions/sync-labels` | Shared labels and the action that creates or updates them in a repository (it never deletes a label) |
| `.github/ISSUE_TEMPLATE`, `.github/PULL_REQUEST_TEMPLATE.md`, `.github/SECURITY.md` | Default community health files |
| `templates/workflows/` | The caller workflows a repository copies |
| `claude-block.md` | The shared block of every repository's `CLAUDE.md` |
| `STANDARDS.md` | The target stack and the convergence rule |
| `settings/repository.json`, `scripts/apply-settings.sh` | Repository settings shared by every repository (squash-only merges with the pull request title, branch cleanup, Dependabot alerts without Dependabot pull requests, secret scanning, private vulnerability reporting, CodeQL, read-only default token) and the script that applies them |
| `scripts/sync-repo.sh` | Reports how repositories drift from the kit (block, caller workflows, ruleset, settings), for named repositories or every adopting one (`--all`), and fixes the parts named with `--apply` |
| `rulesets/main-develop.json`, `scripts/apply-ruleset.sh` | The branch ruleset of every public repository, exported from Varken, and the script that applies it |

### `ci.yml` inputs

| Input | Default | |
|---|---|---|
| `package-manager` | `npm` | `npm`, `pnpm` (version from `packageManager` in `package.json`) or `bun` |
| `working-directory` | `.` | Directory holding `package.json` |
| `ref` | event commit | Ref to check out |
| `node-version-file` | `.nvmrc` | Required with npm and pnpm: the jobs fail without it. With bun, Node is not set up when the file is missing |
| `bun-version` | `latest` | |
| `bun-version-file` | empty | Bun version file, such as `.bun-version`; when set, it takes precedence over `bun-version`, so the version is pinned in one place |
| `env` | empty | `KEY=VALUE` lines set in every job, such as placeholder values the build validates (`APP_URL`, `AUTH_SECRET`). Not for secrets: the caller's `env:` does not reach a reusable workflow, and these values show in the workflow file |
| `prepare-script` | empty | Script run after the install in every job, such as `prisma generate`; an empty string skips it |
| `lint-script`, `typecheck-script`, `build-script`, `test-script` | `lint`, `typecheck`, `build`, `test:coverage` | An empty string skips the step |
| `e2e`, `e2e-script` | `false`, `test:e2e` | Playwright only: the job installs its browsers before the script |
| `codecov` | `true` | Uploads with the `CODECOV_TOKEN` secret when it exists; a public repository uploads without it. An upload never fails the job |
| `coverage-files`, `junit-files` | `.reports/coverage/cobertura-coverage.xml`, `.reports/junit.xml` | |

### `build.yml` inputs

| Input | Default | |
|---|---|---|
| `image-name` | `ghcr.io/<owner>/<repo>` | |
| `arm64` | `true` | Also build `linux/arm64` on the `ubuntu-24.04-arm` runner; set `false` in a private repository if that runner is not available to it |
| `release-title` | repository name | Title of the Discord notification |
| `discord-role-id` | none | Role mentioned in the notification; it is sent only when the `DISCORD_RELEASES_WEBHOOK` secret exists |
| `release-artifact` | none | Name of an artifact of the same run whose files are attached to the release when it is created, before the notification. See below |

A repository that publishes files with its releases, such as binaries, builds them in a job of its own `build.yml`, uploads them with `actions/upload-artifact`, and passes the artifact's name in `release-artifact`. The call to the kit waits for that job; when the job only runs on tags, the call needs a condition so that it still runs when the job is skipped:

```yaml
  binaries:
    if: startsWith(github.ref, 'refs/tags/')
    # build the files, then actions/upload-artifact with name: binaries

  build:
    needs: [ci, binaries]
    if: ${{ !failure() && !cancelled() }}
    uses: Navino16/.github/.github/workflows/build.yml@1.7.1
    with:
      release-artifact: binaries
```

## Adopting the kit

First, from a clone of the kit: `scripts/sync-repo.sh Navino16/<repo>` gives the starting report, and `scripts/sync-repo.sh --apply labels Navino16/<repo>` creates the kit's labels, so the issue of the adoption can already carry `agent-log`.

Then, in the repository, on a branch from `develop`:

1. `renovate.json` (or `.github/renovate.json`): `"extends": ["github>Navino16/.github#1.7.1"]`, followed only by the rules specific to the repository. Drop `.github/dependabot.yml` if any (keep Dependabot *alerts* enabled: Renovate reads them). Renovate [only reads its configuration from the default branch](https://docs.renovatebot.com/configuration-options/): when it is `main`, the preset applies from the repository's next release, so plan one soon after the adoption.
2. Copy the workflows of `templates/workflows/` into `.github/workflows/` and remove the ones they replace. Adjust the inputs to the repository (package manager, scripts, `env`, `prepare-script`, `e2e`, `arm64`…), and give `scheduled.yml` the same inputs as `ci.yml`: it calls the same CI. With npm or pnpm, add a `.nvmrc` if the repository has none: the kit's jobs fail without it. Jobs the kit does not cover, such as integration tests against a database or end-to-end tests that are not Playwright, stay as jobs of the repository's own `ci.yml`, next to the call to the kit, and become required checks through `apply-ruleset.sh --check` (step 8). They need the placeholder values of `env` too: `with:` cannot read the `env` context, so the values are repeated, or kept in a repository variable (`env: ${{ vars.CI_ENV }}`), which takes them out of the repository's history. The templates and the block are formatted with Biome and also pass Prettier. A repository without a Docker image skips `build.yml`; a repository whose default branch is not `develop` adapts the branches.
3. Delete `.github/ISSUE_TEMPLATE/` and `.github/PULL_REQUEST_TEMPLATE.md`, unless the repository has a real need of its own: a single template of its own disables every default issue template.
4. Copy `claude-block.md` to `.github/repo-kit.md`, and in `CLAUDE.md` replace what it covers (git workflow, commit rules) with the line `@.github/repo-kit.md`, which imports it. When `CLAUDE.md` is not in git, add the line to the local copy: `.github/repo-kit.md` is versioned either way.
5. Codecov: the targets, precision and comment layout live in the Codecov global YAML of the account, not in this repository. The account is on Codecov's free Developer plan, which only posts `codecov/patch`: there is no `codecov/project` status or project coverage in the comment, so `codecov/project` cannot be a required check. Keep a `codecov.yml` only for the repository's own exceptions, and repeat the global entries of any list it extends (`ignore`): Codecov merges the repository YAML into the global one key by key, but does not document whether lists are merged or replaced. The `CODECOV_TOKEN` secret is required for a private repository; a public one uploads without it, and the "protected but no token" warning of the test results upload is harmless.
6. Secrets and variables the kit reads: `CODECOV_TOKEN` (above), and for the release notification of `build.yml` the `DISCORD_RELEASES_WEBHOOK` secret (no notification without it) and the `DISCORD_RELEASE_ROLE_ID` variable (the role it mentions). The preset reads the `DOCKER_HUB_TOKEN` and `GHCR_TOKEN` secrets (a classic GitHub token with `read:packages`: GitHub Packages refuses fine-grained tokens), declared once for the whole account in the Mend developer portal: a repository Renovate cannot resolve them for stops on "Unknown secrets name".
7. Before the ruleset and before merging, align the repository settings: they turn on the CodeQL default setup, whose `CodeQL` check the ruleset requires (`apply-ruleset.sh` warns when it is off). Apply them before opening the adoption pull request: one opened earlier only gets its `CodeQL` check after a new push to its branch (an empty commit is enough), as closing and reopening it does not trigger the analysis. `scripts/apply-settings.sh --dry-run Navino16/<repo>` lists the drift, the same command without `--dry-run` applies it (`--default-branch NAME` when the default branch is not `main`). Check first that the repository's own workflows declare their `permissions:`, since the default token becomes read-only. The Actions right to create and approve pull requests is left as it is.
8. Once the pull request's checks pass and before merging it, apply the shared ruleset from a clone of the kit: `scripts/apply-ruleset.sh [--e2e] [--check NAME]... Navino16/<repo>` (`--dry-run` prints it); `--check` requires a job of the repository's own workflows, such as `Integration`. It creates or replaces the `Main/Develop` ruleset, then removes any classic branch protection of `main` and `develop`, whose required checks would keep the old CI's names: protected `main` and `develop`, squash-only pull requests with one approval and resolved conversations, required checks up to date with the target branch: `ci / Lint`, `ci / Build`, `ci / Test` (plus `ci / E2E` with `--e2e` and each `--check`) and CodeQL, Renovate allowed to bypass. A private repository cannot have rulesets without GitHub Pro. Applying it before the merge matters when the previous ruleset requires checks under other names: the pull request no longer publishes them and would stay blocked.
9. Once merged, check that the `Labels` workflow ran and that the Dependency Dashboard shows no configuration error.

A repository that tags both `X.Y.Z` releases and packages (`<package>@<semver>`) narrows the tags of its `build.yml` to `tags: ["[0-9]*"]`, so that a package tag builds no image and creates no release.

A repository that releases each package on its own with changesets (an exception of `STANDARDS.md`) keeps its own release workflow and its changeset job, required through `apply-ruleset.sh --check`; it skips `build.yml`, and drops `main` from the matrix of `scheduled.yml` when it has no `main` branch. The block's release rule then defers to the repository's documentation, which describes the release.

The Renovate bypass of the ruleset must be `always` (not `pull_request`), and the repository should only allow squash merges: Renovate then merges the grouped patch, digest and pin updates on its own.

## Keeping repositories in sync

`scripts/sync-repo.sh <owner/repo>...`, run after a kit release from any branch, reports for each repository; `--all` takes every repository of the account that has `.github/repo-kit.md` on `develop` (on its default branch when it has no `develop`, such as datsite-docker) (archived repositories and forks left aside) and lists the others as not adopted, so none is forgotten:

- the labels of `labels.json`, missing or with another color or description;
- the block: `.github/repo-kit.md` against `claude-block.md`, and its import in `CLAUDE.md`;
- the caller workflows against `templates/workflows/`, leaving aside the kit references Renovate moves;
- the ruleset and the settings, as `apply-ruleset.sh` and `apply-settings.sh` would change them, keeping the repository's current default branch; required checks beyond the kit's are the repository's own and are kept. A classic branch protection on `main` or `develop` is reported too: `apply-ruleset.sh` removes it.

The block and the workflows are read at the last release tag (`VERSION`), so unreleased changes of `develop` never reach a repository; `--kit-ref worktree` compares with the checkout instead.

It writes nothing unless `--apply` names the parts to fix, such as `--apply kit,settings`. `labels` runs the same sync as the `Labels` workflow; `ruleset` and `settings` run the two scripts. `kit` pushes `fix/repo-kit-X.Y.Z` and opens one pull request to `develop`, or to the default branch of a repository without `develop`, that moves the repository to the release: the block (and a block pasted in `CLAUDE.md` swapped for the import), every reference to the kit in the Renovate config and the workflows, and the caller workflows that are an exact copy of a template at the kit version they reference, replaced by the new template. A caller workflow the repository changed only gets its new references: each repository sets its own inputs in it. Changing a workflow needs the `workflow` scope of the `gh` token (`gh auth refresh -h github.com -s workflow`): without it, `kit` stops before pushing anything. With `--apply kit --all`, one command moves every adopting repository after a release; Renovate's `repo-kit` pull request closes by itself once the repository is up to date. `--dry-run` next to `--apply` writes nothing and says what each part would do, with the files the `kit` pull request would hold.

## Releasing the kit

The kit follows the release rule of the shared block:

1. `git flow release start X.Y.Z`, then `scripts/set-version.sh X.Y.Z`, `scripts/check.sh` and a commit.
2. `git flow release finish X.Y.Z`, which merges into `main`, tags `X.Y.Z` and merges back into `develop`.
3. `git push origin main develop --tags`, never `--force`, then `gh release create X.Y.Z --generate-notes`.
