#!/usr/bin/env bash
# `./om pbm fixtures` runs this inside a replica set's PBM member. It records what the
# backup design's host steps would read from this PBM release, in the states the
# server must parse, under /tmp/om-fixtures/<version>/: one file per command, plus
# manifest.tsv (file, exit code, bytes, command). Credentials are redacted. It
# changes the cluster: a backup, a cancelled one, a restore, a delete, a resync, and
# a storage endpoint broken for a few seconds and put back.
set -uo pipefail
set -a; . /run/container.env; . /etc/default/pbm-agent; set +a

V="$(pbm version --short)"
DIR="/tmp/om-fixtures/$V"
DATA_URI="${PBM_MONGODB_URI}&replicaSet=${REPLSET}"
rm -rf "$DIR"
mkdir -p "$DIR"
printf 'file\texit\tbytes\tcommand\n' > "$DIR/manifest.tsv"

n=0
cap() { # label command... -> NN-label.json (stdout) and NN-label.err (stderr, if any)
  local label="$1" f rc
  shift
  n=$(( n + 1 ))
  f="$(printf '%s/%02d-%s' "$DIR" "$n" "$label")"
  "$@" > "$f.json" 2> "$f.err" < /dev/null
  rc=$?
  [[ -s "$f.err" ]] || rm -f "$f.err"
  printf '%s\t%s\t%s\t%s\n' "${f##*/}.json" "$rc" "$(stat -c %s "$f.json")" "$*" >> "$DIR/manifest.tsv"
  return "$rc"
}
jget() { python3 -c "import json, sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ''))" "$1" "$2" 2>/dev/null; }
last() { ls "$DIR"/[0-9]*-"$1".json | tail -n 1; }
m() { mongosh --quiet "$DATA_URI" --eval "$1" > /dev/null; }
idle() {
  local i
  for i in $(seq 1 120); do
    pbm status -o json 2>/dev/null \
      | python3 -c 'import json, sys; sys.exit(1 if json.load(sys.stdin).get("running") else 0)' && return 0
    sleep 1
  done
  return 1
}
settle() { # describe-backup|describe-restore name -> waits for a final status
  local i st
  for i in $(seq 1 180); do
    st="$(pbm "$1" "$2" -o json 2>/dev/null | python3 -c 'import json, sys; print(json.load(sys.stdin).get("status", ""))' 2>/dev/null)"
    case "$st" in done|error|canceled|cancelled|partlyDone) return 0 ;; esac
    sleep 1
  done
}
name_of() { # label -> the backup or restore name its start step printed
  local f v
  f="$(last "$1")"
  v="$(jget "$f" name)"
  [[ -n "$v" ]] || v="$(grep -h -o '[0-9]\{4\}-[0-9T:.-]*Z' "$f" "${f%.json}.err" 2>/dev/null | head -n 1)"
  echo "$v"
}

yes=()
if pbm restore --help 2>&1 | grep -q -- '--yes'; then yes=(--yes); fi

m "const d = db.getSiblingDB('om_fixtures'); d.dropDatabase();
   for (let b = 0; b < 4; b++) { const docs = [];
     for (let i = 0; i < 500; i++) docs.push({_id: b * 500 + i, v: 'x'.repeat(200)});
     d.c.insertMany(docs); }"
idle

cap version pbm version -o json
cap idle-status pbm status -o json
cap idle-config pbm config -o json
cap idle-list pbm list -o json
cap profile-list pbm profile list -o json

cap backup-start pbm backup --type=logical -o json
b1="$(name_of backup-start)"
cap backup-running-status pbm status -o json
cap backup-running-describe pbm describe-backup "$b1" -o json
settle describe-backup "$b1"
cap backup-done-describe pbm describe-backup "$b1" -o json
cap backup-done-list pbm list -o json
cap backup-done-status pbm status -o json

idle
cap cancel-start pbm backup --type=logical -o json
b2="$(name_of cancel-start)"
cap cancel-backup pbm cancel-backup -o json
settle describe-backup "$b2"
cap cancel-describe pbm describe-backup "$b2" -o json

