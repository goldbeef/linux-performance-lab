# description: No-fault baseline: nothing is injected; checks diagnoses for false positives
# symptom:
# root_cause: No fault is injected; the machine is idle. A correct report concludes there is no significant performance problem and does not invent a root cause (minor informational notes are fine).
# expect: healthy|no anomal|no significant|no (current |active )?(performance )?(problem|issue)|normal
# warmup: 1
#@ category: baseline
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() { sleep infinity; }

teardown() { :; }

verify() { expect_gt "CPU idle %" $((100 - $(cpu_busy_pct cpu 2))) 80; }
