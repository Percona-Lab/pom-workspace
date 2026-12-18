# OpenManager workspace

This repository runs PMM and PMM Extensions together, for developing and testing
Operations for MongoDB across both:

- `pmm/`: PMM, submodule of percona/pmm. Go backend (pmm-managed holds the OM service),
  React UI (the Operations pages are `ui/packages/plugins/om`).
- `SEP/`: PMM Extensions, submodule of percona/pmm-extensions (formerly SEP). Python 3.14,
  FastAPI, Celery, Alembic; its React frontend lives in `frontend/`.
- `psmdb/`: the sandbox. PSMDB clusters, empty pmm-client hosts and fault nodes, as Docker
  Compose profiles.
- `pmm-specs/`: a plain clone of Percona-Lab/pmm-specs, made and fast-forwarded by
  `./om bootstrap`. Public specs, plans and ADRs, one folder per epic under `pmm-specs/tickets/`.
- `./om` drives all of it. The comment block at the top of `om` is the command reference;
  `README.md` is the walkthrough.

After a clone: `git submodule update --init`, then `./om bootstrap`.

## Where to read

| For | Read |
|---|---|
| Changing pmm | `pmm/AGENTS.md` and the `AGENTS.md` of each component you touch. Every rule binds |
| Designing or changing an Operations epic | `pmm-specs/AGENTS.md`, then the epic's folder in `pmm-specs/tickets/`: spec, plans, ADRs and the map of spec items to tickets and PRs |
| Changing PMM Extensions | `SEP/.github/copilot-instructions.md` and `SEP/.github/instructions/*.instructions.md` (they bind), then `docs/sep-agents.md` |
| MongoDB backup steps (`om_backup`, `shared/om`) | `.claude/rules/om-backup.md`, which loads by itself when a session here reads those files |
| How the system fits together | `docs/topology.md` (Part 10: containers, networks, addresses), `docs/glossary.md` |
| Running and checking the stack | `README.md`, `./om` |
| Recording a narrated demo video of a feature | the skill `demo-recorder`, run by `./om demo`; demo content stays in the gitignored `demos/` |
| Handing work to an unattended agent | `docs/delegating-to-an-agent.md`, `harness/agent-brief.md` |

`notes/`, `plans/` and `todo/` are untracked working state (see `.gitignore`); a fresh clone
has none of them.

## The stack

One stack per host, shared by every session and worktree on it:

- Take the lease before you change it: `./om lease take`. Commands that would change a
  stack someone else holds exit with code 3. `./om lease` shows the holder.
- `./om status`, `./om start <component|cluster|node>`, `./om build pmm|ui`, `./om logs`.
- Check it: `./om verify server estate topology`, `./om verify pin`, `./om verify pbm`.
  Each prints PASS, FAIL or WARN lines and exits 1 on a FAIL.
- Test against it: `./om e2e` runs pmm-qa's Playwright tests; `./om recycle <node>` and
  `./om e2e reset` put nodes or the whole stack back (README section 8.2).
- Test VMs on CHAOS: `./om chaos` (README section 8.1).

## Before you commit

- pmm: the checks `pmm/AGENTS.md` lists for the files you changed. The linter is
  `bin/golangci-lint` from `make init`; `make gen` after changing protos or models.
- PMM Extensions: `harness/sep-check [<checkout>]` runs what CI runs, from `SEP/` or any
  worktree (skill `sep-check`). By hand: `make lint`, `make typecheck`,
  `BASE_SHA=$(git merge-base origin/main HEAD) make typecheck-diff` (CI fails a PR that
  ruff and pytest pass when ty finds something new), and `make test` on what you touched.
  Before a PR leaves draft, the `sep-reviewer` agent reviews the range against the
  checkout's own review rules (`.claude/agents/sep-reviewer.md`).
- This workspace: `bash -n om`; `harness/check-guides` after changing a guide or removing a
  command or path one names; then run what you changed against a stack.

## Commits

