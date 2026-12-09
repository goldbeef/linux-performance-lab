# description: Context-switch storm: stress-ng switch workers ping-pong over pipes
# symptom: Throughput of the box dropped, %sys is high and the system feels sluggish, but no single task is doing heavy computation
# root_cause: stress-ng --switch runs pairs of processes that wake each other through a pipe as fast as possible, producing hundreds of thousands of voluntary context switches per second; CPU time goes to the scheduler and wakeup path instead of useful work. The report should name the context switch rate (cs/s, voluntary switches) and stress-ng as the source.
# expect: context.switch|cswch|cs/s|ctxt|voluntary
# expect: stress-ng
# pid: stress-ng-switch
# requires: stress-ng
# warmup: 5
#@ category: cpu
#@ observe: vmstat 1          # cs column
#@ observe: pidstat -w 1      # cswch/s per task
#@ observe: perf bench sched pipe   # what one pipe ping-pong costs here
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() { stress-ng --switch "$NCPU" --timeout 1d; }

teardown() { :; }

verify() { expect_gt "context switches/s" "$(rate 3 proc_stat ctxt)" 100000; }
