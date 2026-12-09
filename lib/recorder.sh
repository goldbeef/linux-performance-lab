#!/usr/bin/env bash
# recorder.sh DIR: the sampler behind `lab run -r`.
#
# Every second it reads counters from /proc and appends one row to
# DIR/metrics.csv: rates over the last second and current gauges, tagged with
# the phase lab writes to DIR/.phase (baseline, prepare, fault, teardown,
# after). Phase changes go to DIR/phases.csv. If sysstat is installed it also
# keeps the stock tools' own output for reading by eye: mpstat.txt,
# vmstat.txt, iostat.txt. Runs until killed; lab starts it in its own process
# group and kills the group.
set -u
DIR=${1:?usage: recorder.sh DIR}
cd "$DIR" || exit 1

command -v mpstat >/dev/null && { mpstat -P ALL 1 > mpstat.txt 2>&1 & }
command -v vmstat >/dev/null && { vmstat -t 1 > vmstat.txt 2>&1 & }
command -v iostat >/dev/null && { iostat -x -t 1 > iostat.txt 2>&1 & }

# Whole disks only (partitions would double-count; loop/ram devices are noise).
DISKS=$(ls /sys/block 2>/dev/null | grep -vE '^(loop|ram|zram|sr|fd|nbd)' | paste -sd' ' -)

# snapshot: one line of raw counters in a fixed order (see the names below).
snapshot() {
  awk -v disks=" $DISKS " '
    FILENAME == "/proc/stat" && $1 == "cpu" { usr = $2 + $3; sys = $4; idle = $5; iow = $6; irq = $7 + $8; steal = $9 }
    FILENAME == "/proc/stat" && $1 == "procs_running" { run = $2 }
    FILENAME == "/proc/stat" && $1 == "ctxt" { ctxt = $2 }
    FILENAME == "/proc/stat" && $1 == "intr" { intr = $2 }
    FILENAME == "/proc/stat" && $1 == "processes" { forks = $2 }
    FILENAME == "/proc/meminfo" && $1 == "MemAvailable:" { avail = $2 }
    FILENAME == "/proc/meminfo" && $1 == "Cached:" { cached = $2 }
    FILENAME == "/proc/meminfo" && $1 == "Dirty:" { dirty = $2 }
    FILENAME == "/proc/meminfo" && $1 == "AnonPages:" { anon = $2 }
    FILENAME == "/proc/vmstat" && $1 ~ /^pgscan_(kswapd|direct)$/ { scan += $2 }
    FILENAME == "/proc/vmstat" && $1 == "pgmajfault" { majflt = $2 }
    FILENAME == "/proc/vmstat" && $1 ~ /^allocstall/ { stall += $2 }
    FILENAME == "/proc/vmstat" && $1 == "compact_stall" { compact = $2 }
    FILENAME == "/proc/diskstats" && index(disks, " " $3 " ") { dr += $4; drs += $6; dw += $8; dws += $10; dt += $13 }
    FILENAME == "/proc/net/dev" && FNR > 2 { sub(/^ */, ""); split($0, a, /[: ]+/)
      if (a[1] == "lo") lo += a[2]; else { rx += a[2]; tx += a[10] } }
    FILENAME == "/proc/net/snmp" && $1 == "Tcp:" { if ($2 ~ /^[0-9]/) for (i = 2; i <= NF; i++) { if (th[i] == "RetransSegs") retr = $i } else for (i = 2; i <= NF; i++) th[i] = $i }
    FILENAME == "/proc/net/snmp" && $1 == "Udp:" { if ($2 ~ /^[0-9]/) for (i = 2; i <= NF; i++) { if (uh[i] == "RcvbufErrors") rcvbuf = $i } else for (i = 2; i <= NF; i++) uh[i] = $i }
    FILENAME == "/proc/net/netstat" && $1 == "TcpExt:" { if ($2 ~ /^[0-9]/) for (i = 2; i <= NF; i++) { if (xh[i] == "ListenOverflows") lov = $i } else for (i = 2; i <= NF; i++) xh[i] = $i }
    FILENAME == "/proc/pressure/cpu" && $1 == "some" { split($2, p, "="); pcpu = p[2] }
    FILENAME == "/proc/pressure/memory" && $1 == "some" { split($2, p, "="); pmem = p[2] }
    FILENAME == "/proc/pressure/io" && $1 == "some" { split($2, p, "="); pio = p[2] }
    FILENAME ~ /nf_conntrack_count$/ { ct = $1 }
    END { printf "%s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s %s\n",
      usr+0, sys+0, idle+0, iow+0, irq+0, steal+0, run+0, ctxt+0, intr+0, forks+0, avail+0, cached+0, dirty+0, anon+0,
      scan+0, majflt+0, stall+0, compact+0, dr+0, drs+0, dw+0, dws+0, dt+0, rx+0, tx+0, lo+0, retr+0, rcvbuf+0, lov+0,
      pcpu+0, pmem+0, pio+0 }
  ' /proc/stat /proc/meminfo /proc/vmstat /proc/diskstats /proc/net/dev /proc/net/snmp /proc/net/netstat \
    /proc/pressure/cpu /proc/pressure/memory /proc/pressure/io 2>/dev/null
}

