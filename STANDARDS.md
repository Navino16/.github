# Standards

The target every repository of Navino16 converges to. The kit's Renovate preset, workflows and CLAUDE.md block assume it.

## Target

| Topic | Standard | Accepted exceptions |
|---|---|---|
| Runtime | Node 26, pinned by `.nvmrc` | datsite-user-management-tool, mycelo, mycelo-spores (Bun) |
| Package manager | npm | datsite-user-management-tool, mycelo, mycelo-spores (bun), starledger (pnpm) |
| Modules | ESM | — |
| Lint / format | Biome | — |
| Tests | Vitest, Playwright for end-to-end | datsite-user-management-tool, mycelo, mycelo-spores (`bun test`) |
| Running TypeScript | tsx or native type stripping | — |
| Branches | full git-flow: `release/X.Y.Z`, version bump, merge into `main`, tag `X.Y.Z`, tag merged back into `develop` | mycelo-spores (`develop` only, each package released on its own with changesets), mycelo (`develop` only, `@mycelo/septum` published to npm on its own tags), datsite-docker (`master` only, each merge is a deployment, no release) |
| Tags | `X.Y.Z`, no `v` | mycelo-spores (`<package>@<semver>`, from changesets), mycelo (`@mycelo/<package>@<semver>`), datsite-docker (none) |
| Commits | a single line, in English | — |
| Dependencies | Renovate through the kit's preset | — |

An exception is accepted when converging would mean rewriting the code, not out of habit: the Bun repositories rely on Bun's own APIs (`bun:sqlite`, `Bun.serve`, `Bun.build`…). Lint and format have no exception, since Biome runs the same on Bun.

The framework (Next, Fastify…), the ORM (Prisma, Drizzle, TypeORM…) and the kind of application are not part of the standard.

## Convergence

- There is no migration project: repositories converge as they change.
- **Rule:** when a change touches something that departs from the target, migrate it to the standard instead of updating it. An ESLint major becomes a move to Biome; a Jest major becomes a move to Vitest.
- New projects start from the kit.
