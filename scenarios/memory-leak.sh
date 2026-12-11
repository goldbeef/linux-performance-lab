# description: Memory leak: a service leaks a 64 KiB request buffer per request, up to 20 MB/s
# symptom: This service's memory (PID {pid}) keeps growing over time and never comes down
# root_cause: lab-memleak allocates a 64 KiB buffer per request in handle_request() and never frees it, so its RSS grows linearly (20 MB/s, slower on small hosts so that the 50%-of-RAM cap takes at least 6 minutes to reach; heap, anonymous memory). The report should identify a memory leak in that process (steadily growing RSS / heap), ideally the allocation site handle_request.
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

# Leak rate: 20 MB/s, but slow enough that the cap (half of RAM) is reached
# after 6 minutes or more, so RSS is still growing during a diagnosis and a
# 300s lab run (4 GB of RAM: 5 MB/s).
rate_mb() { awk '/^MemTotal:/ { r = int($2 / 2 / 1024 / 360); print (r > 20 ? 20 : (r < 2 ? 2 : r)) }' /proc/meminfo; }

setup() { local b; b=$(lab_bin memleak) || return 1; exec "$b" -r "$(rate_mb)"; }

teardown() { :; }

rss_kb() { awk '/^VmRSS:/ { print $2 }' "/proc/$(pgrep -n -f lab-memleak)/status" 2>/dev/null; }
# Half of what 5s at the leak rate should add.
verify() { expect_gt "RSS growth in 5s (MB)" $(($(delta 5 rss_kb) / 1024)) $(($(rate_mb) * 5 / 2)); }
