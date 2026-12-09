# description: CPU saturation: twice as many stress-ng CPU workers as CPUs
# symptom: API service P99 went from 20ms to 500ms and the host load is very high
# root_cause: stress-ng runs 2x nproc CPU-bound workers; the CPU is saturated and the run queue stays above the core count, so every task waits for a CPU (runqlat long tail). The report should name CPU saturation and stress-ng as the consumer.
# expect: saturat|CPU-bound|run ?queue|runqlat|100% (busy|utili[sz])
# expect: stress-ng
# pid: stress-ng-cpu
# requires: stress-ng
# warmup: 5
#@ category: cpu
#@ observe: vmstat 1        # r column above the CPU count, id near 0
#@ observe: runqlat-bpfcc 5 1
#@ observe: perf sched latency  # after: perf sched record -- sleep 5
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  victim_sched &
  stress-ng --cpu $((NCPU * 2)) --timeout 1d
}

teardown() { :; }

verify() {
  local r=0 i
  for i in 1 2 3 4 5; do r=$((r + $(proc_stat procs_running))); sleep 0.4; done
  expect_gt "runnable tasks (mean of 5 samples)" $((r / 5)) "$NCPU" &&
    expect_gt "CPU busy %" "$(cpu_busy_pct cpu 2)" 90
}
