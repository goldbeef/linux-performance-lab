# description: False sharing: threads update their own counters, but all counters sit in one cache line
# symptom: This program (PID {pid}) uses every CPU at 100% but its throughput is several times lower than expected, and adding threads makes it slower
# root_cause: lab-falseshare runs one thread per CPU; each thread increments its own counter, but the counters are packed next to each other in a single cache line. Every write invalidates the line in the other cores' caches (cache line bouncing, HITM), so the threads serialise on cache coherence traffic. Padding each counter to its own cache line (64-128 bytes) restores throughput (measured at setup time, see the log). The report should identify false sharing / cache line contention.
# expect: false sharing|cache.line|cacheline|HITM|coheren
# pid: lab-falseshare
# warmup: 6
#@ category: cpu
#@ observe: perf c2c record -p <pid> -- sleep 5 && perf c2c report --stdio   # HITM on one cache line
#@ observe: perf stat -p <pid> -- sleep 5       # low IPC
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  local b; b=$(lab_bin falseshare) || return 1
  # Same program, same threads, only the layout differs.
  { "$b" -t "$NCPU" -p 0 -d 2; "$b" -t "$NCPU" -p 128 -d 2; } | tee "$LAB_STATE/falseshare.calib" | sed 's/^/[calibration] /'
  exec "$b" -t "$NCPU" -p 0
}

teardown() { rm -f "$LAB_STATE/falseshare.calib"; }

verify() {
  local packed padded
  packed=$(sed -n 's/.*pad=0 mops=//p' "$LAB_STATE/falseshare.calib")
  padded=$(sed -n 's/.*pad=128 mops=//p' "$LAB_STATE/falseshare.calib")
  echo "info calibration: packed ${packed} Mops/s, padded ${padded} Mops/s"
  expect_gt "padded/packed throughput ratio" "$(awk -v a="$padded" -v b="$packed" 'BEGIN { printf "%.1f", a / b }')" 2 &&
    expect_gt "CPU busy %" "$(cpu_busy_pct cpu 2)" 90
}
