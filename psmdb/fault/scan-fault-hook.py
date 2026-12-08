# om fault hook - installed as the stdlib sitecustomize.py of a fault node by
# psmdb/fault/apply-fault.sh. Acts only inside an OM inventory scan's payload and
# leaves every other Python process on the node alone.
#
# The scan's payload runs as `<alloc>/venv/bin/python3 -u script.py`, and a
# `venv --copies` interpreter still imports sitecustomize from its base
# interpreter's stdlib directory, which is where this file lives. The scan is told
# apart from other jobs by `probe_database` in the config the dispatcher sends as
# Nomad meta; no other job carries that key. pip, dnf and the node's own scripts
# never reach the check.
import os as _os
import sys as _sys

#: Written by apply-fault.sh: crash, silent or hang.
_MODE_FILE = "/srv/fault/scan-hook-mode"


def _om_scan_fault():
    config = _os.environ.get("NOMAD_META_config") or _os.environ.get(
        "NOMAD_META_CONFIG", ""
    )
    if "probe_database" not in config:
        return
    if not (_sys.argv and _sys.argv[0].endswith("script.py")):
        return
    try:
        with open(_MODE_FILE) as handle:
            mode = handle.read().strip()
    except OSError:
        return
    if mode == "crash":
        _sys.stderr.write(
            "Traceback (most recent call last):\n"
            '  File "script.py", line 1, in <module>\n'
            "RuntimeError: scan crash injected by the om fault node image\n"
        )
        _sys.stderr.flush()
        _os._exit(1)
    if mode == "silent":
        _os._exit(0)
    if mode == "hang":
        import time

        time.sleep(3600)


_om_scan_fault()

# Chain to a sitecustomize the base image already had (Ubuntu ships one), so
# everything the hook ignores behaves exactly as on an unfaulted node.
_ORIGINAL = _os.path.join(_os.path.dirname(__file__), "sitecustomize.py.om-orig")
if _os.path.exists(_ORIGINAL):
    with open(_ORIGINAL) as _handle:
        exec(compile(_handle.read(), _ORIGINAL, "exec"))
