# description: Memory leak: a service leaks a 64 KiB request buffer per request, ~20 MB/s
# symptom: This service's memory (PID {pid}) keeps growing over time and never comes down
# root_cause: lab-memleak allocates a 64 KiB buffer per request in handle_request() and never frees it, so its RSS grows linearly at ~20 MB/s (heap, anonymous memory) until a 50%-of-RAM cap. The report should identify a memory leak in that process (steadily growing RSS / heap), ideally the allocation site handle_request.
# expect: leak|grow
# expect: lab-memleak|{pid}
# pid: lab-memleak
# warmup: 5
#@ category: memory
#@ tags: app-bug
#@ observe: pidstat -r -p <pid> 1          # RSS climbs every second
#@ observe: memleak-bpfcc -p <pid> 10      # outstanding allocations by stack
#@ observe: grep -E 'Rss|Anon' /proc/<pid>/smaps_rollup
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() { local b; b=$(lab_bin memleak) || return 1; exec "$b" -r 20; }

teardown() { :; }

rss_kb() { awk '/^VmRSS:/ { print $2 }' "/proc/$(pgrep -n -f lab-memleak)/status" 2>/dev/null; }
verify() { expect_gt "RSS growth in 5s (MB)" $(($(delta 5 rss_kb) / 1024)) 50; }
