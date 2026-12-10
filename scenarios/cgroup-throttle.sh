# description: cgroup CPU throttling: cpu.max 20ms per 100ms, the workload wants 2 CPUs
# symptom: This service (PID {pid}) responds slowly, but the host's CPU is not busy overall
# root_cause: The process runs in cgroup /sys/fs/cgroup/lab-throttle with cpu.max "20000 100000" (0.2 CPU) while it wants 2 CPUs, so it is throttled every period (nr_throttled and throttled_usec growing in cpu.stat) although the host is mostly idle. The report should name cgroup CPU throttling / the cpu.max quota.
# expect: throttl|CPUQuota|cpu.max|quota
# pid: stress-ng-cpu
# requires: stress-ng
# warmup: 5
#@ category: cpu
#@ tags: cgroup
#@ observe: cat /sys/fs/cgroup/lab-throttle/cpu.stat   # nr_throttled grows
#@ observe: mpstat 1         # host mostly idle
#@ changes: create cgroup /sys/fs/cgroup/lab-throttle with cpu.max 20000 100000
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  cg_create throttle || return 1
  cg_set throttle cpu.max "20000 100000"
  # The victim shares the throttled cgroup: its latency jumps to ~80ms.
  ( echo "$BASHPID" > "$(cg_path throttle)/cgroup.procs"; victim_sched ) &
  cg_exec throttle stress-ng --cpu 2 --timeout 1d
}

teardown() { cg_destroy throttle; }

verify() {
  expect_gt "nr_throttled growth in 3s" "$(delta 3 cg_stat throttle cpu.stat nr_throttled)" 10 &&
    expect_gt "host CPU idle %" $((100 - $(cpu_busy_pct cpu 2))) 50
}
