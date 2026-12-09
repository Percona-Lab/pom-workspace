# PSMDB sandbox for the PMM + SEP stack

Four MongoDB topologies as Docker Compose profiles, sitting on the network PMM
already uses, with a **Nomad client on every database node** so SEP can dispatch
work onto the host that owns the data - including in-place `apt` upgrades. Plus a
pool of hosts that carry the Nomad client and **no database at all** (§8).

**As of:** 2026-08-13
**Verified against:** `pmm` @ `sep-combined-local` (PMM-15216 + PMM-15293 +
PMM-15238), `SEP` @ `pmm-mongo-status`, PSMDB 7.0.39-21, PBM 2.15.0,
pmm-client 3.9.0, Nomad from the pmm-client deb.

---

## 1. Why this exists rather than the Terraform sandbox

`mongo_terraform_ansible` deploys pmm-client as a **sidecar container** next to
each mongod. That is fine for monitoring and fine for anything that reaches the
database over TCP — but a Nomad client living in a sidecar can never restart,
reconfigure, or upgrade the mongod, because it is in a different container.

Since driving an in-place upgrade is the point here, each node in this sandbox is
**one container** running:

| Process | Supervised as | Why |
| --- | --- | --- |
| `mongod` / `mongos` | `mongo` | the database |
| `pbm-agent` | `pbm-agent` | backups, the way SEP's `backup_mongo` payloads expect |
| `pmm-agent` | `pmm-agent` | monitoring — and from ≥ 3.2.0 a **Nomad client** |
| bootstrap / registration | `cluster-init`, `register` | one-shots, see §5 |

The Nomad client is the piece that matters: pmm-managed creates a `nomad-agent`
for every connecting pmm-agent and pushes its config and mTLS material down the
existing gRPC stream, so the node appears in SEP's *Execution Host* dropdown with
no certificate handling of your own.

Because that client rides inside pmm-agent and not inside mongod, the bottom three
rows are optional - drop them and you have a SEP execution host with no database
on it at all, which is the `pmm-client` profile in §8.

Half the container count of the Terraform sandbox for the same topology — 11 vs
22 for the sharded cluster — because there are no sidecars.

---

## 2. Quick start

PMM and SEP are **not** defined here; they come from `./om`, so that PMM serves
the UI built from your working tree and SEP carries your working-tree apps. The
clusters are `./om` components too:

```bash
cd /home/plebioda/openmanager
./om start pmm sep replicaset-cluster     # PMM first — these nodes join its network
./om status                       # per-topology container counts
./om logs replicaset-cluster -f
./om stop replicaset-cluster              # containers down, data volumes kept
./om start pmm-client-node00              # a host with no database on it (§8)
```

`./om start` builds the node image and generates `secrets/keyfile` on first use,
and waits for every node to finish bootstrap rather than just reporting
"started". `clusters` (or `psmdb`) is the group for all four at once. It rebuilds
the image when the `Dockerfile`, `scripts/` or `systemd/` changed since the build,
and compose then recreates the cluster's containers onto their volumes.

Compose directly works too, and is what `om` calls:

```bash
cd psmdb
./bootstrap.sh
docker build -t openmanager/psmdb-node:7.0 .
docker build --build-arg WITH_PSMDB=0 -t openmanager/pmm-client-node:3 .   # §8
docker compose --profile replicaset-cluster --profile replicaset-single up -d
COMPOSE_PROFILES=sharded-cluster docker compose up -d
docker compose --profile replicaset-cluster down -v         # containers *and* data
```

| Profile | Shape | Containers | PMM `cluster` |
| --- | --- | --- | --- |
| `standalone` | no replication | 1 | `standalone` |
| `replicaset-single` | 1-member replica set (has an oplog, so PBM works) | 1 | `replicaset-single` |
| `replicaset-cluster` | 3 data-bearing members, or 2 and an arbiter (`./om arbiter on`) | 3 | `replicaset-cluster` |
| `sharded-cluster` | 2 mongos, 3 config, 2 shards of svr0/svr1/arb0 | 11 | `sharded-cluster` |
| `pmm-client` | hosts with a PMM client and no database - §8 | 3 | none |

Nothing is published to the host — deliberately, since omtest1 and PMM already
contend for 9000 and 8443. Reach a node with `docker exec`.

The `cluster` column is not cosmetic. SEP's inventory has no cluster entity, only
a cluster *string* per service, set by `pmm-admin add mongodb --cluster=`. pmm-managed
groups a run's services into cluster documents by matching it, so members of one
topology must share the value or the topology silently fragments.

---

## 3. The upgrade loop