conntrack() { cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo 0; }

echo "time,t,phase,cpu_usr,cpu_sys,cpu_iowait,cpu_irq_soft,cpu_steal,cpu_idle,runnable,ctxsw_s,intr_s,forks_s,mem_avail_mb,cached_mb,dirty_mb,anon_mb,pgscan_s,majflt_s,allocstall_s,compact_stall_s,disk_r_s,disk_w_s,disk_rkb_s,disk_wkb_s,disk_util,net_rx_kbs,net_tx_kbs,lo_kbs,tcp_retrans_s,udp_rcvbuf_err_s,listen_overflow_s,conntrack,psi_cpu,psi_mem,psi_io" > metrics.csv
echo "phase,start_t" > phases.csv

t0=$EPOCHREALTIME
read -r -a prev <<< "$(snapshot)"
tprev=$t0
phase_prev=""
while :; do
  sleep 1
  read -r -a cur <<< "$(snapshot)"
  now=$EPOCHREALTIME
  phase=$(cat .phase 2>/dev/null || echo unknown)
  t=$(awk -v a="$now" -v b="$t0" 'BEGIN { printf "%.1f", a - b }')
  [ "$phase" = "$phase_prev" ] || { echo "$phase,$t" >> phases.csv; phase_prev=$phase; }
  awk -v p="${prev[*]}" -v c="${cur[*]}" -v dt="$(awk -v a="$now" -v b="$tprev" 'BEGIN { print a - b }')" \
      -v t="$t" -v phase="$phase" -v ct="$(conntrack)" -v ts="$(date +%H:%M:%S)" 'BEGIN {
    n = split(p, P, " "); split(c, C, " ")
    for (i = 1; i <= n; i++) D[i] = C[i] - P[i]
    cpu = D[1] + D[2] + D[3] + D[4] + D[5] + D[6]; if (cpu <= 0) cpu = 1
    printf "%s,%s,%s,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%.1f,%d,%d,%d,%d,%d,%d,%d,%.2f,%.2f,%.2f\n",
      ts, t, phase,
      D[1] * 100 / cpu, D[2] * 100 / cpu, D[4] * 100 / cpu, D[5] * 100 / cpu, D[6] * 100 / cpu, D[3] * 100 / cpu,
      C[7], D[8] / dt, D[9] / dt, D[10] / dt,
      C[11] / 1024, C[12] / 1024, C[13] / 1024, C[14] / 1024,
      D[15] / dt, D[16] / dt, D[17] / dt, D[18] / dt,
      D[19] / dt, D[21] / dt, D[20] / 2 / dt, D[22] / 2 / dt, (D[23] / 10 / dt > 100 ? 100 : D[23] / 10 / dt),
      D[24] / 1024 / dt, D[25] / 1024 / dt, D[26] / 1024 / dt,
      D[27] / dt, D[28] / dt, D[29] / dt, ct, C[30], C[31], C[32]
  }' >> metrics.csv
  prev=("${cur[@]}"); tprev=$now
done
