#!/usr/bin/env bash
# One-shot cluster bootstrap, run *on a node* rather than from an init container.
#
# That placement is forced, not stylistic. With keyfile internal auth on and no
# users yet, MongoDB's localhost exception is the only way in — and it is
# genuinely localhost-only, so a separate init container could not create the
# first user. Electing one member per replica set to do it from inside solves
# that with no chicken-and-egg and no temporarily-authless window.
#
# Two independent jobs, either of which may be off on a given node:
#
#   RS_BOOTSTRAP=1     rs.initiate() this member's set, create the root user and
#                      PBM's user, and (optionally) point PBM at its object store.
#   SHARD_BOOTSTRAP=1  on a mongos: wait for each shard's set to have a primary,
#                      then sh.addShard it.
#
# Everything is idempotent - re-running against an initiated set or an existing
# user is a no-op - because systemd may restart this after a container
# recreate onto an existing data volume.

set -o errexit
set -o nounset
set -o pipefail

MONGO_PORT="${MONGO_PORT:-27017}"
REPLSET="${REPLSET:-}"
MONGO_ROOT_USER="${MONGO_ROOT_USER:-root}"
MONGO_ROOT_PASSWORD="${MONGO_ROOT_PASSWORD:-root-password}"
PBM_MONGO_USER="${PBM_MONGO_USER:-pbm}"
PBM_MONGO_PASSWORD="${PBM_MONGO_PASSWORD:-pbm-password}"
RS_BOOTSTRAP="${RS_BOOTSTRAP:-0}"
SHARD_BOOTSTRAP="${SHARD_BOOTSTRAP:-0}"
# host:port[:arbiter] entries, comma separated. The optional third field is what
# reproduces omtest1's arb0 members.
RS_MEMBERS="${RS_MEMBERS:-}"
# name/host:port,host:port;name/host:port,... — one group per shard.
SHARDS="${SHARDS:-}"

log() { printf '[cluster-init] %s\n' "$*" >&2; }

msh() { mongosh --quiet --port "$MONGO_PORT" "$@"; }
msh_auth() {
    mongosh --quiet --port "$MONGO_PORT" \
        -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" \
        --authenticationDatabase admin "$@"
}

wait_local_server() {
    until msh --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1 \
        || msh_auth --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1; do
        log "waiting for local server on :${MONGO_PORT} ..."
        sleep 3
    done
}

# Build the rs.initiate() member array from RS_MEMBERS. Priority 0 on arbiters is
# implicit — arbiterOnly members cannot be primary — so only the flag is set.
#
# This member gets a higher priority than the rest, which is not a preference but
# a correctness requirement. The root user can only be created through MongoDB's
# localhost exception, and the localhost exception only exists on the machine the
# shell runs on - so the user has to be created *here*, which means this member
# has to be the primary. With every member at the default priority the election
# is a genuine race that the initiator usually but not always wins, and losing it
# is silent and permanent: initiate_replset waits for itself forever, no user is
# ever created, and every node in the set sits in "waiting for the root user"
# while the replica set itself looks perfectly healthy. Observed on
# replicaset-cluster, where node02 won an election node00 had initiated.
members_json() {
    local id=0 out="" entry host_port kind priority me matched=0
    me="$(hostname):${MONGO_PORT}"
    IFS=',' read -ra entries <<< "$RS_MEMBERS"
    for entry in "${entries[@]}"; do
        host_port="${entry%%:arbiter}"
        kind=""
        priority=""
        if [ "$entry" != "$host_port" ]; then
            kind=', arbiterOnly: true'
        elif [ "$host_port" = "$me" ]; then
            # 2 rather than 1: strictly greater than every other member is what
            # makes the outcome deterministic rather than merely likely.
            priority=', priority: 2'
            matched=1
        fi
        [ -n "$out" ] && out="${out}, "
        out="${out}{ _id: ${id}, host: \"${host_port}\"${kind}${priority} }"
        id=$((id + 1))
    done
    # Worth saying out loud rather than silently going back to a coin toss: it
    # means RS_MEMBERS does not name this container, which is a compose error.
    [ "$matched" = 1 ] || log "WARNING: ${me} is not in RS_MEMBERS; the election is a race again"
    printf '[%s]' "$out"
}

