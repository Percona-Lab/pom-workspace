---
name: sep-check
description: Run pmm-extensions' CI checks on a SEP checkout or worktree - ruff, ty as the blocking job runs it, the ty diff against the PR's base, the touched tests and the changelog fragment - and fix what they report. Use after changing Python in SEP/ or a pmm-extensions worktree, before committing, pushing or marking a PR ready.
---

# sep-check

Run it from the workspace, on the checkout you changed:

```bash
harness/sep-check                  # the current directory if it is a pmm-extensions checkout, else SEP/
harness/sep-check ~/path/to/worktree
harness/sep-check --all-tests      # before marking a PR ready: all of tests/, as CI's test job
```

Each line is PASS, FAIL, WARN or SKIP, and the exit code is 1 on a FAIL. It runs:

| line | what | in CI |
|---|---|---|
| python | the venv's Python against `requires-python`, the lock files, the editable install | Setup Python |
| ruff check, ruff format | `ruff check --no-fix .`, `ruff format --check .` | `make lint`, and the pre-commit hook |
| ty | `ty check --python <venv>` over `[tool.ty.src]`; errors fail | `typecheck`, blocking |
| ty-diff | `scripts.check_ty_diff` against the merge base: what the branch adds in changed non-test files, `warn` rules promoted to errors | `typecheck_diff`, red but not required |
| pytest | the changed test files and `tests/<path>/test_<module>.py` for each changed module, `-m "not postgres"` | `test` |
| changelog | a `changelog.d/<TICKET>.<section>.md` when `app/`, `sidecar/` or `frontend/` changed | review |

The base is the open PR's base branch (through `gh`), else `main`. For a branch with no PR
yet that will merge into a feature branch, pass `--base upstream/<branch>`.

## Fixing what it reports

- **ruff.** `ruff check --fix <file>` and `ruff format <file>`, with the venv's ruff. The
  repo sets `fix = true`, so `ruff check` without `--no-fix` rewrites files: never run it
  just to look. CI passes findings it can fix itself; the pre-commit hook does not.
- **ty.** Prefer a test double that needs no suppression: give the fake the attribute the
  real class has. A needed `# ty: ignore[<rule>]` goes on the line ty reports, which for a
  statement over several lines is its first line, not the closing bracket. An ignore that
  suppresses nothing is itself an error (`unused-ignore-comment`); that is how a test once
  passed ruff and pytest and failed `typecheck`.
- **ty-diff.** Fix the new diagnostic in the changed file. The job does not block the
  merge, but it shows red on the PR.
- **pytest.** Tests marked `postgres` need `EXTENSIONS_TEST_POSTGRES_DSN`, as CI's second
  test job sets it. A changed `conftest.py` runs its whole directory.
- **changelog.** A change users can see needs a fragment:
  `make changelog-add TICKET=PMM-NNNNN SECTION=<section> MSG="One sentence."`, sections
  `added`, `changed`, `breaking`, `config`, `fixed`, `security`. CI, refactoring, tooling
  and documentation need none (`changelog.d/README.md` in the repo).

## Worktrees and the venv

A worktree has no venv. sep-check borrows the main checkout's (`SEP/venv`), or `$SEP_VENV`,
and calls its tools directly. Do not run `make <target> VENV=...` from a worktree: the
`venv` target's `poetry install` points the shared venv's editable install at the worktree,
and every other checkout then imports the worktree's code. The python line warns when that
has happened; `make venv` in the main checkout restores it.

Commit and PR titles: the Commits table in `CLAUDE.md`. The repo's own rules:
`SEP/.github/copilot-instructions.md` and `SEP/.github/instructions/`.
