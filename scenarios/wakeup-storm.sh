# description: Wakeup storm: stress-ng arms high-resolution timers that fire constantly
# symptom: The machine is not running anything heavy, but %sys and interrupts are high and latency-sensitive tasks jitter
# root_cause: stress-ng --hrtimers runs 2x nproc workers that arm high-resolution timers with tiny expiry times, so CPUs take a flood of timer interrupts and wakeups (local timer interrupts, context switches) instead of staying idle. The report should name the timer/wakeup rate (hrtimer, interrupts, wakeups) and stress-ng as the source.
# expect: hrtimer|timer|wakeup|wake-up|interrupt
# expect: stress-ng
# pid: stress-ng-hrtimers
# requires: stress-ng
# warmup: 5
#@ category: cpu
#@ observe: vmstat 1          # in, cs columns
#@ observe: watch -d -n1 'grep -i -E "loc|timer" /proc/interrupts'
#@ observe: perf top          # or: wakeuptime-bpfcc
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  victim_sched &
  stress-ng --hrtimers $((NCPU * 2)) --timeout 1d
}

teardown() { :; }

# The timers expire in hard-IRQ context, so the HRTIMER softirq count stays
# flat; the interrupt and context-switch rates are the signal.
verify() {
  echo "info context switches/s = $(rate 2 proc_stat ctxt)"
  expect_gt "interrupts/s" "$(rate 3 proc_stat intr)" 20000
}
