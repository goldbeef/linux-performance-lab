# description: Fork/exec storm: stress-ng exec workers spawn short-lived processes non-stop
# symptom: The system is slow and %sys is high, but top shows no long-running process using much CPU
# root_cause: stress-ng --exec runs one worker per CPU that forks and execs short-lived child processes in a tight loop (hundreds to thousands of new processes per second). The cost is process creation (fork, exec, page table setup, exit), which shows as %sys while each process lives too briefly to appear in top. The report should name the process creation rate (fork/exec, short-lived processes) and stress-ng as the source.
# expect: fork|exec|short-lived|process creation|new process|spawn
# expect: stress-ng
# pid: stress-ng-exec
# requires: stress-ng setpriv
# warmup: 5
#@ category: cpu
#@ observe: execsnoop-bpfcc   # a flood of exec() calls
#@ observe: sar -w 1          # proc/s
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

# stress-ng refuses to run the exec stressor as root, so drop to nobody.
setup() { cd /tmp && exec setpriv --reuid=nobody --regid=nogroup --clear-groups stress-ng --exec "$NCPU" --timeout 1d; }

teardown() { :; }

# Each exec loads stress-ng itself, so the rate depends heavily on the CPU:
# about 2.6 k/s per CPU on the arm64 VM, 270-430 per CPU on EC2 x86. An idle
# host starts a few per second, so 150 per CPU is still a storm.
verify() { expect_gt "new processes/s (150 per CPU)" "$(rate 3 proc_stat processes)" $((NCPU * 150)); }
