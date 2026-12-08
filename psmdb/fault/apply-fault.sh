#!/bin/sh
# Entrypoint of the fault node images (psmdb/fault/Dockerfile): breaks this node in
# the one way OM_NODE_FAULT names, then hands over to the normal node entrypoint, so
# the node still registers with PMM and runs a Nomad agent like any other.
#
# Each fault makes one thing fail, so its effect can be watched in the Operations
# pages: an inventory scan that fails with a known last_error_code, or a MongoDB
# install that fails at a known step. Applied on every start and idempotent, so a
# restarted node is still broken the same way. psmdb/compose.yaml's `faults` profile
# declares one node per fault; the table there says what each should produce.
#
# Two faults are not applied here because Docker owns the thing they change:
# low-disk is a 1 GiB tmpfs over /var/lib/mongo and no-repo is an extra_hosts
# entry, both in compose.yaml.

set -eu

FAULT="${OM_NODE_FAULT:-}"
FAULT_DIR=/srv/fault

log() { printf '[apply-fault] %s\n' "$*" >&2; }

# The scan hook goes in the stdlib directory of the interpreter prepare-env builds
# the scan's venv from; scan-fault-hook.py says why that reaches the scan and
# nothing else.
install_scan_hook() {
    std=$(python3 -c 'import sysconfig; print(sysconfig.get_paths()["stdlib"])')
    target="$std/sitecustomize.py"
    if ! grep -qs "om fault hook" "$target"; then
        # Keep one the base image ships (Ubuntu's apport hook); the hook chains to it.
        if [ -e "$target" ] || [ -L "$target" ]; then
            mv "$target" "$std/sitecustomize.py.om-orig"
        fi
        cp "$FAULT_DIR/scan-fault-hook.py" "$target"
    fi
    printf '%s\n' "$1" > "$FAULT_DIR/scan-hook-mode"
}

enable_unit() {
    ln -sf "/etc/systemd/system/$1" "/etc/systemd/system/multi-user.target.wants/$1"
}

case "$FAULT" in
    "")
        log "OM_NODE_FAULT is empty: starting as an ordinary node" ;;
    no-pypi)
        # Refuses connections at once rather than timing out, so prepare-env fails
        # in seconds with pip's own "No matching distribution" error.
        printf '[global]\nindex-url = http://127.0.0.1:9/simple\ntimeout = 3\nretries = 0\nno-cache-dir = true\n' \
            > /etc/pip.conf ;;
    no-python)
        # -L as well as -e: on Rocky /usr/bin/python3 is a relative symlink, which
        # -e follows and reports missing once it has been moved.
        if [ -e /usr/bin/python3 ] || [ -L /usr/bin/python3 ]; then
            mv /usr/bin/python3 "$FAULT_DIR/python3.moved"
        fi ;;
    crash|silent|hang)
        install_scan_hook "$FAULT" ;;
    mongod-present)
        # Enough of a mongod for install's pre_check to find on PATH and for the
        # scan to read an installed version off; it is not a server.
        cat > /usr/local/bin/mongod <<'EOF'
#!/bin/sh
echo "db version v7.0.43-23"
echo "(fake binary from the om fault node image - mongod-present)"
EOF
        chmod 755 /usr/local/bin/mongod ;;
    port-busy)
        enable_unit om-fault-port.service ;;
    db-auth|db-down)
        enable_unit om-fault-db.service ;;
    low-disk|no-repo)
        log "$FAULT is set up by compose.yaml, nothing to do here" ;;
    *)
        log "unknown OM_NODE_FAULT '$FAULT'; starting as an ordinary node" ;;
esac

[ -n "$FAULT" ] && log "applied fault: $FAULT"
printf '%s\n' "$FAULT" > "$FAULT_DIR/fault"

exec /srv/scripts/entrypoint.sh "$@"
