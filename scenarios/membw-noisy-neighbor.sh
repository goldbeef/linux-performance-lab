# description: Noisy neighbour: stress-ng stream saturates memory bandwidth next to a memory-bound service
# symptom: The service (PID {pid}) got slower although its own CPU and the code did not change; it is not waiting for CPU
# root_cause: stress-ng --stream runs on the other CPUs (all but the service's core and its SMT siblings) and saturates memory bandwidth and the shared last-level cache. The service (lab-latprobe, memory-bound work, pinned to its own otherwise idle core) does the same work per request, but each request takes longer because its cache misses wait behind the neighbour's traffic: its "work" time rises while its wakeup latency does not. The report should name memory bandwidth / LLC contention from stress-ng (stream) as the cause.
# expect: memory bandwidth|bandwidth|LLC|last.level cache|cache (miss|contention)|noisy neighbo
# expect: stress-ng|stream
# pid: lab-latprobe
# requires: stress-ng taskset
# warmup: 12
#@ category: memory
#@ observe: perf stat -e cycles,instructions,cache-misses -p <pid> -- sleep 5   # IPC drops
#@ observe: the work_us column of lab-latprobe in the log vs its baseline line
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

# The victim runs on the last CPU; the neighbour gets every CPU outside that
# CPU's core, so the slowdown comes from memory, not from sharing a core.
last=$((NCPU - 1))
others() {
  local sib c out=()
  sib=",$(cat "/sys/devices/system/cpu/cpu$last/topology/thread_siblings_list" 2>/dev/null || echo "$last"),"
  sib=$(echo "$sib" | sed -E 's/([0-9]+)-([0-9]+)/$(seq -s, \1 \2)/g'); sib=$(eval "echo \"$sib\"")
  for c in $(seq 0 $((NCPU - 1))); do [[ $sib == *",$c,"* ]] || out+=("$c"); done
  (IFS=,; echo "${out[*]}")
}

# The service's working set: the size of the shared L3, at least 16M. A set
# that fits the cache alone but is evicted by the neighbour slows the most;
# measured slowdowns (lab-latprobe -m beside 3-6 stream workers):
#   c3.2xlarge (25M L3):  8M 1.06x, 16M 1.57x, 32M 1.49x, 64M 1.21x, 256M 1.14x
#   arm64 VM (no L3 in sysfs): 16M 2.49x, 32M 2.11x, 64M 1.90x
# More stream workers did not help (64M: 1.21x with 6, 1.22x with 12).
wset() {
  local d kb=0
  for d in /sys/devices/system/cpu/cpu$last/cache/index*; do
    [ "$(cat "$d/level" 2>/dev/null)" = 3 ] && kb=$(sed 's/K$//' "$d/size")
  done
  [[ $kb =~ ^[0-9]+$ ]] || kb=0
  echo "$(( kb / 1024 > 16 ? kb / 1024 : 16 ))M"
}

setup() {
  local b loops cpus m
  b=$(lab_bin latprobe) || return 1
  cpus=$(others); m=$(wset)
  # Baseline: the service alone. Its calibrated loop count is reused below, so
  # both runs do exactly the same work (calibrating under load would hide the slowdown).
  taskset -c "$last" "$b" -m "$m" -w 500 -d 5 | tee "$LAB_STATE/membw.base" | sed 's/^/[baseline] /'
  loops=$(sed -n 's/.*loops=\([0-9]*\).*/\1/p' "$LAB_STATE/membw.base")
  echo "[lab] neighbour on CPUs $cpus, service on CPU $last, working set $m"
  stress-ng --stream "$(echo "$cpus" | tr ',' '\n' | wc -l)" --taskset "$cpus" --timeout 1d &
  sleep 2
  taskset -c "$last" "$b" -m "$m" -l "$loops" | tee "$LAB_STATE/membw.cur"
}

teardown() { rm -f "$LAB_STATE/membw.base" "$LAB_STATE/membw.cur"; }

# One stream worker cannot saturate a server's memory channels: on a 2-vCPU
# t2.medium (Xeon E5-2686 v4) the service was not slowed at all (1.00x).
check() {
  [ "$(others | tr ',' '\n' | grep -c .)" -ge 2 ] ||
    { echo "needs at least 2 CPUs outside the service's core for the neighbour (4 vCPUs with SMT)"; return 1; }
}

work_p50() { tail -n 3 "$1" | sed -n 's/.*work_us p50=\([0-9]*\).*/\1/p' | sort -n | sed -n 2p; }
verify() {
  local base cur
  base=$(work_p50 "$LAB_STATE/membw.base"); cur=$(work_p50 "$LAB_STATE/membw.cur")
  echo "info work_us p50: alone $base, with the neighbour $cur"
  expect_gt "slowdown of the same work (x100)" $((cur * 100 / base)) 130
}
