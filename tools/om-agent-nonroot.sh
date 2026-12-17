#!/usr/bin/env bash
# Demo helper for the PMM-16079 elevation gate (NOT a product script).
# Flips a sandbox node's pmm-agent between root and non-root(pmm-agent user),
# so install/import measure agent.elevation = none and the ElevationFix wizard fires.
#   off <node>     run pmm-agent as non-root  -> elevation "none"      (blocks install/import)
#   fix <node>     add sudoers NOPASSWD: ALL   -> elevation "sudo_all"  (passes; agent still non-root)
#   on  <node>     restore root pmm-agent      -> elevation "root"      (clean reset)
#   status <node>  show current user + sudoers drop-in
set -euo pipefail
act="${1:?usage: $0 off|fix|on|status <node> [node...]}"; shift
TMP=/usr/local/percona/pmm/tmp
for node in "$@"; do
  case "$act" in
    off)
      # Environment=HOME: a non-root pmm-agent otherwise keeps HOME=/root from the
      # container env snapshot, and its bundled Nomad client's artifact getter then
      # dies on the unreadable /root/.netrc. Node images with the entrypoint
      # env-snapshot fix set the per-user HOME themselves, so this is redundant but
      # harmless there; kept so the toggle also works on images built before it.
      docker exec "$node" bash -c "
        chown -R pmm-agent:pmm-agent /srv/agent-state/$node '$TMP'
        mkdir -p /etc/systemd/system/pmm-agent.service.d
        printf '[Service]\nUser=pmm-agent\nGroup=pmm-agent\nNoNewPrivileges=no\nEnvironment=HOME=/usr/local/percona\n' \
          > /etc/systemd/system/pmm-agent.service.d/10-nonroot.conf
        rm -f /etc/sudoers.d/pmm-agent
        systemctl daemon-reload && systemctl restart pmm-agent" ;;
    fix)
      docker exec "$node" bash -c "
        printf 'pmm-agent ALL=(root) NOPASSWD: ALL\n' > /etc/sudoers.d/pmm-agent
        chmod 0440 /etc/sudoers.d/pmm-agent" ;;
    on)
      docker exec "$node" bash -c "
        rm -f /etc/systemd/system/pmm-agent.service.d/10-nonroot.conf /etc/sudoers.d/pmm-agent
        rmdir /etc/systemd/system/pmm-agent.service.d 2>/dev/null || true
        chown -R root:root /srv/agent-state/$node '$TMP'
        systemctl daemon-reload && systemctl restart pmm-agent" ;;
    status)
      echo "== $node =="
      docker exec "$node" bash -c "
        ps -o user:12,pid,comm -C pmm-agent | tail -n +1
        if [ -f /etc/sudoers.d/pmm-agent ]; then echo 'sudoers: present'; else echo 'sudoers: absent'; fi" ;;
    *) echo "unknown action: $act" >&2; exit 2 ;;
  esac
  [ "$act" = status ] || echo "$act $node: done"
done
