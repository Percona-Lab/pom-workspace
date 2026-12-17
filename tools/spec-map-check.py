#!/usr/bin/env python3
"""Checks a pmm-specs folder's map against GitHub: each pull request's state and base branch.

A pmm-specs README maps spec items to tickets and pull requests. In its tables, a cell names a
percona/pmm or percona/pmm-extensions PR as a link followed by its state ("draft", "open",
"merged ..." or "closed"), and a table with a "Base branch" column gives each PR's base in
backticks. A table under a line that says "Closed pull requests" lists closed PRs. This
prints one PASS, FAIL or WARN line per PR and exits 1 on a FAIL:
  FAIL  the state or base the map gives is not the PR's state or base now
  WARN  the map gives a PR no state
usage: tools/spec-map-check.py README.md [README.md ...]   ("-" reads stdin)
"""
import json
import re
import subprocess
import sys

LINK = re.compile(r"\[[^\]]*\]\((https://github\.com/percona/(pmm|pmm-extensions)/pull/(\d+))\)")
STATES = (("merged", "MERGED"), ("closed", "CLOSED"), ("draft", "DRAFT"), ("open", "OPEN"), ("ready", "OPEN"))


def cells(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def claims(text):
    """(repo, number, claimed state or None, claimed base or None, line number) from the tables."""
    out, base_col, heading = [], None, ""
    for number, line in enumerate(text.splitlines(), 1):
        if not line.lstrip().startswith("|"):
            base_col = None
            heading = line if line.strip() else heading
            continue
        implied = "CLOSED" if re.search(r"closed pull requests", heading, re.I) else None
        row = cells(line)
        if any(c.lower() == "base branch" for c in row):
            base_col = [c.lower() for c in row].index("base branch")
            continue
        for i, cell in enumerate(row):
            links = list(LINK.finditer(cell))
            for k, m in enumerate(links):
                after = cell[m.end(): links[k + 1].start() if k + 1 < len(links) else len(cell)].lower()
                words = re.findall(r"[a-z]+", after.split(";")[0].split(",")[0])
                state = next((s for word, s in STATES if word in words[:3]), implied)
                base = None
                if base_col is not None and base_col < len(row) and base_col != i:
                    found = re.search(r"`([^`]+)`", row[base_col])
                    base = found.group(1) if found else None
                out.append((m.group(2), int(m.group(3)), state, base, number))
    return out


def github(prs):
    """{(repo, number): {state, isDraft, baseRefName}} in one GraphQL query per repository."""
    found = {}
    for repo in sorted({r for r, _ in prs}):
        numbers = sorted({n for r, n in prs if r == repo})
        fields = " ".join("p%d: pullRequest(number: %d) { state isDraft baseRefName }" % (n, n) for n in numbers)
        query = 'query { repository(owner: "percona", name: "%s") { %s } }' % (repo, fields)
        out = subprocess.run(["gh", "api", "graphql", "-f", "query=" + query], capture_output=True, text=True)
        data = json.loads(out.stdout or "{}").get("data", {}).get("repository") or {}
        for n in numbers:
            if data.get("p%d" % n):
                found[(repo, n)] = data["p%d" % n]
    return found


def main():
    paths = sys.argv[1:]
    if not paths or paths[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 2
    failed = False
    for path in paths:
        text = sys.stdin.read() if path == "-" else open(path).read()
        rows = claims(text)
        live = github({(r, n) for r, n, _, _, _ in rows})
        for repo, number, state, base, line in rows:
            name = "%s#%d (line %d)" % (repo, number, line)
            pr = live.get((repo, number))
            if not pr:
                print("FAIL  %s: not found on GitHub" % name)
                failed = True
                continue
            now = "DRAFT" if pr["state"] == "OPEN" and pr["isDraft"] else pr["state"]
            problems = []
            if state and state != now and not (state == "OPEN" and now == "DRAFT"):
                problems.append("map says %s, it is %s" % (state.lower(), now.lower()))
            if base and base != pr["baseRefName"]:
                problems.append("map says base %s, it is %s" % (base, pr["baseRefName"]))
            if problems:
                print("FAIL  %s: %s" % (name, "; ".join(problems)))
                failed = True
            elif not state and not base:
                print("WARN  %s: no state given (it is %s)" % (name, now.lower()))
            else:
                print("PASS  %s: %s" % (name, now.lower() + (", base " + base if base else "")))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
