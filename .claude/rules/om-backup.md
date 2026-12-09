---
paths:
  - "SEP/app/extensions/apps/om_backup/**"
  - "SEP/app/extensions/apps/shared/om/**"
  - "SEP/tests/app/extensions/apps/om_backup/**"
  - "SEP/tests/app/extensions/apps/shared/om/**"
---

# MongoDB backup steps: om_backup and shared/om

Every PBM step (install, configure, backup, restore, delete, resync, the CLI reads) lives in
the `om_backup` app. The step contract, dispatch, executor adapter and file serving come from
`shared/om`; no app imports another app's code.

- **Host scripts stay thin.** A step runs `pbm ... --out=json` and returns PBM's output.
  Parsing, and every branch on the PBM version, lives in Extensions, tested against recorded
  output of each supported PBM release (`./om pbm fixtures <cluster> all` records it). Hosts
  need no `jq` and no Python.
- **Secrets travel by stdin**, or as an environment variable set inside the root script
  (`PBM_MONGODB_URI`, which the `pbm` CLI reads). Never on a command line, in step arguments,
  job environment or metadata, URLs, step output, results, logs or error messages. Facts and
  results say "set", "changed" or "not set", never a value and never a hash of one.
- **Nothing secret in `config_sha256`** or any other hash PMM stores, not even hashed. Hash
  an allowlist of classified non-secret fields: a field nobody has classified, a new PBM
  field included, stays out of the hash rather than going in by default. Name what the
  allowlist leaves out, so drift there is a known blind spot.
- **`pbm config` output is masked, so never feed it back.** It prints stored keys as `***`,
  and `pbm config --file` replaces the whole document, credentials included: feeding the
  output back stores `***` as the key. Apply the full desired document with
  `pbm config --file -` from stdin, with keys PMM does not hold merged on the host.
- **No database in the connection string's path.** With `/admin` in `PBM_MONGODB_URI`, a
  logical restore restores only that database and still reports success.
- **Script hygiene:** `set -euo pipefail`, no `set -x`, cleanup traps on EXIT, INT, TERM and
  HUP, temporary files only in the step's own secrets folder.

Check against a real PBM: `./om verify pbm [<cluster>]` (backup and restore round trip) and
`./om pbm use <cluster> <version>` to switch releases.