This is what the image exists for, and it is verified working:

```bash
docker exec replicaset-cluster-node02 bash -c '
  percona-release enable-only psmdb-80 release
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
      percona-server-mongodb-server percona-server-mongodb-mongos percona-server-mongodb-shell
  systemctl restart mongo'
```

Measured result — a genuine mixed-version replica set, which is the state a
rolling upgrade passes through:

```
replicaset-cluster-node00  PRIMARY    health=1   v7.0.39-21
replicaset-cluster-node01  SECONDARY  health=1   v7.0.39-21
replicaset-cluster-node02  SECONDARY  health=1   v8.0.26-11
featureCompatibilityVersion: 7.0
```

As a SEP payload this becomes: pick the secondaries, run the three commands on
each through the node's own Nomad client, `rs.stepDown()` the primary, do it
last, then `setFeatureCompatibilityVersion: "8.0"`. FCV belongs in the payload,
not the image — it is part of what you are developing.

Three things the image does so this works non-interactively:

- **`policy-rc.d` returns 101**, so Debian maintainer scripts never try to start
  a service on install - even though systemd (see below) could actually start
  it. Package-install and service-start stay two separate, individually
  observable steps, which is the seam a rolling-upgrade or bootstrap payload
  needs to drive.
- **The generated config is `/etc/mongod-node.conf`, not `/etc/mongod.conf`.**
  The latter is a dpkg *conffile*; writing to it makes every upgrade stop at
  `configuration file '/etc/mongod.conf' … keep your currently-installed
  version?` and fail with `end of file on stdin at conffile prompt`. Found the
  hard way - see the comment at the top of `scripts/entrypoint.sh`.
- **`systemctl restart mongo`** is the same command on every node regardless of
  role, so a payload can target nodes generically - and it is the *real*
  command, not a container analogue: this image runs systemd as PID 1 (see
  §6), so a payload written against `systemctl` ports to a real host unchanged.

---

## 4. What SEP sees

After `./om start pmm sep` and a topology up, with a PMM session exchanged for a
SEP bearer:

```
GET /api/sep/hosts/     → pmm-server, replicaset-cluster-node00, replicaset-cluster-node01, replicaset-cluster-node02
GET /v1/inventory/services
      replicaset-cluster-node00 | cluster: replicaset-cluster | env: sandbox
      replicaset-cluster-node01 | cluster: replicaset-cluster | env: sandbox
      replicaset-cluster-node02 | cluster: replicaset-cluster | env: sandbox
```

Credentials follow SEP's host-side model: `register.sh` writes
`/root/.mongodb_uri` in each container, which is the default `credentials_path`
for both `backup_mongo`'s payloads and `om_inventory`'s probe. Nothing ships a
credential with a job. `/root` because the Nomad client inherits pmm-agent's
user, which is root here.

---

## 5. How bootstrap works, and why it runs on a node

With keyfile internal auth on and no users yet, MongoDB's **localhost exception**
is the only way to create the first user — and it really is localhost-only, so a
separate init container could not do it. One member per replica set carries
`RS_BOOTSTRAP=1` and does `rs.initiate()`, the root user, and the PBM store
config from inside. Every other node's `register.sh` simply blocks until the root
user works, which orders the whole thing without `depends_on` gymnastics.

For the sharded cluster, `sharded-cluster-mongos00` additionally carries `SHARD_BOOTSTRAP=1`
and runs `sh.addShard` for each shard once that shard has elected a primary.

Everything is idempotent — containers get recreated onto existing data volumes.

**PBM's storage.** The bootstrap member points PBM at the S3 store only while PBM has
no storage yet, so a config a test or OM writes survives a restart. Each cluster also
has a volume mounted at `/var/lib/pbm` on every member that runs pbm-agent, for PBM's
filesystem storage: `./om pbm storage <cluster> filesystem` switches to it, `s3`
switches back, and with no kind it shows the current storage and its backups.

