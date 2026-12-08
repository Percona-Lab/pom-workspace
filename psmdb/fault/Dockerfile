# Fault nodes: an ordinary sandbox node, broken in one deliberate way.
#
# Built FROM the image the node would otherwise run - the Rocky client host for
# the scan and install faults, the database node for the two database faults -
# so everything except the fault is exactly what ./om normally starts. The fault
# itself is picked per container by OM_NODE_FAULT and applied by apply-fault.sh
# on every start; see that script, and the `faults` profile in ../compose.yaml.
#
# Build context is psmdb/, so the paths below are relative to it:
#   docker build -f fault/Dockerfile --build-arg BASE_IMAGE=<image> -t <tag> .
ARG BASE_IMAGE=openmanager/pmm-client-node-rocky:3
FROM ${BASE_IMAGE}

COPY fault/apply-fault.sh fault/db-fault.sh fault/scan-fault-hook.py /srv/fault/
COPY fault/om-fault-db.service fault/om-fault-port.service /etc/systemd/system/
RUN chmod 755 /srv/fault/apply-fault.sh /srv/fault/db-fault.sh

ENTRYPOINT ["/srv/fault/apply-fault.sh"]
CMD ["/sbin/init"]