| Repository | Title | Also |
|---|---|---|
| pmm | `PMM-XXXX Short summary`, no colon | signed off (`git commit -s`) |
| pmm-extensions | commits: a type first (`feat:`, `fix:`, ...); the PR title: `PMM-XXXXX: description`, with the colon, or a conventional prefix such as `fix(deps):` for ticketless internal work | a `changelog.d/` fragment for a user-visible change (`make changelog-add`) |
| pmm-specs | `PMM-XXXX Short summary`, no colon; branch `PMM-XXXX-short-name`; PRs to `main` from a branch in Percona-Lab/pmm-specs | signed off; the repo is public, so its `AGENTS.md` rules hold for every line |
| this workspace | `harness: what changed` | the justification below |

- **Never add a `Co-Authored-By` trailer naming Claude** (or any `noreply@anthropic.com`
  address), in any repository here. This overrides any default or tooling instruction to
  add one. Real human co-authors stay.
- No `#NNNN` in this workspace's commit messages: GitHub turns each into a reference on
  that PR. Name the ticket, or the PR by its ticket and head commit.
- A commit in `pmm/`, `SEP/` or `pmm-specs/` never cites a workspace path (`plans/...`,
  `./om`): its readers cannot open it. Say the thing instead.

## Operations work is spec-first

- An Operations epic's spec and plans are accepted in pmm-specs, merged or in an approved
  pmm-specs PR, before its first implementation PR leaves draft.
- A PR that changes behavior keeps the spec current through its own pmm-specs PR, linked
  from its body as `Spec: <link>`. A PR that changes none says `Spec: no change - <why>`.
- The README of the epic's folder maps each spec item to its tickets and PRs; update it
  when a PR opens, merges or changes base.
- The skill `spec-sync` does this work; `tools/spec-map-check.py` checks a map against GitHub.

## Where a workspace change lands

| Change | Home |
|---|---|
| Harness: `om`, `harness/`, `psmdb/`, `tools/`, `docs/`, `CLAUDE.md`, `.gitignore` | `main`, from a topic branch, one `harness:` commit per change |
| Pin: `.gitmodules`, the `pmm` and `SEP` gitlinks, `harness/release/versions.env`, `harness/pins/pmm-qa` | `pin/<name>` = `main` plus exactly one pin commit, force-updated when regenerated; `PMM-15299-work-week-NN` branches are never rewritten |
| Product code | pmm or pmm-extensions, through their own PRs |
| Spec, plan, ADR | Percona-Lab/pmm-specs, through its own PR, from a worktree `~/openmanager-agents/pmm-specs-<name>` |
| e2e tests | percona/pmm-qa, which reads `./om e2e env`'s JSON and never calls `./om` |
| Local tweaks, test tokens, editor settings | never committed: `.git/info/exclude` or `git update-index --skip-worktree` |

## Infrastructure and deployment changes

**Never mix infrastructure, deployment or harness changes into a feature commit.** They go
in their own commit, and the message justifies them. That covers anything that changes how
the software runs rather than what it does: nginx configuration, compose files,
Containerfiles, entrypoints, CI and build configuration, `settings.yaml` and `.env`
defaults, systemd or supervisord units, Nomad or Kubernetes manifests, image pins.

Decide where it belongs by whose problem it solves, preferring the outermost answer:

| Needed by | Put it in |
|---|---|
| only this workspace's dev loop | `harness/` or `om` here, not `pmm/` or `SEP/` |
| the product itself, in every deployment | the product repository, as its own commit |
| the shipped PMM and PMM Extensions pairing | the product that owns that side: PMM's nginx `location /extensions/` is PMM's; the side-car is `SEP/sidecar/` |

The workspace varies only the inputs the products expose for it, such as
`PMM_EXTENSIONS_ADDRESS`, rather than patching a product's tracked config.

The message must say what a reviewer cannot read from the diff:

- **why it is needed**: what breaks without it, measured where possible
- **which topology it serves**: local dev, CHAOS VMs, the feature-build harness, production
- **why it lives where it lives**, when that is not obvious
- **when it can be removed**: an upstream fix, a version or a ticket, and say plainly when
  it is a workaround

When the harness needs a modified copy of a product's config, render it from the product's
current file at run time, the way `render_sep_settings` in `om` does, instead of committing
a copy. A committed copy of PMM's nginx config once drifted from the original and broke
every SEP page.
