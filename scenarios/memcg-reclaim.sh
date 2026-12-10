# description: cgroup memory reclaim: memory.high=150M while the workload wants 400M
# symptom: This service (PID {pid}) stalls now and then, although the host seems to have plenty of free memory
# root_cause: The process runs in cgroup /sys/fs/cgroup/lab-memcg with memory.high=150M but keeps ~400MB touched (stress-ng --vm), and there is no swap, so the kernel keeps reclaiming in that cgroup and throttles the process at memory.high (memory.events "high" growing, cgroup memory.pressure rising) although the host has free memory. The report should name the cgroup memory limit (memory.high) and reclaim/throttling as the cause.
# expect: memory.high|MemoryHigh|memory limit|memcg|cgroup memory
# expect: reclaim|PSI|pressure|throttl
# pid: stress-ng-vm
# requires: stress-ng
# warmup: 6
#@ category: memory
#@ tags: cgroup
#@ observe: cat /sys/fs/cgroup/lab-memcg/memory.events    # high keeps growing
#@ observe: cat /sys/fs/cgroup/lab-memcg/memory.pressure
#@ observe: free -m          # the host is fine
#@ changes: create cgroup /sys/fs/cgroup/lab-memcg with memory.high 150M
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  cg_create memcg || return 1
  cg_set memcg memory.high 150M
  cg_exec memcg stress-ng --vm 1 --vm-bytes 400M --vm-keep --timeout 1d
}

teardown() { cg_destroy memcg; }

verify() {
  expect_gt "memory.events high growth in 3s" "$(delta 3 cg_stat memcg memory.events high)" 10 &&
    expect_gt "host MemAvailable MB" $(($(mem_avail_pct_kb 100) / 1024)) 500
}
