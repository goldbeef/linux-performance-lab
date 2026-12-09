# Shared helpers for scenario scripts. Sourced by every scenarios/*.sh, both
# when run by `lab` and when run by `perfdiag eval` (which sources the
# scenario from a temp file, hence LAB_ROOT instead of a relative path).
#
# Rules for scenarios:
#   setup()    starts the fault and keeps running (blocks); the caller kills
#              its whole process group at the end.
#   teardown() undoes every system change; must be idempotent and safe to run
#              even if setup never ran.
#   verify()   optional; prints evidence, returns 0 if the fault is in effect.
#   check()    optional; prints why the scenario cannot run here, returns 1.
#
# No `set -e` here: this file is sourced into other people's shells.

: "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}"
LAB_BIN=$LAB_ROOT/bin
LAB_STATE=${LAB_STATE:-/var/tmp/linux-perf-lab}   # survives between setup and teardown processes
LAB_TMP=${LAB_TMP:-/var/tmp/linux-perf-lab/data}  # scratch files for disk scenarios
CG_ROOT=/sys/fs/cgroup
NCPU=$(nproc)
mkdir -p "$LAB_STATE" "$LAB_TMP" 2>/dev/null

log() { printf '[lab] %s\n' "$*" >&2; }

# lab_bin NAME -> path of a hand-written demo, building it if needed.
lab_bin() {
  local b=$LAB_BIN/lab-$1
  [ -x "$b" ] || make -s -C "$LAB_ROOT" >&2 || return 1
  echo "$b"
}

# ---------- saving and restoring files / sysctls ----------

