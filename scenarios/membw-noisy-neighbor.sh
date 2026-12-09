# description: Noisy neighbour: stress-ng stream saturates memory bandwidth next to a memory-bound service
# symptom: The service (PID {pid}) got slower although its own CPU and the code did not change; it is not waiting for CPU
# root_cause: stress-ng --stream runs on all CPUs but one and saturates memory bandwidth and the shared last-level cache. The service (lab-latprobe, memory-bound work, pinned to its own otherwise idle CPU) does the same work per request, but each request takes longer because its cache misses wait behind the neighbour's traffic: its "work" time rises while its wakeup latency does not. The report should name memory bandwidth / LLC contention from stress-ng (stream) as the cause.
# expect: memory bandwidth|bandwidth|LLC|last.level cache|cache (miss|contention)|noisy neighbo
# expect: stress-ng|stream
# pid: lab-latprobe
# requires: stress-ng taskset
# warmup: 12
#@ category: memory
#@ observe: perf stat -e cycles,instructions,cache-misses -p <pid> -- sleep 5   # IPC drops
#@ observe: the work_us column of lab-latprobe in the log vs its baseline line
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  local b last=$((NCPU - 1))
  b=$(lab_bin latprobe) || return 1
  # Baseline: the service alone.
  taskset -c "$last" "$b" -m 64M -w 500 -d 5 | tail -n 3 | tee "$LAB_STATE/membw.base" | sed 's/^/[baseline] /'
  taskset -c "$last" "$b" -m 64M -w 500 | tee "$LAB_STATE/membw.cur" &
  stress-ng --stream "$last" --taskset "0-$((last - 1))" --timeout 1d
}

teardown() { rm -f "$LAB_STATE/membw.base" "$LAB_STATE/membw.cur"; }

check() { [ "$NCPU" -ge 2 ] || { echo "needs at least 2 CPUs"; return 1; }; }

work_p50() { tail -n 3 "$1" | sed -n 's/.*work_us p50=\([0-9]*\).*/\1/p' | sort -n | sed -n 2p; }
verify() {
  local base cur
  base=$(work_p50 "$LAB_STATE/membw.base"); cur=$(work_p50 "$LAB_STATE/membw.cur")
  echo "info work_us p50: alone $base, with the neighbour $cur"
  expect_gt "slowdown of the same work (x100)" $((cur * 100 / base)) 130
}
