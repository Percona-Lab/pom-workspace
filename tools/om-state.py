#!/usr/bin/env python3
"""What the sandbox, PMM and Operations each say about the estate.

./om writes PMM's and SEP's answers into a directory and runs this with it; the
sandbox's own view (its containers and each set's rs.status()) is read here with
docker. Usage: om-state.py <mode> <dir>, where mode is

  verify-estate    lines for ./om verify: every running node is in PMM and in
                   the Operations estate, and neither keeps rows for nodes gone
  verify-topology  lines for ./om verify: OM's topology matches rs.status()
  env              the e2e topology JSON (schema_version 1) on stdout

Of a container's environment only the keys in ENV_KEYS are read, so no password
reaches the output. Verify lines are "<PASS|FAIL|WARN|info> <check> <text>".
"""

import datetime
import json
import os
import subprocess
import sys

PROJECT = "psmdb-sandbox"
ENV_KEYS = {"REPLSET", "ROLE", "PMM_CLUSTER", "MONGO_PORT", "RS_MEMBERS", "OM_NODE_FAULT", "CLUSTER_ROLE"}
PROFILES = os.environ.get("OM_PROFILES", "").split()
FAULT_PREFIX = "faults-"
# Fault nodes whose scan fails by design, with the code it fails with (psmdb/compose.yaml).
SCAN_FAULTS = {"no-pypi": "environment_setup_failed", "no-python": "environment_setup_failed",
               "crash": "scan_crashed", "silent": "no_output", "hang": "timed_out"}


def run(argv, timeout=30):
    try:
        done = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.stdout if done.returncode == 0 else None


