#!/usr/bin/env bash
# Recent journalctl lines for the server dashboard's log panel - read-only, no filtering
# beyond what journalctl does by default, just the newest N lines.
#
#   server_logs.sh HOST [LINES]
#
# Prints the raw lines (newest last), or nothing (non-zero exit) on failure.
set -euo pipefail

HOST="$1"
LINES="${2:-40}"
[[ "$LINES" =~ ^[0-9]+$ ]] || LINES=40
mkdir -p ~/.ssh/controlmasters

timeout 8 ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -o ControlMaster=auto -o ControlPersist=120s -o "ControlPath=~/.ssh/controlmasters/%r@%h:%p" \
    "root@$HOST" "journalctl -n $LINES --no-pager -o short-iso 2>&1"
