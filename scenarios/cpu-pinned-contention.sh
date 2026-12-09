# description: Pinned contention: 8 CPU hogs and the service all pinned to CPU0 while other CPUs idle
# symptom: The service's latency is high, yet overall CPU utilisation of the host is low
# root_cause: stress-ng runs 8 CPU-bound workers pinned with CPU affinity (--taskset 0) to CPU0, and the latency-sensitive task (cyclictest) is pinned to CPU0 as well. CPU0 is saturated with a long run queue while the other CPUs are almost idle, so the host-wide average hides the problem. The report should identify that the load is concentrated on CPU0 because of CPU affinity / pinning (taskset, cpuset) and name stress-ng.
# expect: CPU ?0|cpu0|single (cpu|core)|one (cpu|core)
# expect: affinity|taskset|pinn|cpuset|cpus_allowed
# pid: stress-ng-cpu
# requires: stress-ng cyclictest
# warmup: 5
#@ category: cpu
#@ observe: mpstat -P ALL 1   # CPU0 100%, the rest idle
#@ observe: taskset -cp <pid>
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  victim_sched -a 0 &
  stress-ng --cpu 8 --taskset 0 --timeout 1d
}

teardown() { :; }

verify() {
  local c0 all others
  c0=$(cpu_busy_pct cpu0 2)
  all=$(cpu_busy_pct cpu 2)
  others=$(( (all * NCPU - c0) / (NCPU - 1) ))
  expect_gt "CPU0 busy %" "$c0" 90 && expect_gt "other CPUs idle %" $((100 - others)) 60
}