_orig() { local k=${1//\//_}; echo "$LAB_STATE/orig$k"; }

# set_file PATH VALUE: remember the first original value, then write.
set_file() {
  local o; o=$(_orig "$1")
  [ -e "$o" ] || cat "$1" > "$o" || return 1
  echo "$2" > "$1"
}

# restore_file PATH: write back the remembered value, if any.
restore_file() {
  local o; o=$(_orig "$1")
  [ -e "$o" ] || return 0
  cat "$o" > "$1" 2>/dev/null
  rm -f "$o"
}

# set_choice FILE VALUE / restore_choice FILE: for sysfs files that list the
# options with the current one in brackets, e.g. THP "always [madvise] never".
set_choice() {
  local o; o=$(_orig "$1")
  [ -e "$o" ] || grep -o '\[[^]]*\]' "$1" | tr -d '[]' > "$o" || return 1
  echo "$2" > "$1"
}
restore_choice() { restore_file "$1"; }

# save_sysctl KEY: remember the original value without changing it.
save_sysctl() { local p; p=$(sysctl_path "$1"); local o; o=$(_orig "$p"); [ -e "$o" ] || cat "$p" > "$o"; }

sysctl_path() { echo "/proc/sys/${1//.//}"; }
set_sysctl() { set_file "$(sysctl_path "$1")" "$2"; }
restore_sysctl() { restore_file "$(sysctl_path "$1")"; }

# mem_avail_pct_kb PCT: PCT% of MemAvailable, in KiB. (stress-ng's own "N%"
# is a share of *free* memory, which is small when page cache is large.)
mem_avail_pct_kb() { awk -v p="$1" '/^MemAvailable:/ { printf "%d\n", $2 * p / 100 }' /proc/meminfo; }

# ---------- cgroup v2 ----------

cg_path() { echo "$CG_ROOT/lab-$1"; }

# cg_create NAME: create /sys/fs/cgroup/lab-NAME with cpu, memory, io enabled.
cg_create() {
  [ -f "$CG_ROOT/cgroup.controllers" ] || { log "cgroup v2 is not mounted at $CG_ROOT"; return 1; }
  local c
  for c in cpu memory io; do
    grep -qw "$c" "$CG_ROOT/cgroup.subtree_control" 2>/dev/null ||
      echo "+$c" > "$CG_ROOT/cgroup.subtree_control" 2>/dev/null
  done
  mkdir -p "$(cg_path "$1")"
}

cg_set() { echo "$3" > "$(cg_path "$1")/$2"; }

# cg_exec NAME CMD...: run CMD inside the cgroup (in the foreground).
cg_exec() {
  local cg; cg=$(cg_path "$1"); shift
  sh -c 'echo $$ > "$1/cgroup.procs" && shift && exec "$@"' cg_exec "$cg" "$@"
}

# cg_destroy NAME: kill everything inside, then remove it.
cg_destroy() {
  local cg; cg=$(cg_path "$1")
  [ -d "$cg" ] || return 0
  if [ -e "$cg/cgroup.kill" ]; then
    echo 1 > "$cg/cgroup.kill" 2>/dev/null
  else
    xargs -r kill -9 < "$cg/cgroup.procs" 2>/dev/null
  fi
  local i
  for i in $(seq 50); do rmdir "$cg" 2>/dev/null && return 0; sleep 0.1; done
  log "could not remove $cg"
}

# cg_stat NAME FILE KEY: a "key value" field from e.g. cpu.stat.
cg_stat() { awk -v k="$3" '$1 == k { print $2 }' "$(cg_path "$1")/$2" 2>/dev/null; }

# ---------- tc on lo ----------

# netem_lo ARGS...: add a netem root qdisc on lo. Refuses to replace a
# non-default qdisc that someone else configured.
netem_lo() {
  if tc qdisc show dev lo | grep -qv -e noqueue -e 'qdisc netem' -e '^$'; then
    log "lo already has a qdisc: $(tc qdisc show dev lo); refusing to replace it"
    return 1
  fi
  modprobe sch_netem 2>/dev/null
  tc qdisc replace dev lo root netem "$@"
}
netem_lo_clear() { tc qdisc show dev lo | grep -q netem && tc qdisc del dev lo root 2>/dev/null; true; }

# ---------- counters, for verify() ----------

proc_stat() { awk -v k="$1" '$1 == k { print $2 }' /proc/stat; }
vmstat_get() { awk -v k="$1" '$1 == k { print $2 }' /proc/vmstat; }

# snmp FILE GROUP FIELD: /proc/net/snmp or /proc/net/netstat, e.g. snmp snmp Tcp RetransSegs
snmp() {
  awk -v g="$2:" -v f="$3" '$1 == g { if (!hdr) { for (i = 2; i <= NF; i++) if ($i == f) col = i; hdr = 1 } else { print $col; exit } }' "/proc/net/$1"
}

# psi RESOURCE [some|full] [avg10|avg60]
psi() {
  awk -v kind="${2:-some}" -v f="${3:-avg10}" '$1 == kind { for (i = 2; i <= NF; i++) { split($i, kv, "="); if (kv[1] == f) print kv[2] } }' "/proc/pressure/$1" 2>/dev/null
}

# disk_of DIR: block device name (as in /proc/diskstats) holding DIR, e.g. sda2.
disk_of() { basename "$(findmnt -no SOURCE -T "$1" 2>/dev/null)"; }

# parent_disk DEV: the whole disk a partition belongs to (sda2 -> sda).
parent_disk() { local p; p=$(lsblk -no PKNAME "/dev/$1" 2>/dev/null | head -1); echo "${p:-$1}"; }

# disk_writes DEV: write requests completed (field 8 of /proc/diskstats).
disk_writes() { awk -v d="$1" '$3 == d { print $8 }' /proc/diskstats; }

# disk_flushes DEV: flush requests completed (field 19 of /proc/diskstats, kernel >= 5.5).
disk_flushes() { awk -v d="$1" '$3 == d { print $19 }' /proc/diskstats; }

# disk_util_pct DEV SECONDS: % of the window the device had IO in flight (iostat %util).
disk_util_pct() {
  local a b
  a=$(awk -v d="$1" '$3 == d { print $13 }' /proc/diskstats)
  sleep "$2"
  b=$(awk -v d="$1" '$3 == d { print $13 }' /proc/diskstats)
  echo $(( (${b:-0} - ${a:-0}) / ($2 * 10) ))
}

# delta SECONDS CMD...: run CMD (prints a number) twice, SECONDS apart; print the difference.
delta() {
  local s=$1; shift
  local a b
  a=$("$@"); sleep "$s"; b=$("$@")
  echo $(( ${b:-0} - ${a:-0} ))
}

# rate SECONDS CMD...: like delta, divided by SECONDS.
rate() { local s=$1; shift; echo $(( $(delta "$s" "$@") / s )); }

# cpu_busy_pct CPU SECONDS: busy % of one CPU ("cpu" for all) over the window.
cpu_busy_pct() {
  local a b
  a=$(awk -v c="$1" '$1 == c { idle = $5 + $6; t = 0; for (i = 2; i <= 9; i++) t += $i; print t, idle }' /proc/stat)
  sleep "$2"
  b=$(awk -v c="$1" '$1 == c { idle = $5 + $6; t = 0; for (i = 2; i <= 9; i++) t += $i; print t, idle }' /proc/stat)
  echo "$a $b" | awk '{ dt = $3 - $1; di = $4 - $2; printf "%d\n", dt ? 100 * (dt - di) / dt : 0 }'
}

# cpu_sys_pct SECONDS: % of all CPU time spent in system mode over the window.
cpu_sys_pct() {
  local a b
  a=$(awk '$1 == "cpu" { t = 0; for (i = 2; i <= 9; i++) t += $i; print t, $4 }' /proc/stat)
  sleep "$1"
  b=$(awk '$1 == "cpu" { t = 0; for (i = 2; i <= 9; i++) t += $i; print t, $4 }' /proc/stat)
  echo "$a $b" | awk '{ dt = $3 - $1; printf "%d\n", dt ? 100 * ($4 - $2) / dt : 0 }'
}

# tracepoint_count EVENT SECONDS: system-wide hits of a tracepoint (needs perf).
tracepoint_count() {
  perf stat -x, -e "$1" -a -- sleep "$2" 2>&1 | awk -F, -v e="$1" '$3 == e { print $1 + 0 }'
}

# stop_procs PATTERN: for teardown. Stop processes whose command line matches
# PATTERN (pkill -f): TERM, up to 5 s to exit, then KILL. fio runs its job in a
# new session, out of reach of the process-group kill, and a job blocked in
# heavy writeback throttling has been seen to outlive a single TERM.
stop_procs() {
  local i
  pkill -f -- "$1" 2>/dev/null || return 0
  for i in $(seq 50); do pgrep -f -- "$1" >/dev/null || return 0; sleep 0.1; done
  pkill -KILL -f -- "$1" 2>/dev/null; sleep 0.5
  ! pgrep -f -- "$1" >/dev/null
}

# lab_ready: called by setup() once its preparation (writing scratch files,
# filling caches) is done and the fault is running. A scenario that calls it
# declares "# ready: SECONDS" in its header; the runner (lab, or perfdiag eval)
# passes READY_FILE and waits for it before the warmup, because preparation
# takes seconds on a fast disk and minutes on a slow one. teardown() should
# call lab_unready.
lab_ready() { [ -z "${READY_FILE:-}" ] || touch "$READY_FILE"; }
lab_unready() { [ -z "${READY_FILE:-}" ] || rm -f "$READY_FILE"; }

# expect_gt LABEL VALUE THRESHOLD: print evidence, succeed when VALUE > THRESHOLD.
expect_gt() {
  local ok
  ok=$(awk -v v="$2" -v t="$3" 'BEGIN { print (v + 0 > t + 0) ? 1 : 0 }')
  if [ "$ok" = 1 ]; then echo "ok   $1 = $2 (> $3)"; else echo "FAIL $1 = $2 (want > $3)"; return 1; fi
}

# ---------- victims: periodic one-line latency reports in the setup log ----------

# victim_sched [CYCLICTEST ARGS...]: scheduling latency every 5s.
victim_sched() {
  command -v cyclictest >/dev/null || { log "cyclictest not installed (rt-tests); no scheduling victim"; sleep infinity; }
  while :; do
    cyclictest -m -q -t1 -i 1000 -D 5 "$@" 2>/dev/null | awk '/^T:/ { print "[victim] cyclictest us: avg=" $(NF-2) " max=" $NF }'
  done
}

# victim_rr [NETPERF TEST ARGS...]: request/response latency every 5s (needs netserver).
victim_rr() {
  while :; do
    netperf -H 127.0.0.1 -t TCP_RR -l 5 "$@" -- -o P50_LATENCY,P99_LATENCY,MAX_LATENCY,TRANSACTION_RATE 2>&1 |
      awk -F, 'NF == 4 && $1 ~ /^[0-9.]+$/ { printf "[victim] netperf TCP_RR us: p50=%s p99=%s max=%s tps=%s\n", $1, $2, $3, $4 }
               /error|fail/ { print "[victim] netperf: " $0 }'
    sleep 1
  done
}

# start_netserver: start netserver unless one is running; only stop_netserver
# kills it, and only if we started it.
start_netserver() {
  pgrep -x netserver >/dev/null && return 0
  netserver -p 12865 >/dev/null 2>&1 && touch "$LAB_STATE/netserver.ours"
  sleep 0.3
}
stop_netserver() {
  [ -e "$LAB_STATE/netserver.ours" ] || return 0
  pkill -x netserver 2>/dev/null
  rm -f "$LAB_STATE/netserver.ours"
}