initiate_replset() {
    [ -n "$REPLSET" ] || { log "no REPLSET set — standalone, nothing to initiate"; return 0; }

    if msh --eval 'rs.status().ok' 2>/dev/null | grep -q '^1$' \
        || msh_auth --eval 'rs.status().ok' 2>/dev/null | grep -q '^1$'; then
        log "${REPLSET} already initiated"
        return 0
    fi

    local cfg
    cfg="{ _id: \"${REPLSET}\", $( [ -n "${CLUSTER_ROLE:-}" ] && [ "${CLUSTER_ROLE}" = configsvr ] && printf 'configsvr: true, ' )members: $(members_json) }"
    log "rs.initiate ${cfg}"
    msh --eval "rs.initiate(${cfg})" >&2

    # The user can only be created on the primary, and the election takes a
    # moment after initiate returns.
    #
    # Bounded, because the unbounded version is what turned a lost election into
    # a container that logs the same line every two seconds until someone reads
    # rs.status() by hand. members_json now pins the priority so this should not
    # happen, which is exactly why it needs to fail loudly if it ever does again.
    local waited=0
    until msh --eval 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true; do
        if [ "$waited" -ge 120 ]; then
            log "FATAL: still not primary after ${waited}s"
            log "  primary is: $(msh --eval 'rs.hello().primary' 2>/dev/null || echo unknown)"
            log "  the root user can only be created here, so no node in ${REPLSET}"
            log "  will ever register with PMM. Check the priorities in rs.conf()."
            return 1
        fi
        log "waiting to become primary ... (${waited}s)"
        sleep 2
        waited=$((waited + 2))
    done
}

create_root_user() {
    if msh_auth --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1; then
        log "${MONGO_ROOT_USER} already exists"
        return 0
    fi

    # createUser needs a primary, and the localhost exception that authorises it
    # exists only on the machine the shell runs on - so this can only ever be done
    # here, on this node, while this node is primary. Nothing can be delegated:
    # without a user there is no auth, and without auth rs.reconfig and
    # replSetStepUp are both refused, so a set that reaches this state cannot vote
    # its way out of it.
    #
    # initiate_replset pins this member's priority precisely so that cannot
    # happen. It still can on a set initiated by an older build of this script,
    # whose config has every member at the default priority and whose data volume
    # has outlived the container - and there the only way out is a human running
    # createUser on whichever member won. Saying so beats looping.
    if ! msh --eval 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true; then
        local primary
        primary="$(msh --eval 'rs.hello().primary' 2>/dev/null | tr -d '\r' || true)"
        log "FATAL: ${MONGO_ROOT_USER} does not exist and this member is not primary"
        log "  primary is: ${primary:-unknown}"
        log "  this set was initiated without a pinned priority, so recovery is manual."
        log "  Either wipe it and let this script initiate it again:"
        log "    docker compose --profile <profile> down -v"
        log "  or create the user on the primary yourself:"
        log "    docker exec ${primary%%:*} mongosh admin --quiet --port ${MONGO_PORT} \\"
        log "      --eval 'db.createUser({user:\"${MONGO_ROOT_USER}\", pwd:\"<password>\", roles:[{role:\"root\",db:\"admin\"},{role:\"userAdminAnyDatabase\",db:\"admin\"},{role:\"clusterAdmin\",db:\"admin\"}]})'"
        return 1
    fi

    log "creating ${MONGO_ROOT_USER} via the localhost exception"
    msh admin --eval "db.createUser({
        user: \"${MONGO_ROOT_USER}\",
        pwd: \"${MONGO_ROOT_PASSWORD}\",
        roles: [
            { role: \"root\", db: \"admin\" },
            { role: \"userAdminAnyDatabase\", db: \"admin\" },
            { role: \"clusterAdmin\", db: \"admin\" }
        ]
    })" >&2
}

# PBM's documented user and role set: root alone cannot run a logical restore, which
# deletes and rewrites admin.system.roles. Updated in place, so a set created by an
# older build of this script gets the roles too.
create_pbm_user() {
    [ "${PBM_ENABLED:-1}" = "1" ] || return 0
    msh_auth admin --eval "
        if (!db.getRole('pbmAnyAction')) {
            db.createRole({role: 'pbmAnyAction', roles: [],
                privileges: [{resource: {anyResource: true}, actions: ['anyAction']}]});
        }
        const roles = [{db: 'admin', role: 'readWrite', collection: ''},
            {db: 'admin', role: 'backup'}, {db: 'admin', role: 'clusterMonitor'},
            {db: 'admin', role: 'restore'}, {db: 'admin', role: 'pbmAnyAction'}];
        if (db.getUser('${PBM_MONGO_USER}')) {
            db.updateUser('${PBM_MONGO_USER}', {pwd: '${PBM_MONGO_PASSWORD}', roles: roles});
        } else {
            db.createUser({user: '${PBM_MONGO_USER}', pwd: '${PBM_MONGO_PASSWORD}', roles: roles});
        }" >/dev/null
    log "PBM user ${PBM_MONGO_USER} ready"
}

# PBM keeps its config in the database, so this runs on whichever member bootstraps
# the set, at every start. It writes the sandbox's store only while PBM has no storage
# or still points at the retired psmdb-minio, so a config a test or OM wrote survives.
configure_pbm_store() {
    [ -n "${PBM_S3_ENDPOINT:-}" ] || { log "no PBM store configured; skipping"; return 0; }
    local uri="mongodb://${PBM_MONGO_USER}:${PBM_MONGO_PASSWORD}@127.0.0.1:${MONGO_PORT}/?authSource=admin"
    local current
    current="$(PBM_MONGODB_URI="$uri" pbm config --out=json 2>/dev/null | python3 -c '
import json, sys
try:
    st = json.load(sys.stdin).get("storage") or {}
except ValueError:
    st = {}
t = st.get("type", "")
print(t, (st.get("s3") or {}).get("endpointUrl", "") if t == "s3" else "")' || true)"
    case "$current" in
        "" | " " | "s3 http://psmdb-minio:"*) ;;
        *) log "PBM already has a store ($current); leaving its config"; return 0 ;;
    esac
    local conf=/tmp/pbm-store.yaml
    cat > "$conf" <<EOF
