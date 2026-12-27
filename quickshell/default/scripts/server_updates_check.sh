#!/usr/bin/env bash
# Counts of pending apt updates on HOST, for the dashboard's update button - read-only,
# just reads apt's existing cache (the daily apt timers and unattended-upgrades keep
# that reasonably fresh) rather than running `apt-get update` itself on every poll.
#
#   server_updates_check.sh HOST
#
# Prints "total|security", or nothing (non-zero exit) on failure.
set -uo pipefail

HOST="$1"
mkdir -p ~/.ssh/controlmasters

timeout 8 ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -o ControlMaster=auto -o ControlPersist=120s -o "ControlPath=~/.ssh/controlmasters/%r@%h:%p" \
    "root@$HOST" '
list=$(apt list --upgradable 2>/dev/null | tail -n +2)
total=$(printf "%s\n" "$list" | grep -c . || true)
security=$(printf "%s\n" "$list" | grep -c -- -security || true)
echo "${total:-0}|${security:-0}"
'
