#!/bin/sh
# ExecStartPre of pbm-agent.service (systemd/pbm-agent.service.d/om-sandbox.conf): waits
# until register.sh has written this cluster's URI into /etc/default/pbm-agent.
until grep -q '^# written by register.sh' /etc/default/pbm-agent 2>/dev/null; do
    sleep 3
done