storage:
  type: s3
  s3:
    endpointUrl: ${PBM_S3_ENDPOINT}
    bucket: ${PBM_S3_BUCKET:-pbm}
    prefix: ${REPLSET:-standalone}
    region: ${PBM_S3_REGION:-us-east-1}
    forcePathStyle: true
    credentials:
      access-key-id: ${PBM_S3_ACCESS_KEY:?}
      secret-access-key: ${PBM_S3_SECRET_KEY:?}
EOF
    PBM_MONGODB_URI="$uri" pbm config --file "$conf" >&2 || log "pbm config failed (non-fatal); check the store"
    log "PBM store configured"
}

add_shards() {
    [ -n "$SHARDS" ] || return 0
    until msh_auth --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1; do
        log "waiting for mongos to accept ${MONGO_ROOT_USER} ..."
        sleep 5
    done

    # A shard of svr0/svr1/arb0 — the omtest1 shape — has three voting members of
    # which only two can be written to, so the writable voting members are not
    # "strictly more than the voting majority" and addShard refuses outright:
    #
    #   Cannot add ... as a shard since the implicit default write concern on
    #   this shard is set to {w : 1}, because number of arbiters in the shard's
    #   configuration caused the number of writable voting members not to be
    #   strictly more than the voting majority.
    #
    # Setting the cluster-wide default explicitly is MongoDB's own prescribed
    # remedy. Harmless on arbiter-free shards, so it runs unconditionally.
    log "setting the cluster-wide default write concern (arbiters need it explicit)"
    msh_auth --eval 'db.adminCommand({setDefaultRWConcern: 1, defaultWriteConcern: {w: 1}})' \
        >/dev/null 2>&1 || log "setDefaultRWConcern failed; addShard may refuse"

    local group name hosts first_host
    IFS=';' read -ra groups <<< "$SHARDS"
    for group in "${groups[@]}"; do
        name="${group%%/*}"
        hosts="${group#*/}"
        first_host="${hosts%%,*}"

        # sh.addShard fails if the shard's own set has not elected a primary yet.
        until mongosh --quiet "mongodb://${MONGO_ROOT_USER}:${MONGO_ROOT_PASSWORD}@${first_host}/admin?authSource=admin" \
                --eval 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true; do
            log "waiting for ${name} to elect a primary ..."
            sleep 5
        done

        if msh_auth --eval 'db.adminCommand({listShards:1}).shards.map(s => s._id).join(",")' \
            2>/dev/null | grep -qw "$name"; then
            log "${name} already added"
            continue
        fi
        log "sh.addShard ${name}/${hosts}"
        msh_auth --eval "sh.addShard(\"${name}/${hosts}\")" >&2
    done
}

if [ "$RS_BOOTSTRAP" != "1" ] && [ "$SHARD_BOOTSTRAP" != "1" ]; then
    log "not a bootstrap node; nothing to do"
    exit 0
fi

wait_local_server

if [ "$RS_BOOTSTRAP" = "1" ]; then
    initiate_replset
    create_root_user
    create_pbm_user
    configure_pbm_store
fi

if [ "$SHARD_BOOTSTRAP" = "1" ]; then
    add_shards
fi

log "done"
