#!/usr/bin/env bash
# `./om verify pbm` runs this inside a replica set member that runs pbm-agent: a
# logical backup, a restore checked by dbHash, a delete and a resync from storage.
# Each result is one line, "<PASS|FAIL|WARN|info> <check> <text>", and the last line
# is "END", so a script that stops early cannot read as a pass.
set -uo pipefail
set -a; . /run/container.env; . /etc/default/pbm-agent; set +a

DB=om_verify_pbm
# The member-local URI PBM uses, widened to the set, so data goes to the primary.
DATA_URI="${PBM_MONGODB_URI}&replicaSet=${REPLSET}"

say() { printf '%s %s %s\n' "$1" "$2" "$3"; }
end() { echo END; exit 0; }
m() { mongosh --quiet "$DATA_URI" --eval "$1"; }
json() { python3 -c "import json, sys; d = json.load(sys.stdin); $1"; }
idle() {
  local i
  for i in $(seq 1 120); do
    pbm status --out=json 2>/dev/null | json 'sys.exit(1 if d.get("running") else 0)' && return 0
    sleep 1
  done
  return 1
}
fingerprint() {
  m "const d = db.getSiblingDB('$DB'); print(d.runCommand({dbHash: 1}).md5 + '/' + d.c.countDocuments())"
}
backup_name() { grep -o "'[0-9T:.-]*Z'" | head -n 1 | tr -d "'"; }
listed() { pbm list --out=json 2>/dev/null | json 'print(" ".join(s["name"] for s in d.get("snapshots") or []))'; }

status="$(pbm status -s cluster 2>&1)"
agents="$(grep -c 'pbm-agent' <<<"$status")"
okays="$(grep 'pbm-agent' <<<"$status" | grep -c ' OK')"
versions="$(grep -o 'pbm-agent \[v[0-9.]*\]' <<<"$status" | sort -u | grep -o '[0-9.]*[0-9]' | paste -sd, -)"
if (( agents > 0 && agents == okays )); then
  say PASS agents "$okays of $agents OK, PBM ${versions:-?}"
else
  say FAIL agents "$okays of $agents OK: $(grep 'pbm-agent' <<<"$status" | grep -v ' OK' | head -n 1 | sed 's/^ *- *//')"
  end
fi
[[ "$versions" != *,* ]] || say WARN agents "the members run different PBM releases: $versions"

storage="$(pbm config --out=json 2>/dev/null | json '
st = d.get("storage") or {}
t = st.get("type", "")
if t == "s3":
    s3 = st.get("s3") or {}
    print("s3", s3.get("endpointUrl", ""), s3.get("bucket", "") + "/" + s3.get("prefix", ""))
elif t == "filesystem":
    print("filesystem", (st.get("filesystem") or {}).get("path", ""))
else:
    print(t)' 2>/dev/null)"
if [[ -n "$storage" ]]; then say PASS storage "$storage"; else say FAIL storage "PBM has no storage configured"; end; fi

m "const d = db.getSiblingDB('$DB'); d.dropDatabase(); const crypto = require('crypto');
   for (let b = 0; b < 10; b++) { const docs = [];
     for (let i = 0; i < 1000; i++) docs.push({_id: b * 1000 + i, p: crypto.randomBytes(256).toString('base64')});
     d.c.insertMany(docs); }" >/dev/null || { say FAIL data "could not write $DB through $REPLSET's primary"; end; }
before="$(fingerprint)"

idle || { say FAIL backup "PBM stayed busy for 2 minutes"; end; }
t0=$SECONDS
if out="$(pbm backup --type=logical --wait 2>&1)" && b1="$(backup_name <<<"$out")" && [[ -n "$b1" ]]; then
  say PASS backup "$b1 logical, $(( SECONDS - t0 ))s"
else
  say FAIL backup "$(tail -n 1 <<<"$out")"; end
fi

m "db.getSiblingDB('$DB').dropDatabase()" >/dev/null
# 2.17 wants --yes without a tty; 2.6 has no such flag.
yes=()
if pbm restore --help 2>&1 | grep -q -- '--yes'; then yes=(--yes); fi
idle
t0=$SECONDS
if out="$(pbm restore "$b1" "${yes[@]}" --wait 2>&1)"; then
  after="$(fingerprint)"
  if [[ "$after" == "$before" ]]; then
    say PASS restore "$DB dbHash and count match, $(( SECONDS - t0 ))s"
  else
    say FAIL restore "reported success, but $DB is ${after:-empty} instead of $before"
  fi
else
  say FAIL restore "$(tail -n 1 <<<"$out")"
fi

idle
if out="$(pbm backup --type=logical --wait 2>&1)" && b2="$(backup_name <<<"$out")" && [[ -n "$b2" ]]; then
  :
else
  say FAIL resync "the second backup failed: $(tail -n 1 <<<"$out")"; end
fi
idle
if pbm delete-backup --yes "$b1" >/dev/null 2>&1 && [[ " $(listed) " != *" $b1 "* ]]; then
  say PASS delete "$b1"
else
  say FAIL delete "$b1 is still listed"
fi

# Forget every backup PBM knows of, then rebuild the list from storage alone.
m "db.getSiblingDB('admin').pbmBackups.deleteMany({})" >/dev/null
pbm config --force-resync >/dev/null 2>&1
got=""
for _ in $(seq 1 60); do
  got="$(listed)"
  [[ " $got " == *" $b2 "* ]] && break
  sleep 1
done
if [[ " $got " == *" $b2 "* && " $got " != *" $b1 "* ]]; then
  say PASS resync "$b2 came back from storage"
else
  say FAIL resync "after a resync PBM lists: ${got:-nothing}"
fi

idle
pbm delete-backup --yes "$b2" >/dev/null 2>&1 || say WARN cleanup "could not delete $b2"
m "db.getSiblingDB('$DB').dropDatabase()" >/dev/null || say WARN cleanup "could not drop $DB"
end