def load(directory, name):
    try:
        with open(os.path.join(directory, name), encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


def rows(directory, name, fields):
    try:
        with open(os.path.join(directory, name), encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    except OSError:
        return None
    return [dict(zip(fields, (line.split("\t") + [""] * len(fields))[: len(fields)])) for line in lines if line.strip()]


def say(level, check, text):
    print("%s %s %s" % (level, check, text))


class Node:
    def __init__(self, raw):
        labels = raw["Config"].get("Labels") or {}
        env = dict(item.split("=", 1) for item in raw["Config"].get("Env") or [] if "=" in item)
        self.env = {key: value for key, value in env.items() if key in ENV_KEYS}
        self.name = raw["Name"].lstrip("/")
        self.service = labels.get("com.docker.compose.service", self.name)
        self.running = bool(raw["State"].get("Running"))
        self.started_at = raw["State"].get("StartedAt") or ""
        self.is_node = "om.client" in labels or "om.inputs" in labels
        self.port = int(self.env.get("MONGO_PORT") or 27017)
        role = self.env.get("ROLE", "mongod")
        self.fault = self.service[len(FAULT_PREFIX):] if self.service.startswith(FAULT_PREFIX) else None
        self.client = role == "client"
        self.mongos = role == "mongos"
        members = "," + self.env.get("RS_MEMBERS", "") + ","
        self.arbiter = ",%s:%d:arbiter," % (self.name, self.port) in members
        self.replset = self.env.get("REPLSET") or None
        self.cluster = self.env.get("PMM_CLUSTER") or None
        self.cluster_role = self.env.get("CLUSTER_ROLE") or None
        self.profile = max((p for p in PROFILES if self.service == p or self.service.startswith(p + "-")), key=len, default=None)
        self.state = None
        self.version = None

    @property
    def database(self):
        return not self.client


def sandbox():
    ids = (run(["docker", "ps", "-aq", "--filter", "label=com.docker.compose.project=" + PROJECT]) or "").split()
    if not ids:
        return []
    raw = json.loads(run(["docker", "inspect", *ids]) or "[]")
    return sorted((n for n in map(Node, raw) if n.is_node), key=lambda n: n.name)


MSH = 'mongosh "$(cat /root/.mongodb_uri)" --quiet --eval "%s"'
STATUS_JS = (
    "JSON.stringify({v: db.version(), m: (db.hello().setName ? "
    "rs.status().members.map(m => [m.name, m.stateStr]) : [])})"
)


def read_sets(nodes):
    """Fills state and version from each set's rs.status(), asked of one member."""
    by_set = {}
    for node in nodes:
        if node.running and node.database and not node.fault and not node.arbiter:
            by_set.setdefault(node.replset or node.name, []).append(node)
    names = {"%s:%d" % (n.name, n.port): n for n in nodes}
    for members in by_set.values():
        for node in members:
            out = run(["docker", "exec", node.name, "sh", "-c", MSH % STATUS_JS], timeout=25)
            try:
                answer = json.loads((out or "").strip().splitlines()[-1])
            except (ValueError, IndexError):
                continue
            node.version = answer.get("v")
            for host, state in answer.get("m") or []:
                if host in names:
                    names[host].state = state
                    names[host].version = names[host].version or answer.get("v")
            break


def pmm_view(directory):
    nodes = load(directory, "pmm-nodes.json")
    if not isinstance(nodes, dict):
        return None
    view = {"nodes": {}, "agents": {}, "services": {}, "service_ids": set(), "by_node": {}}
    for kind in ("generic", "container"):
        for item in nodes.get(kind) or []:
            view["nodes"][item["node_name"]] = item["node_id"]
    for item in (load(directory, "pmm-agents.json") or {}).get("pmm_agent") or []:
        view["agents"][item.get("runs_on_node_id")] = bool(item.get("connected"))
    for kind, items in (load(directory, "pmm-services.json") or {}).items():
        for item in items or []:
            view["service_ids"].add(item["service_id"])
            if kind == "mongodb":
                view["services"][item["service_name"]] = item
                view["by_node"].setdefault(item.get("node_id"), item)
    return view


def node_service(pmm, node):
    """The MongoDB service PMM has on this node: by node ID, so no naming convention."""
    return pmm["by_node"].get(pmm["nodes"].get(node.name)) or {}


def sep_view(directory):
    hosts = rows(directory, "sep-hosts.tsv",
                 ["node_id", "name", "executor_host", "last_success_at", "failing_since", "last_error_code"])
    services = rows(directory, "sep-services.tsv", ["service_id", "node_id", "name", "port"])
    if hosts is None:
        return None
    return {"hosts": {h["node_id"]: h for h in hosts}, "services": services or []}


def sandbox_name(name):
    return any(name == p or name.startswith(p + "-") for p in PROFILES)


def verify_estate(directory):
    nodes = sandbox()
    running = [n for n in nodes if n.running]
    if not running:
        say("FAIL", "nodes", "no sandbox node is running: ./om start replicaset-cluster")
        return
    say("info", "nodes", "%d running: %d database, %d client, %d fault" % (
        len(running), sum(n.database and not n.fault for n in running),
        sum(n.client and not n.fault for n in running), sum(bool(n.fault) for n in running)))

    pmm = pmm_view(directory)
    if pmm is None:
        say("FAIL", "pmm", "no answer from PMM's inventory: ./om verify server")
        return
    bad = 0
    for node in running:
        node_id = pmm["nodes"].get(node.name)
        if not node_id:
            say("FAIL", node.name, "not registered in PMM: ./om reregister " + node.service)
        elif not pmm["agents"].get(node_id):
            say("FAIL", node.name, "pmm-agent is not connected to PMM")
        elif node.database and not node.fault and not node_service(pmm, node):
            say("FAIL", node.name, "no MongoDB service in PMM: docker exec %s journalctl -u register" % node.name)
        else:
            continue
        bad += 1
    if not bad:
        say("PASS", "pmm", "%d node(s) registered, agents connected, every database a service" % len(running))
    present = {n.name for n in nodes}
    gone = sorted(name for name in pmm["nodes"] if sandbox_name(name) and name not in present)
    if gone:
        say("WARN", "pmm", "%d node(s) with no container left: %s" % (len(gone), ", ".join(gone)))

    sep = sep_view(directory)
    if sep is None:
        say("FAIL", "estate", "no answer from SEP's database: ./om verify server")
        return
    bad = 0
    for node in running:
        node_id = pmm["nodes"].get(node.name)
        if not node_id:
            continue
        host = sep["hosts"].get(node_id)
        level = "WARN" if node.fault else "FAIL"
        expected = SCAN_FAULTS.get(node.fault)
        if host and expected:
            code = host["last_error_code"]
            if code == expected:
                say("info", node.name, "fails its scan as designed (%s)" % code)
            elif code:
                say(level, node.name, "fails its scan with %s, its fault should give %s" % (code, expected))
            elif host["last_success_at"]:
                say(level, node.name, "answered its last scan, but its fault should fail it with %s: ./om recycle %s"
                    % (expected, node.service))
            else:
                say(level, node.name, "not scanned yet; its fault should fail it with %s: ./om inventory run" % expected)
            continue
        if not host:
            say(level, node.name, "not in the Operations estate yet: ./om inventory sync, then ./om inventory run")
        elif not host["last_success_at"]:
            say(level, node.name, "never probed: ./om inventory run")
        elif host["failing_since"]:
            say(level, node.name, "probe failing since %s: ./om inventory estate %s" % (host["failing_since"][:16], node.name))
        else:
            continue
        bad += level == "FAIL"
    if not bad:
        say("PASS", "estate", "every running node is in the Operations estate and probed")
    stale = sorted({s["name"] for s in sep["services"] if s["service_id"] not in pmm["service_ids"]})
    if stale:
        say("WARN", "estate", "%d service row(s) PMM no longer has: %s" % (len(stale), ", ".join(stale)))
    gone = sorted(h["name"] for h in sep["hosts"].values() if h["node_id"] not in pmm["nodes"].values())
    if gone:
        say("WARN", "estate", "%d host row(s) PMM no longer has: %s" % (len(gone), ", ".join(gone)))


ROLE_OF = {"PROCESS_ROLE_ARBITER": "arbiter", "PROCESS_ROLE_MONGOS": "mongos", "PROCESS_ROLE_MONGOD": "mongod"}


def topology_services(document):
    for env in document.get("environments") or []:
        for cluster in env.get("clusters") or []:
            for service in cluster.get("services") or []:
                yield cluster, service


def verify_topology(directory):
    document = load(directory, "topology.json")
    if not isinstance(document, dict) or "environments" not in document:
        note = (document or {}).get("message") if isinstance(document, dict) else None
        say("FAIL", "topology", "no topology from PMM: %s" % (note or "no answer from /v1/om/topology"))
        return
    snapshot = document.get("snapshot") or {}
    if snapshot.get("stale"):
        say("FAIL", "snapshot", "stale, observed %s: ./om topology run" % snapshot.get("observed_at", "?")[:19])
    else:
        say("PASS", "snapshot", "observed %s, run %s" % (snapshot.get("observed_at", "?")[:19], snapshot.get("run_id", "?")[:8]))

    nodes = sandbox()
    read_sets(nodes)
    seen = {service["service_name"]: (cluster, service) for cluster, service in topology_services(document)}
    checked = bad = 0
    for node in nodes:
        if not node.database or node.fault:
            continue
        entry = seen.get(node.name)
        if not node.running:
            if entry and entry[1].get("status") == "SERVICE_STATUS_UP":
                say("WARN", node.name, "stopped, but OM reports it up")
            continue
        checked += 1
        if not entry:
            say("FAIL", node.name, "not in OM's topology: ./om topology run")
            bad += 1
            continue
        cluster, service = entry
        want_role = "arbiter" if node.arbiter else "mongos" if node.mongos else "mongod"
        have_role = ROLE_OF.get(service.get("process_role"), service.get("process_role"))
        problems = []
        if service.get("status") != "SERVICE_STATUS_UP":
            problems.append("OM reports it %s" % service.get("status", "?").replace("SERVICE_STATUS_", "").lower())
        if have_role != want_role:
            problems.append("OM's role is %s, it is a %s" % (have_role, want_role))
        if node.state and service.get("state") and service["state"] != node.state:
            problems.append("OM says %s, the set says %s" % (service["state"], node.state))
        if cluster.get("name") != node.cluster:
            problems.append("OM puts it in %s, PMM's label is %s" % (cluster.get("name"), node.cluster))
        if problems:
            say("FAIL", node.name, "; ".join(problems))
            bad += 1
    if not checked:
        say("FAIL", "topology", "no running database node to compare: ./om start replicaset-cluster")
    elif not bad:
        say("PASS", "topology", "%d running member(s) match their sets: state, role, cluster, up" % checked)


def git_sha(path):
    out = run(["git", "-C", path, "rev-parse", "HEAD"])
    return out.strip() if out else None


def member_role(node):
    if node.mongos:
        return "mongos"
    if node.arbiter:
        return "arbiter"
    if node.cluster_role in ("configsvr", "shardsvr"):
        return node.cluster_role
    if not node.replset:
        return "standalone"
    return {"PRIMARY": "primary", "SECONDARY": "secondary"}.get(node.state, (node.state or "unknown").lower())


def os_release(node):
    out = run(["docker", "exec", node.name, "sh", "-c", '. /etc/os-release && echo "$ID $VERSION_ID"'], timeout=10)
    parts = (out or "").split()
    return (parts + [None, None])[:2]


def env_json(directory):
    nodes = [n for n in sandbox() if n.running]
    read_sets(nodes)
    pmm = pmm_view(directory) or {"nodes": {}, "services": {}}
    version = load(directory, "pmm-version.json") or {}
    root = os.environ.get("OM_ROOT", ".")
    capabilities = load(directory, "capabilities.json") or {}

    clusters = {}
    for node in nodes:
        if not node.database or node.fault or not node.cluster:
            continue
        cluster = clusters.setdefault(node.cluster, {
            "name": node.cluster,
            "kind": "standalone",
            "compose_profile": node.profile,
            "mongodb_version": None,
            "members": [],
        })
        if node.mongos or node.cluster_role:
            cluster["kind"] = "sharded"
        elif node.replset and cluster["kind"] == "standalone":
            cluster["kind"] = "replicaset"
        cluster["mongodb_version"] = cluster["mongodb_version"] or node.version
        cluster["members"].append({
            "service": node.service,
            "node_name": node.name,
            "pmm_node_id": pmm["nodes"].get(node.name),
            "pmm_service_id": node_service(pmm, node).get("service_id"),
            "pmm_service_name": node_service(pmm, node).get("service_name"),
            "role": member_role(node),
            "replica_set": node.replset,
            "host": node.name,
            "port": node.port,
        })

    install_targets, fault_nodes = [], []
    for node in nodes:
        if node.fault:
            fault_nodes.append({
                "service": node.service,
                "node_name": node.name,
                "pmm_node_id": pmm["nodes"].get(node.name),
                "fault": node.fault,
            })
        elif node.client:
            os_id, os_version = os_release(node)
            node_id = pmm["nodes"].get(node.name)
            install_targets.append({
                "service": node.service,
                "node_name": node.name,
                "pmm_node_id": node_id,
                "os": {"ubuntu": "ubuntu", "rocky": "rocky"}.get(os_id, os_id),
                "os_version": os_version,
                "empty": not any(s.get("node_id") == node_id for s in pmm["services"].values()),
            })

    document = {
        "schema_version": 1,
        "generated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "build": {
            "workspace": {"sha": git_sha(root), "pin": os.environ.get("OM_PIN") or None},
            "pmm": {"sha": git_sha(os.path.join(root, "pmm")), "server_version": (version.get("server") or {}).get("full_version") or version.get("version")},
            "sep": {"sha": git_sha(os.path.join(root, "SEP"))},
        },
        "pmm": {"url": os.environ.get("OM_PMM_URL")},
        "capabilities": capabilities,
        "clusters": [clusters[name] for name in sorted(clusters)],
        "install_targets": install_targets,
        "fault_nodes": fault_nodes,
    }
    json.dump(document, sys.stdout, indent=2)
    sys.stdout.write("\n")


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("verify-estate", "verify-topology", "env"):
        sys.exit(__doc__)
    mode, directory = sys.argv[1:]
    {"verify-estate": verify_estate, "verify-topology": verify_topology, "env": env_json}[mode](directory)


if __name__ == "__main__":
    main()
