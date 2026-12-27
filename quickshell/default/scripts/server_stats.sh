#!/usr/bin/env bash
# Generic read-only CPU/RAM/disk/load/network snapshot of one of nico's two servers
# (gaming-mit-nommi.de / nomminommi23.de), reused by Bar.qml's server-stats taskbar button -
# nico already has passwordless root SSH to both (see the nommi-server-admin skill), this
# just reuses it on a timer instead of logging in by hand. Mirrors stats.sh's own CPU/mem/disk
# math (same /proc/stat delta, same MemAvailable-based percentage, same per-mount I/O
# sampling) minus GPU and temperature: verified on both hosts there's nothing real to read -
# `sensors` isn't installed and /sys/class/thermal has no zones (no sensor passthrough on a
# VPS), and lspci only shows a paravirtual display adapter (QEMU stdvga / QXL), no GPU.
#
#   server_stats.sh HOST
#
# Prints "cpu|memPct|memUsedGB|memTotalGB|load1|load5|load15|core0,core1,...|mounts|
# netDevice|netRxKBps|netTxKBps", or nothing (non-zero exit) if the host didn't answer in
# time - BatchMode so a broken/missing key fails instantly instead of hanging on a password
# prompt, and the outer `timeout` is a hard backstop against a stuck connection. mounts is
# "path,pct,totalGiB,usedGiB,availGiB,device,readKBps,writeKBps" per real mounted
# filesystem, separated by ";", root (/) always first. netDevice is whatever interface the
# default route actually uses - on nomminommi23.de in particular, `ip addr` also lists a pile
# of docker/mailcow veth and bridge interfaces that would just be noise here.
set -euo pipefail

HOST="$1"

timeout 8 ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    "root@$HOST" 'bash -s' <<'EOF'
netdev=$(ip route show default 2>/dev/null | awk '{print $5; exit}')

snap1=$(mktemp)
snap2=$(mktemp)
grep '^cpu' /proc/stat > "$snap1"
io1=$(cat /proc/diskstats)
net_rx1=0; net_tx1=0
if [ -n "$netdev" ] && [ -d "/sys/class/net/$netdev/statistics" ]; then
    net_rx1=$(cat "/sys/class/net/$netdev/statistics/rx_bytes")
    net_tx1=$(cat "/sys/class/net/$netdev/statistics/tx_bytes")
fi
t1=$(date +%s%N)
sleep 0.3
grep '^cpu' /proc/stat > "$snap2"
io2=$(cat /proc/diskstats)
net_rx2=0; net_tx2=0
if [ -n "$netdev" ] && [ -d "/sys/class/net/$netdev/statistics" ]; then
    net_rx2=$(cat "/sys/class/net/$netdev/statistics/rx_bytes")
    net_tx2=$(cat "/sys/class/net/$netdev/statistics/tx_bytes")
fi
t2=$(date +%s%N)
dt_s=$(awk -v a="$t1" -v b="$t2" 'BEGIN{print (b-a)/1000000000}')
net_rx_kbps=$(awk -v r1="$net_rx1" -v r2="$net_rx2" -v dt="$dt_s" 'BEGIN{d=r2-r1; print (d>0&&dt>0)?d/1024/dt:0}')
net_tx_kbps=$(awk -v t1="$net_tx1" -v t2="$net_tx2" -v dt="$dt_s" 'BEGIN{d=t2-t1; print (d>0&&dt>0)?d/1024/dt:0}')

cpu_result=$(awk '
NR==FNR {
    idle1[$1] = $5+$6
    total1[$1] = $2+$3+$4+$5+$6+$7+$8+$9
    next
}
{
    idle2 = $5+$6
    total2 = $2+$3+$4+$5+$6+$7+$8+$9
    dt = total2 - total1[$1]
    di = idle2 - idle1[$1]
    pct = (dt > 0) ? int((dt-di)*100/dt) : 0
    print $1, pct
}' "$snap1" "$snap2")
rm -f "$snap1" "$snap2"

io_result=$(awk -v dt="$(awk -v a="$t1" -v b="$t2" 'BEGIN{print (b-a)/1000000000}')" '
NR==FNR { rs[$3] = $6; ws[$3] = $10; next }
$3 in rs {
    dr = $6 - rs[$3]; dw = $10 - ws[$3]
    printf "%s|%.0f|%.0f\n", $3, dr*512/1024/dt, dw*512/1024/dt
}' <(echo "$io1") <(echo "$io2"))

cpu=$(echo "$cpu_result" | awk '$1=="cpu"{print $2}')
percore=$(echo "$cpu_result" | awk '$1!="cpu"{printf "%s,", $2}' | sed 's/,$//')

mem_line=$(awk '/MemTotal/{t=$2} /MemAvailable/{a=$2} END{printf "%d|%.1f|%.1f", (t-a)*100/t, (t-a)/1024/1024, t/1024/1024}' /proc/meminfo)

load=$(awk '{printf "%s|%s|%s", $1, $2, $3}' /proc/loadavg)

real_mounts=$(df --output=source,pcent,size,used,avail,target \
    -x tmpfs -x devtmpfs -x squashfs -x proc -x sysfs -x overlay -x efivarfs \
    -x devpts -x cgroup -x cgroup2 -x pstore -x bpf -x tracefs -x mqueue \
    -x hugetlbfs -x fusectl -x configfs -x debugfs -x autofs -x binfmt_misc -x ramfs \
    2>/dev/null | tail -n +2)
ordered_mounts=$(printf '%s\n' "$real_mounts" | awk '$6=="/"'; printf '%s\n' "$real_mounts" | awk '$6!="/"')
mounts=$(awk -v OFS=',' '
NR==FNR { split($0, a, "|"); io_r[a[1]] = a[2]; io_w[a[1]] = a[3]; next }
NF {
    gsub("%", "", $2)
    dev = $1
    sub("^/dev/", "", dev)
    r = (dev in io_r) ? io_r[dev] : 0
    w = (dev in io_w) ? io_w[dev] : 0
    printf "%s,%s,%.0f,%.0f,%.0f,%s,%s,%s;", $6, $2, $3/1024/1024, $4/1024/1024, $5/1024/1024, dev, r, w
}' <(echo "$io_result") <(printf '%s\n' "$ordered_mounts"))
mounts=${mounts%;}

echo "${cpu}|${mem_line}|${load}|${percore}|${mounts}|${netdev}|${net_rx_kbps}|${net_tx_kbps}"
EOF
