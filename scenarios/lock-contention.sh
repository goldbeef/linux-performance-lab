# description: Lock contention: 16 threads share one mutex and sleep while holding it
# symptom: This service (PID {pid}) has very high request latency and low throughput, but its CPU usage is low
# root_cause: lab-lockconvoy runs 16 worker threads that take one pthread mutex and then sleep 5ms (a blocking call) while holding it, so requests are serialised at ~200/s and the other threads queue on the lock (blocked in futex wait, lock wait ~75ms) while the CPU is idle. The report should identify lock contention (threads blocked on a futex/mutex) in that process; naming the sleep-while-holding-the-lock (update_shared_cache) is best.
# expect: lock|futex|mutex
# tools: offcpu_profile|syscall_count|process_info
# pid: lab-lockconvoy
# warmup: 4
#@ category: cpu
#@ tags: app-bug
#@ observe: offcputime-bpfcc -p <pid> 5      # time blocked in futex_wait
#@ observe: cat /proc/<pid>/task/*/wchan; echo
#@ observe: perf trace -s -p <pid> -- sleep 3   # futex calls dominate
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() { local b; b=$(lab_bin lockconvoy) || return 1; exec "$b" -t 16 -H 5000; }

teardown() { :; }

verify() {
  local pid n=0 t total=0 a b
  pid=$(pgrep -n -f lab-lockconvoy) || { echo "FAIL lab-lockconvoy is not running"; return 1; }
  for t in /proc/$pid/task/*; do
    total=$((total + 1))
    grep -q futex "$t/wchan" 2>/dev/null && n=$((n + 1))
  done
  a=$(awk '{ print $14 + $15 }' /proc/$pid/stat); sleep 2; b=$(awk '{ print $14 + $15 }' /proc/$pid/stat)
  expect_gt "threads waiting in futex (of $total)" "$n" $((total / 2)) &&
    expect_gt "process CPU idle % of one CPU" $((100 - (b - a) / 2)) 50
}
