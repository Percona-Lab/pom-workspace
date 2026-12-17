---
name: spec-sync
description: Keep an Operations epic's spec in Percona-Lab/pmm-specs in step with its implementation PRs - find the epic's folder for a ticket or PR, compare the PR's diff with what the spec and plans say, draft the pmm-specs change on a branch in its own worktree, update the folder's map of spec items to tickets and PRs, and set the PR body's `Spec:` line. Use when an Operations PR in percona/pmm or percona/pmm-extensions opens, changes behaviour, merges or changes base, when the spec gate asks, or when a reviewer reports spec drift (S checks).
---

# spec-sync

Operations work is spec-first (CLAUDE.md): an epic's spec and plans are accepted in
pmm-specs before its first implementation PR leaves draft, and a PR that changes behaviour
keeps them current through its own pmm-specs PR. Read `pmm-specs/AGENTS.md` before you
write anything there; every rule in it binds.

## 1. Find the folder

Input: a ticket key, or a PR (`percona/pmm#NNNN`, `percona/pmm-extensions#NNNN`).

- A PR body's `Spec:` line names the folder or a pmm-specs PR. Otherwise the folder is the
  one whose README names the ticket key: `grep -l '<KEY>\b' pmm-specs/tickets/*/README.md`
  on main (run `./om bootstrap` or `git -C pmm-specs pull --ff-only` first), then the open
  pmm-specs PRs (`gh pr list -R Percona-Lab/pmm-specs --json number,headRefName,files`).
- Several folders can name one key: the baseline folder covers fixes to what is on main and
  the install-hardening tickets, an epic's folder covers its own work. Pick the one whose
  spec the change is about.
- No folder names it: the ticket belongs in its epic's folder (its Jira parent). Add it
  there (step 3) before the PR leaves draft.

## 2. Compare the diff with the spec

Read the folder's README map row for the ticket and only the spec sections and plans that
row links. For each behaviour the PR changes (an API field or answer, a state, a step and its
order, a gate, a limit, a default, what the UI shows), note what the spec says. Each
difference is one of:

- the code is wrong: say so to the caller; the spec stays.
- the spec is out of date: the PR needs a pmm-specs change (step 3).
- the spec does not cover it: add it (step 3), or, when the change only restores specified
  behaviour, the PR says `Spec: no change - restores <section>`.

## 3. Draft the pmm-specs change

- A worktree per branch, never the shared clone:
  `git -C pmm-specs fetch origin && git -C pmm-specs worktree add -b PMM-XXXX-short-name ~/openmanager-agents/pmm-specs-<name> origin/main`.
  When the folder exists only on an open pmm-specs PR, branch from that PR's head and open
  the PR against its branch.
- Change the spec or plan sections, and record any decision in the folder (an accepted ADR is
  never rewritten: a new one supersedes it).
- The map (section "Map: spec items, tickets and pull requests" of the folder README): a row
  per spec item, `| Spec item | Jira | percona/pmm | percona/pmm-extensions |`. The spec item
  links its section (`[§4.2](spec.md#42-import)`); Jira cells link each key in full; a repo
  cell is `none` or `[#NNNN](https://github.com/percona/<repo>/pull/NNNN) <state>`, with state
  `draft`, `open`, `merged into <branch>` or `closed`, plus "(UI)" or a short note. The
  "Stack order" tables give each PR's base branch in backticks; a "Closed pull requests"
  table lists the closed ones.
- Check the map against GitHub: `tools/spec-map-check.py <folder>/README.md`. Every FAIL is
  fixed before you commit.
- Commit signed off: `git commit -s`, title `PMM-XXXX Short summary` with no colon, a body
  that says why. The repo is public: no workspace paths, internal hosts, colleagues' names,
  private references or unfixed security details. The publish guard checks the added lines.
- Push and open the PR (as a draft when the spec itself still needs review) only after
  Pawel's go in this session.

## 4. Point the implementation PR at it

With Pawel's go, set the PR body's `Spec:` line to the pmm-specs PR, or to the folder
(`https://github.com/Percona-Lab/pmm-specs/tree/main/tickets/<folder>`) when the merged spec
already covers the change, or to `Spec: no change - <why>`. The rest of the body stays as it
is; the description describes the code at the head.

## When the map moves

A PR that opens, leaves draft, merges, closes or changes base changes its map row: run
`tools/spec-map-check.py` on the folder's README, and update the FAIL rows in a small
pmm-specs PR (or in the open spec PR of that folder).

The spec gate (`~/.claude/hooks/spec_gate.py`, Pawel's own) asks before an Operations PR is
created non-draft, leaves draft or gets reviewers when S1 no accepted folder names its
ticket, S2 its body has no `Spec:` line, or S3 no map lists it.