**PBM's version.** The image installs the PBM release `PBM_VERSION` in the
`Dockerfile` names, not the repo's newest, so a new PBM release changes no sandbox
until the pin moves. `./om pbm use <cluster> <version>` installs another release on
every member in place, with the same package upgrade a real host would get, and
restarts the agents. It refuses while a backup or restore runs and lasts until the
containers are recreated. With no version it lists each member's release and the
ones the repo offers (2.6.0 and later for this image's Ubuntu 24.04).

**Checking PBM works.** `./om verify pbm [<cluster>]` runs on each running replica set:
the agents and storage, then a logical backup, a restore checked by dbHash, a delete
and a resync from storage, one PASS/FAIL line each. Its test data lives in the
`om_verify_pbm` database, but the restore is a full one and rewrites the whole set, so
the command takes the lease. It works on every release `./om pbm use` installs and on
both storages.

**Recording PBM's output.** `./om pbm fixtures <cluster> [<version>...|all]` records,
per PBM release, the JSON of the `pbm` commands the backup design's host steps run, in
the states the server has to parse: idle, a backup and a restore running and done, a
cancelled backup, a delete, a resync and an unreachable storage. Each release gets a
directory with one file per command and `manifest.tsv` (exit code, bytes, command);
`sizes.tsv` covers all of them. Credentials are redacted. The cluster ends on the
release it started on.

---

## 6. Known rough edges

- **`cgroup: host` plus a writable `/sys/fs/cgroup`** are required on every node,
  or the Nomad client dies with `failed to create nomad cgroup: open
  /sys/fs/cgroup/cgroup.subtree_control: read-only file system`. Interestingly
  the Nomad client *inside pmm-server* starts without them; the difference is
  not explained.
- **systemd is PID 1**, not supervisord - the same `cap_add: SYS_ADMIN` +
  `security_opt: apparmor:unconfined, seccomp:unconfined` the Nomad client
  above needs turns out to be what systemd needs too, plus a `tmpfs` mount on
  `/run` and `/run/lock` (both in `compose.yaml`) and `ENV container=docker` in
  the Dockerfile, which tells systemd (since v183) to skip the things a
  container cannot or should not do itself - no elaborate unit-masking needed.
  `systemctl status`, `journalctl -u mongo`, and friends all work over `docker
  exec`. One thing this changes from a plain VM: `policy-rc.d` still returns
  101 (see §3), so a fresh `apt-get install percona-server-mongodb-server`
  installs the package without starting it - a payload has to `systemctl
  enable --now mongod` itself, the same as it would to control the timing on a
  real host.
- **Arbiters force an explicit default write concern.** A shard of
  `svr0/svr1/arb0` has three voting members but only two writable ones, so
  `sh.addShard` refuses until `setDefaultRWConcern` is set. `cluster-init.sh`
  does it unconditionally before adding shards; without it the sharded profile
  comes up with zero shards and a mongos that looks healthy.
- **Arbiters register without credentials.** An arbiter holds no users, so
  root's password fails on it, and so does PMM's connection check until
  pmm-agent learns to read an arbiter without one. `register.sh` adds an
  arbiter (a `:arbiter` entry in `RS_MEMBERS`) with no credentials and no QAN,
  once the set's config has reached it, and records the kind it registered as
  next to the node's PMM identity: a node that changed kind is registered again.
- **`./om arbiter on|off`** makes `replicaset-cluster-node02` an arbiter or a
  data member again. It writes `OM_RS_CLUSTER_ARBITER=1` to `psmdb/.env`, which
  compose reads by itself, so a later start, a reset or a hand-run `docker
  compose` builds the same shape. A member's kind is fixed by `rs.initiate()`,
  so switching a cluster that has data deletes its containers and data volumes
  (after asking) and creates it again; its PMM identities, its PBM volume and
  its backups on the S3 store stay.
- **Stale PMM inventory.** `--force` on `pmm-agent setup` replaces a node of the
  same name, but services from a torn-down topology linger until removed in PMM.
- **Restarting `pmm-agent` used to de-register the node's database.** `setup
  --force` replaces the node, and replacing a node takes its services with it.
  `register.sh` ran as a one-shot unit at container start, so nothing added the
  service back: the node returned healthy, its mongod kept running, and PMM
  simply stopped knowing there was a database on it. Nothing surfaced that - it
  was found only because OM reported a mongod it had no service for.
  `run-pmm-agent.sh` now re-asserts registration on every start, so a
  `systemctl restart pmm-agent` is safe again. If you meet a node in the old
  state, `systemctl start register` inside it puts the service back.
- **Restarting `pmm-agent` gives the node a new PMM node id**, because `--force`
  replaces rather than updates it. Anything keyed on that id - OM's `om.host`,
  for one - gains a row and keeps the old one. Harmless here, worth knowing before
  you conclude an estate has twice the hosts it does.
- **Ubuntu, not RHEL — except the `pmm-client-rocky` pool.** The four database
  topologies are Ubuntu-only, chosen for `apt`. The `pmm-client`/`pmm-client-rocky`
  pools (§8) build from the same Dockerfile with `BASE_OS=rocky`, on `rockylinux:9`
  with `dnf` — that exists to give SEP's `om_bootstrap` app's dnf/rpm install path
  (`SEP/app/extensions/apps/om_bootstrap/strategies/packages.py`) a host to actually run
  against. The database topologies stay Ubuntu-only because they are already-
  configured infrastructure, not a bootstrap target.
- **No host ports.** By design; see §2.

---

## 7. Files

| File | Role |
| --- | --- |
| `Dockerfile` | both node images - PSMDB 7.0 + PBM + pmm-client + python3 from Percona apt repos, or `WITH_PSMDB=0` for the client-only build |
| `compose.yaml` | four database profiles + `pmm-client`, the S3 store (Silo, PBM's own test store), joins `pmm_default` |
| `bootstrap.sh` | generates `secrets/keyfile`, checks the network exists |
| `systemd/pmm-agent.service` | the one unit both images run |
| `systemd/mongo.service`, `cluster-init.service`, `register.service` | three of the database units, `WITH_PSMDB=1` only |
| `systemd/pbm-agent.service.d/om-sandbox.conf` | the fourth: a drop-in for the PBM package's own `pbm-agent.service`, which runs as shipped |
| `systemd/register-client.service` | the readiness one-shot, `WITH_PSMDB=0` only |
| `scripts/entrypoint.sh` | renders the mongod/mongos config from the environment |
| `scripts/run-mongo.sh` | mongod or mongos, one program either way |
| `scripts/run-pmm-agent.sh` | waits for PMM, `pmm-agent setup`, then the agent |
| `scripts/wait-pbm-uri.sh` | holds pbm-agent until `register.sh` has written `/etc/default/pbm-agent`; the agent does not run on a mongos, an arbiter or a standalone |
| `scripts/cluster-init.sh` | `rs.initiate` + root user + PBM's user (`pbm`, PBM's documented roles) + PBM store; `sh.addShard` on a mongos |
| `scripts/register.sh` | `pmm-admin add mongodb --cluster=…` (credential-free on an arbiter), writes `/root/.mongodb_uri` and `/etc/default/pbm-agent` (the `pbm` user, no database in the path) |
| `scripts/register-client.sh` | the same readiness marker, on a host with nothing to register |

---

## 8. Hosts with a PMM client and no database

`pmm-client` is not a topology. It is a pool of four unrelated machines that
carry a PMM client and nothing else - **no `mongod`, no `pbm-agent`, and not even
the PSMDB packages installed**. They come from this same Dockerfile built with
`WITH_PSMDB=0`, so the base, the libc, the python and the pmm-client are
identical to the database nodes standing beside them; only the database is
absent.

```bash
./om start pmm-client              # all four
./om start pmm-client-node01       # exactly one - each node is its own profile too
./om logs pmm-client-node01 -f
```

**Why it is useful.** The Nomad client rides inside pmm-agent, not inside mongod,
so a host with no database is still a full SEP execution host. That gives you:

- a place to develop a payload that has no database to talk to - anything that
  inspects the host, installs software, or calls out to something else;
- the *before* state of provisioning: the psmdb apt repos are enabled on these
  hosts and simply unused, so a payload can `apt-get install
  percona-server-mongodb-server` and turn one into a database host, through the
  same seam §3's in-place upgrade uses on a host that already has one;
- a control for anything that reasons about inventory - a node PMM knows about
  that exports no service at all.

**What SEP and PMM see.** The node itself, registered by `pmm-agent setup`, and
no service. There is no cluster string because a cluster string is a property of a
*service* in PMM's inventory, and these export none; there is no
`/root/.mongodb_uri` because there is no database whose credentials it would hold.
They appear in `GET /api/sep/hosts/` and in the *Execution Host* dropdown, and
nowhere in `/v1/inventory/services`.

**Readiness.** `register-client.sh` waits for `pmm-admin status` to succeed and
then writes `/run/om-node-ready` - the same marker `register.sh` writes on a
database node once it has registered. `./om start` waits on that one file for
every node in the sandbox, so it never has to ask which kind it is looking at.

**Adding a fifth.** Copy one three-line service block in `compose.yaml` (giving
it its own private profile alongside `pmm-client`) and bump `CLIENT_NODES` in
`../om` to match.

**The S3 store does not come up with them.** It carries the four database profiles
rather than none, because a host with no database has nothing to back up.

**Rocky Linux instead of Ubuntu.** `pmm-client-rocky` is the same pool, built
`BASE_OS=rocky` (§6), same node count as the Ubuntu pool -
`./om start pmm-client pmm-client-rocky` brings up four of each in one command.

```bash
./om start pmm-client-rocky              # all four
./om start pmm-client-rocky-node00       # exactly one
./om logs pmm-client-rocky-node00 -f
```
