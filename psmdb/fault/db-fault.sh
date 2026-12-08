#!/bin/sh
# Breaks a database fault node once it has registered with PMM (om-fault-db.service
# runs this after register.service). Before that, the node has to work normally:
# register.sh needs mongod answering with the real password to write
# /root/.mongodb_uri, and PMM has to know the service for a scan to target it.
#
#   db-auth   the password in /root/.mongodb_uri becomes a wrong one. The scan has
#             not read that file since PMM-15974, so it has to scan OK: this node
#             is the regression test for the credential-free scan.
#   db-down   mongod is frozen (SIGSTOP), so the scan's connection times out:
#             database_unreachable. PMM shows the member down meanwhile.

set -eu

# register.service is a oneshot that restarts on failure, so being ordered after
# it does not mean it succeeded. The credentials file is what it writes last.
i=0
until [ -s /root/.mongodb_uri ]; do
    i=$((i + 1))
    [ "$i" -le 120 ] || { echo "no /root/.mongodb_uri after 10 minutes; fault not applied" >&2; exit 1; }
    sleep 5
done

case "$(cat /srv/fault/fault)" in
    db-auth)
        sed -i 's|^\(mongodb://[^:]*\):[^@]*@|\1:om-fault-wrong-password@|' /root/.mongodb_uri
        echo "db-auth: /root/.mongodb_uri now carries a wrong password" ;;
    db-down)
        pkill -STOP -x mongod
        echo "db-down: mongod frozen; docker exec <node> pkill -CONT -x mongod undoes it" ;;
esac
