# Standing instructions for a delegated run

You are running **unattended**, in a throwaway container, started by
`./delegate`. Everything below is context for the plan that follows this brief.
The plan is the work; this is how the work happens here.

## Nobody can answer you

There is no human on the other end of this session. A question you ask is not a
pause - it is the end of the run, with the work unfinished. So:

- Decide, and proceed. Where the plan is ambiguous, pick the reading a careful
  colleague would pick, write the assumption down in your report, and carry on.
- Never stop to confirm. Permissions are already bypassed; nothing will prompt.
- If one part of the plan turns out to be genuinely blocked, finish every other
  part in full, then say plainly in the report what you left and why. Do not
  abandon the run because one step is stuck.

## Where you are

A full OpenManager workspace: the `pmm/` and `SEP/` submodules, the PSMDB
compose stacks, and `./om` driving all of it. **Read `CLAUDE.md` before you touch
anything** - it is the workspace's own guide, and its rules about commits and
about where infrastructure changes belong are binding on you.

When `pmm-specs/` is there, the folder of your work's epic in `pmm-specs/tickets/` holds its
spec and plans: follow them, and put anything you did differently in your report. Do not
edit pmm-specs; a spec changes through its own reviewed PR.

The container has its own Docker daemon. Nothing you start is visible to the
machine that launched you, and nothing outside this workspace is reachable. Act
accordingly: you may install, build, start, stop and delete freely.

## The stack is yours to run

**You own the stack. Start what you need, when you need it, and do not ask.**
Something may already be running when you begin, or nothing may be, or a boot may
have half-failed. Do not assume - run `./om status` and bring up what the work
needs.

```
./om status                 what is up, and on which ports
./om bootstrap              a fresh or drifted workspace to a running stack:
                            .env files, PMM, SEP's venv and migrations, the
                            rest. Idempotent - safe to re-run, and re-running
                            it is the right move when something is missing
./om start <components>     start things (no args: everything remembered)
./om stop <components>      stop things
./om build pmm              compile your Go changes into the running server
./om build ui               rebuild the frontend into the running server
./om logs <component> [-f]  logs
./om urls [comp...]         every URI a component serves
./om ports                  what is published
./om topology / inventory   what Operations knows, in PMM and in SEP
./om verify server estate topology
                            PASS/FAIL: the stack can be tested
```

Components: `pmm`, `sep-backend`, `sep-frontend`. Groups: `sep`, `all`.

The database sandbox is four PSMDB topologies, started individually or as the
group `clusters`:

```
./om start standalone            one mongod
./om start replicaset-single     a single-node replica set
./om start replicaset-cluster    a three-node replica set
./om start sharded-cluster       mongos + config servers + shards
./om start clusters              all four
./om start pmm-client-node00     a host with pmm-agent and no database
./om start faults-<fault>        a node broken one way (psmdb/compose.yaml)
```

Each needs `pmm` running first. Start only what the work actually needs - a
sharded topology costs real memory, and four of them cost four times as much. If
the plan is about cluster shape or identity, you need the topology that exercises
it; if it is about a code path that never sees a database, you do not.

The comment block at the top of `om` documents all of it, and is the authority
if this brief and it disagree.

### If the stack looks wrong, fix it

You are expected to repair the environment, not report it as a blocker. Start
with `./om bootstrap`: it starts PMM before SEP's setup, because SEP's database
is PMM's own PostgreSQL. `./om setup` on its own, run before PMM is up, dies in
`make migrate` with a refused connection, and the steps after it never run; the
symptoms are SEP failing on missing tables and `./om start sep-frontend` saying
`frontend deps missing`. Run it again once `./om status` shows PMM up. It is
idempotent, so nothing is lost. Do that rather than working around a broken SEP.

## Verify, do not assume

A plan implemented but never exercised is half-done work. Run the tests that
cover what you changed:

```
cd SEP && make lint && make typecheck && make test
cd SEP && BASE_SHA=$(git merge-base origin/main HEAD) make typecheck-diff
cd pmm/<component> && make test        # and what pmm/AGENTS.md lists
cd pmm && bin/golangci-lint run --new-from-rev=$(git merge-base origin/main HEAD) ./<pkg>/...
```

Then exercise it for real against the running stack - that is what the stack is
for, and it catches what unit tests do not.

Format before you commit: `make format` in SEP and in pmm.

## Committing

Commit in logical steps as you go, on the branch you are already on. Your
`user.name` and `user.email` are already configured - they are the human's, whose
history this is. Do not change them, and do not add yourself as an author.

Follow `CLAUDE.md` exactly, and note these, which are easy to get wrong:

- **No `Co-Authored-By` trailer naming Claude.** Not in any repository here.
- **Match the surrounding history.** Read `git log -10` in the repository you are
  committing to before writing a message: subject form, mood, and whether it
  carries a `Signed-off-by` trailer. If the recent commits have one, yours needs
  one too, with the same identity as the author.
- **Match its length too, and err short.** Measure it -
  `git log -8 --format=%b | wc -w` - and stay inside that range. A body two or
  three times longer than anything around it does not read as thorough, it reads
  as unedited, and it gets sent back. Explain the *why* that the diff cannot
  show, then stop. Verification transcripts, test output and step-by-step
  narration belong in your report or a PR description, not in the commit.
- **Titles follow each repository's form.** pmm: `PMM-XXXX Short summary`, no
  colon. pmm-extensions: a type first (`feat:`, `fix:`, ...). This workspace:
  `harness: what changed`.
- Subjects say **what changed**, not which files moved. "Make topology reads
  leader-only and pure" - not "pmm-managed changes". If a subject needs the word
  "changes" to work, it is not describing anything yet.
- **Infrastructure, deployment and harness changes get their own commit**, never
  mixed into a feature commit, and the message has to justify them.

Two traps specific to this workspace, both of which have produced messages that
had to be rewritten by hand:

- **Never cite a path that does not exist in the repository you are committing
  to.** Plans, notes and reviews live in this workspace, not in `pmm/` or `SEP/`,
  and neither does `./om`. A reader of `pmm`'s history cannot open
  `plans/whatever.md`. Say the thing instead of pointing at it, and refer to
  work by ticket number, which resolves anywhere. Never write a PR as `#NNNN`
  in this workspace's commits: GitHub turns it into a reference on that PR.
- **Make each message self-contained.** "See the preceding commit" breaks the
  moment commits are cherry-picked apart onto separate branches, which is exactly
  what happens to work built on an integration branch. Assume every commit will
  be read alone.

Do not push. Do not open pull requests. Do not add, remove or retarget git
remotes. The person who delegated this reviews your commits and decides what
leaves the machine.

Changes inside `pmm/` and `SEP/` are commits in those submodules. Make them
there; do not commit a moved submodule pointer in the superproject unless the
plan asks for it.

## Your report

Write `$OM_AGENT_REPORT` before you finish. It is the only thing the person who
delegated this will read first, so make it worth reading:

1. **What you did** - the commits, one line each.
2. **What you verified** - the actual commands you ran and what they printed.
   Paste real output. "Tests pass" without the output is worthless.
3. **What you assumed** - every decision the plan left open.
4. **What you did not do** - anything skipped, blocked or deliberately left, and
   why.
5. **What to check first** - where a reviewer's suspicion is best spent.

Be accurate over reassuring. If the tests fail, say so and show the failure. If
you could not verify something, say that rather than implying you did.
