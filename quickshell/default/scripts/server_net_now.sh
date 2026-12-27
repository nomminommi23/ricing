#!/usr/bin/env bash
# One instant RX/TX byte reading for the server dashboard's network graph - no sleep, no
# delta math, just the raw cumulative counters. The dashboard samples this every 2-3s
# itself and computes the rate client-side from the gap between two readings (same
# pattern as Bar.qml's own local netIoProc), since a server_stats.sh-style sleep-based
# delta would mean a 0.3s stall every single sample while the dashboard is open.
#
#   server_net_now.sh HOST
#
# Prints "iface|rx_bytes|tx_bytes", or nothing (non-zero exit) on failure. Uses an SSH
# ControlMaster socket (see ~/.ssh/controlmasters/) so the dashboard's frequent polling
# reuses one connection instead of renegotiating SSH every couple of seconds.
set -euo pipefail

HOST="$1"
mkdir -p ~/.ssh/controlmasters

timeout 5 ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -o ControlMaster=auto -o ControlPersist=120s -o "ControlPath=~/.ssh/controlmasters/%r@%h:%p" \
    "root@$HOST" '
dev=$(ip route show default 2>/dev/null | awk "{print \$5; exit}")
if [ -n "$dev" ] && [ -d "/sys/class/net/$dev/statistics" ]; then
    echo "$dev|$(cat "/sys/class/net/$dev/statistics/rx_bytes")|$(cat "/sys/class/net/$dev/statistics/tx_bytes")"
fi
'
