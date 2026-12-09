# PMM Extensions (`SEP/`) for agents in this workspace

`SEP/` is percona/pmm-extensions, which was called SEP. Its own rules come first and bind:
`SEP/.github/copilot-instructions.md`, every file under `SEP/.github/instructions/`, and
`SEP/CONTRIBUTING.md`. This page adds only what working on it from this workspace needs, and
should shrink if the repository grows an `AGENTS.md` of its own.

## The code

Paths are relative to `SEP/`.

- Python 3.14 (`requires-python = ">=3.14,<3.15"`), FastAPI, SQLModel and SQLAlchemy 2.0,
  Alembic, Celery, Pydantic v2. Jobs run on PMM's Nomad.
- `app/extensions/`: the product. Apps under `app/extensions/apps/<name>/`, among them
  the Operations for MongoDB ones: `om_bootstrap` (installs), `om_inventory` (scans and
  sweeps), `om_dbops`, `topology`, `backup_mongo`. PMM's inventory reaches it through
  `app/extensions/sync/syncers/pmm.py`.
- `app/inventory/`, `app/tasks/`, `app/core/`: inventory models, the task engine, settings.
- `frontend/`: a pnpm workspace, React and TypeScript, linted with oxlint and knip.
- `tests/` mirrors `app/` under `tests/app/`.
- `sidecar/`: how PMM Extensions ships beside PMM.

A new app starts from `make startapp`, never from a copy of an existing one. How apps work:
`SEP/docs/explanation/app-framework.md`, `SEP/docs/reference/app-extension-points.md`,
`SEP/docs/reference/scaffolder.md`.

## Commands

Run in `SEP/`. `./om setup` creates the venv the first time.

| Task | Command |
|---|---|
| All of CI's checks, from `SEP/` or any worktree | `harness/sep-check [<checkout>]`, from the workspace root (skill `sep-check`) |
| Lint and format check | `make lint` (ruff check, which fixes what it can in place, then ruff format --check) |
| Format | `make format` |
| Type check, as CI's blocking job | `make typecheck` |
| What ty newly finds on your branch | `BASE_SHA=$(git merge-base origin/main HEAD) make typecheck-diff` |
| Tests | `make test`, or `PYTEST_PATHS=tests/app/... make test` |
| Migrations | `make migrate`; new ones with `make makemigrations` |
| Changelog fragment | `make changelog-add TICKET=PMM-NNNNN SECTION=fixed MSG="..."` |

`typecheck-diff` is the check that catches what ruff and pytest let through; run it before
pushing. A worktree has no venv: `harness/sep-check` borrows `SEP/venv` without `make`, whose
`venv` target, run with `VENV=` pointing there, repoints the shared editable install. A user-visible change needs a changelog fragment; CI, refactoring, tooling and
documentation do not.

In this workspace SEP runs natively from `SEP/` under `./om start sep-backend`, so edits are
live, and its database is in PMM's PostgreSQL (SQLite files instead with
`OM_SEP_DB_DIR`). `./om inventory sql` queries it.

## Commits and pull requests

Commit subjects start with a type: `feat`, `fix`, `refactor`, `test`, `docs`, `chore`, `ci`
or `build`. Pull requests target `main`, and their title starts with the ticket key and a
colon (`PMM-NNNNN: what changed`). A ticketless internal change takes a conventional prefix
instead, such as `fix(deps):`. The squash merge uses the PR title.
