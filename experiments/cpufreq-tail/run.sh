# question: How much does the CPU frequency governor change tail latency?
# The same latency probe (wake up every 1ms, do 200us of work) under each
# available governor; work_us shows the CPU speed, total_us what a request sees.
. "${LAB_ROOT:?}/lib/exp.sh"
B=$LAB_BIN/lab-latprobe
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
G=/sys/devices/system/cpu/cpu0/cpufreq
[ -w "$G/scaling_governor" ] || exp_skip "cpufreq is absent or read-only here (usual in VMs); run on bare metal as root"
SECS=${SECS:-10}
orig=$(cat $G/scaling_governor)
set_all() { local f; for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo "$1" > "$f"; done; }
trap 'set_all "$orig"' EXIT

exp_init cpufreq-tail "governor,work_us_p50,work_us_p99,total_us_p99,total_us_max"
# Calibrate the work once, at full speed, and reuse the loop count: calibrating
# under each governor would make every governor's work take 200us by construction.
grep -qw performance $G/scaling_available_governors && { set_all performance; sleep 2; }
LOOPS=$(taskset -c 1 "$B" -i 1000 -w 200 -d 1 | sed -n 's/.*loops=\([0-9]*\).*/\1/p')
echo "  work: $LOOPS loops (200us at full speed)"
for gov in $(cat $G/scaling_available_governors); do
  case $gov in performance|powersave|schedutil|ondemand) ;; *) continue ;; esac
  set_all "$gov"; sleep 2
  probe_log=$(taskset -c 1 "$B" -i 1000 -l "$LOOPS" -d "$SECS" | tail -n +2)
  w50=$(sed -n 's/.*work_us p50=\([0-9]*\).*/\1/p' <<< "$probe_log" | sort -n | awk '{ v[NR] = $1 } END { print v[int((NR + 1) / 2)] }')
  w99=$(sed -n 's/.*work_us p50=[0-9]* *p99=\([0-9]*\).*/\1/p' <<< "$probe_log" | sort -n | awk '{ v[NR] = $1 } END { print v[int((NR + 1) / 2)] }')
  t99=$(sed -n 's/.*total_us p99=\([0-9]*\).*/\1/p' <<< "$probe_log" | sort -n | awk '{ v[NR] = $1 } END { print v[int((NR + 1) / 2)] }')
  tmax=$(sed -n 's/.*total_us p99=[0-9]* *max=\([0-9]*\).*/\1/p' <<< "$probe_log" | sort -n | tail -1)
  echo "  $gov -> work p50 $w50 us, p99 $w99 us, total p99 $t99 us" >&2
  row "$gov,$w50,$w99,$t99,$tmax"
done
exp_table
