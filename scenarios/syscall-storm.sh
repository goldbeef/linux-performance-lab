# description: Syscall storm: stress-ng get* workers call cheap system calls in a tight loop
# symptom: The machine feels sluggish and %sys is unusually high, but no process seems to do real work
# root_cause: stress-ng --get runs one worker per CPU that calls getpid/getppid/getrlimit/... system calls in a tight loop, so most CPU time is spent in kernel mode on syscall entry/exit (high %sys, millions of syscalls per second from one process). The report should name the syscall rate / %sys and stress-ng as the source.
# expect: syscall|system call|%sys|sys(tem)? (time|cpu)|kernel (mode|time)
# expect: stress-ng
# pid: stress-ng-get
# requires: stress-ng
# warmup: 5
#@ category: cpu
#@ observe: mpstat 1         # %sys dominates
#@ observe: syscount-bpfcc -P 5   # or: perf trace -s -p <pid>
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() { stress-ng --get "$NCPU" --timeout 1d; }

teardown() { :; }

verify() { expect_gt "system CPU % (all CPUs)" "$(cpu_sys_pct 3)" 40; }
