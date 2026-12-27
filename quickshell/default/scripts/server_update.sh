#!/usr/bin/env bash
# Runs the apt full-upgrade sequence on HOST, streaming output line-by-line for the
# dashboard's live update view (same sequence as the nommi-server-admin skill's
# references/procedures.md §1 - NEEDRESTART_MODE=l so a library update doesn't restart
# a live MC server mid-session).
#
#   server_update.sh HOST
#
# Prints apt's output as it happens, then a final "DASHBOARD_UPDATE_DONE_EXIT=N" line
# the dashboard watches for to know the run is over.
set -uo pipefail

HOST="$1"
mkdir -p ~/.ssh/controlmasters

ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -o ControlMaster=auto -o ControlPersist=120s -o "ControlPath=~/.ssh/controlmasters/%r@%h:%p" \
    "root@$HOST" '
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1
mkdir -p /root/apache-migration
dpkg -l > /root/apache-migration/dpkg-vor-update-$(date +%F).txt
stdbuf -oL -eL apt-get update 2>&1
stdbuf -oL -eL apt-get -y -o Dpkg::Options::=--force-confold full-upgrade 2>&1
stdbuf -oL -eL apt-get -y autoremove --purge 2>&1
echo "DASHBOARD_UPDATE_DONE_EXIT=$?"
'
