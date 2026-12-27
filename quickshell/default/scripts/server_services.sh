#!/usr/bin/env bash
# Service status list for the server dashboard - polymorphic by host, since the two
# servers run completely different things: nomminommi23.de is all docker (mailcow +
# Gitea), gaming-mit-nommi.de has no docker at all and instead runs Minecraft servers
# directly via systemd (see ~/.claude/skills/nommi-server-admin/references/hosts.md).
# Rather than hardcoding which host gets which section, this detects it live: docker
# present -> container list; otherwise a minecraft server directory -> per-server
# systemctl status (including stopped ones, which a plain `systemctl list-units` would
# have silently skipped since they're not loaded as units until started).
#
#   server_services.sh HOST
#
# Prints "kind|name1,status1;name2,status2;...", kind is "docker" or "minecraft" (or
# "none" with an empty list if neither applies), or nothing (non-zero exit) on failure.
# status is "up"/"down" for docker (derived from `docker ps -a`'s own Up/Exited text) or
# the raw systemctl state (active/inactive/failed/...) for minecraft.
set -euo pipefail

HOST="$1"
mkdir -p ~/.ssh/controlmasters

timeout 8 ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -o ControlMaster=auto -o ControlPersist=120s -o "ControlPath=~/.ssh/controlmasters/%r@%h:%p" \
    "root@$HOST" 'bash -s' <<'EOF'
if command -v docker >/dev/null 2>&1; then
    list=$(docker ps -a --format '{{.Names}}|{{.Status}}' 2>/dev/null | awk -F'|' '
    { status = ($2 ~ /^Up/) ? "up" : "down"; printf "%s,%s;", $1, status }')
    echo "docker|${list%;}"
elif [ -d /game-servers/minecraft ]; then
    list=""
    for d in /game-servers/minecraft/*/; do
        name=$(basename "$d")
        state=$(systemctl is-active "mc-server@${name}" 2>/dev/null || true)
        [ -z "$state" ] && state="inactive"
        list="${list}${name},${state};"
    done
    echo "minecraft|${list%;}"
else
    echo "none|"
fi
EOF
