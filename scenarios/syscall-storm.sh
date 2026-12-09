# description: Syscall storm: stress-ng null workers make cheap syscalls on /dev/null in a tight loop
# symptom: The machine feels sluggish and %sys is unusually high, but no process seems to do real work
# root_cause: stress-ng --null runs one worker per CPU that loops over cheap syscalls on /dev/null: write, lseek, fcntl, ioctl, mmap/msync/munmap, and fallocate and fdatasync, which fail at once (/dev/null does not support them; stress-ng 0.13 makes about 14 calls per loop, write is only ~7% of them). None does real work and none reaches the disk, so most CPU time is spent in kernel mode on syscall entry/exit (high %sys, a very high syscall rate from stress-ng).
# root_cause: The report should name the syscall rate / %sys and stress-ng as the source. Naming this mix of syscalls is correct; claiming disk I/O or fsync load is not (the fdatasync calls fail without touching the disk).
# expect: syscall|system call|%sys|sys(tem)? (time|cpu)|kernel (mode|time)
# expect: stress-ng
# pid: stress-ng-null
# requires: stress-ng
# warmup: 5
#@ category: cpu
#@ observe: mpstat 1         # %sys dominates
#@ observe: syscount-bpfcc -P 5   # or: perf trace -s -p <pid>
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

# Not --get: since stress-ng 0.17 its get* mix includes blocking calls (iowait,
# idle CPU), so it no longer keeps the CPUs busy in the kernel.
setup() { stress-ng --null "$NCPU" --timeout 1d; }

teardown() { :; }

verify() { expect_gt "system CPU % (all CPUs)" "$(cpu_sys_pct 3)" 40; }
