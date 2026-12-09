# question: What does one system call really cost, and how much does the vDSO save?
# Cheap calls only, so the number is the user/kernel transition itself.
# clock_gettime is measured twice: through the vDSO (no kernel entry) and
# forced through syscall(). The clocksource and CPU mitigations matter, so
# both are recorded.
. "${LAB_ROOT:?}/lib/exp.sh"
B=$LAB_BIN/exp-syscall
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
CS=/sys/devices/system/clocksource/clocksource0

exp_init syscall-vdso "op,ns_median,ns_min,ns_max"
echo "  clocksource: $(cat $CS/current_clocksource 2>/dev/null) (available: $(cat $CS/available_clocksource 2>/dev/null))"
echo "  mitigations: $(grep -o 'mitigations=[^ ]*' /proc/cmdline || echo default)"
sed -i "1a # clocksource: $(cat $CS/current_clocksource 2>/dev/null)" "$RESULTS"
mapfile -t names < <("$B" | tail -n +2 | cut -d, -f1)
for op in "${names[@]}"; do
  ns() { "$B" -o "$op" | tail -1 | cut -d, -f2; }
  r=$(measure "$REPEAT" ns)
  echo "  $op -> $r" >&2
  row "$op,$r"
done
if command -v perf >/dev/null && perf bench syscall basic >/dev/null 2>&1; then
  echo "  perf bench syscall basic: $(perf bench syscall basic 2>&1 | grep -E 'usecs/op' | xargs)"
fi
exp_table