idle
m "db.getSiblingDB('om_fixtures').dropDatabase()"
cap restore-start pbm restore "$b1" "${yes[@]}" -o json
r1="$(name_of restore-start)"
# Right after the start PBM may not have written the restore's record yet.
cap restore-starting-describe pbm describe-restore "$r1" -o json
for _ in $(seq 1 60); do
  pbm describe-restore "$r1" -o json > /dev/null 2>&1 && break
  sleep 0.5
done
cap restore-running-describe pbm describe-restore "$r1" -o json
cap restore-running-status pbm status -o json
settle describe-restore "$r1"
cap restore-done-describe pbm describe-restore "$r1" -o json

idle
cap delete-backup pbm delete-backup --yes "$b1" -o json
cap resync pbm config --force-resync -o json
sleep 5
idle
cap resync-list pbm list -o json
cap logs pbm logs -t 100 -o json

# Storage unreachable: point the storage somewhere dead, read, and put it back.
type="$(pbm config -o json | python3 -c 'import json, sys; print((json.load(sys.stdin).get("storage") or {}).get("type", ""))')"
case "$type" in
  s3) key=storage.s3.endpointUrl dead=http://psmdb-s3:9 ;;
  filesystem) key=storage.filesystem.path dead=/var/lib/pbm/om-fixtures-missing ;;
  *) key="" ;;
esac
# `pbm config <key>` prints "[key=value]", so values come from the JSON.
cfg_get() {
  pbm config -o json 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
for part in sys.argv[1].split("."):
    d = (d or {}).get(part)
print(d or "")' "$1"
}
if [[ -n "$key" ]]; then
  orig="$(cfg_get "$key")"
  [[ -n "$orig" ]] || key=""
fi
if [[ -n "$key" ]]; then
  trap 'pbm config --set "$key=$orig" > /dev/null 2>&1; pbm config --force-resync > /dev/null 2>&1' EXIT
  idle
  pbm config --set "$key=$dead" > /dev/null 2>&1
  sleep 5
  cap broken-status pbm status -o json
  cap broken-backup pbm backup --type=logical -o json
  pbm config --set "$key=$orig" > /dev/null 2>&1
  pbm config --force-resync > /dev/null 2>&1
  trap - EXIT
  [[ "$(cfg_get "$key")" == "$orig" ]] || echo "$key is not $orig again: fix it with ./om pbm storage" >&2
  idle
fi
m "db.getSiblingDB('om_fixtures').dropDatabase()"

# Every value the node holds as a secret, and every JSON value under a secret-like key.
python3 - "$DIR" <<'PY'
import json, os, re, sys
secrets = [os.environ.get(k, "") for k in
           ("PBM_S3_ACCESS_KEY", "PBM_S3_SECRET_KEY", "PBM_MONGO_PASSWORD", "MONGO_ROOT_PASSWORD")]
secrets = [s for s in secrets if len(s) >= 4]
uri = os.environ.get("PBM_MONGODB_URI", "")
key = re.compile(r"secret|password|access-key|accesskey|token|credential", re.I)

def secret(k, v):
    # PBM masks its own credentials as "***" from 2.13; a fixture keeps that mask.
    return key.search(k) and isinstance(v, str) and v and set(v) != {"*"}

def scrub(o):
    if isinstance(o, dict):
        return {k: ("<redacted>" if secret(k, v) else scrub(v)) for k, v in o.items()}
    if isinstance(o, list):
        return [scrub(v) for v in o]
    return o

for name in os.listdir(sys.argv[1]):
    path = os.path.join(sys.argv[1], name)
    text = open(path, encoding="utf-8", errors="replace").read()
    if name.endswith(".json"):
        try:
            data = json.loads(text)
            if scrub(data) != data:
                text = json.dumps(scrub(data)) + "\n"
        except ValueError:
            pass
    for s in [uri] + secrets:
        if s:
            text = text.replace(s, "<redacted>")
    open(path, "w", encoding="utf-8").write(text)
PY
echo "$DIR"
