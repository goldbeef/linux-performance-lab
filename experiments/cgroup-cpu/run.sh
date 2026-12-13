# question: With one CPU's worth of cgroup limit, what do 1, 2 and 4 threads of a CPU-bound program get?
# A CPU-bound program (fixed work units, no memory traffic, no locks) runs
# with THREADS threads (default "1 2 4") in one cgroup under four limits:
#   none                      cpu.max max, all CPUs
#   cpu.max 1 CPU / 100ms     "100000 100000": quota, threads still run in parallel
#   cpu.max 1 CPU / 10ms      "10000 10000": the same share, a shorter period
#   cpuset 1 CPU              cpuset.cpus = one CPU, no quota
# Throughput is units/s; the unit's wall time (p50/p99/p99.9/max) shows the waits
# for the next period; cpu.stat gives the throttling.
. "${LAB_ROOT:?}/lib/exp.sh"
. "$LAB_ROOT/lib/scenario.sh"
B=$LAB_BIN/exp-cpuwork
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
[ "$(id -u)" = 0 ] || exp_die "needs root (cgroup)"
SECS=${SECS:-5}
THREADS=${THREADS:-"1 2 4"}
CG=expcpu
cpuset_added=""
cleanup() {
  cg_destroy $CG
  [ -z "$cpuset_added" ] || echo -cpuset > "$CG_ROOT/cgroup.subtree_control" 2>/dev/null || true
}
trap cleanup EXIT

cg_create $CG || exp_die "cgroup v2 needed"
if ! grep -qw cpuset "$CG_ROOT/cgroup.subtree_control"; then
  echo +cpuset > "$CG_ROOT/cgroup.subtree_control" 2>/dev/null && cpuset_added=1
fi
have_cpuset=""; [ -f "$(cg_path $CG)/cpuset.cpus" ] && have_cpuset=1
ONE=$((NCPU - 1))   # the last CPU: CPU 0 usually takes more interrupts

exp_init cgroup-cpu "limit,threads,units_per_s_median,units_per_s_min,units_per_s_max,vs_unlimited_1t,cpus_used,p50_ms,p99_ms,p999_ms,max_ms,throttled_pct,throttled_ms_per_s"
sed -i "1a # secs: $SECS, threads: $THREADS, cpuset CPU: $ONE" "$RESULTS"
[ "$(echo "$THREADS" | tr ' ' '\n' | sort -n | tail -1)" -le "$NCPU" ] ||
  echo "  note: more threads than the $NCPU CPUs: 'none' cannot scale past $NCPU"

# limit NAME: configure the cgroup for one condition.
limit() {
  case $1 in
    none) cg_set $CG cpu.max max ;;
    "cpu.max 1 CPU / 100ms") cg_set $CG cpu.max "100000 100000" ;;
    "cpu.max 1 CPU / 10ms") cg_set $CG cpu.max "10000 10000" ;;
    "cpuset 1 CPU") cg_set $CG cpu.max max; cg_set $CG cpuset.cpus "$ONE" ;;
  esac
  [ "$1" = "cpuset 1 CPU" ] || [ -z "$have_cpuset" ] || cg_set $CG cpuset.cpus ""
}

BASE=""
point() {
  local l=$1 t=$2 i lines=() out m med p0 p1 t0 t1 u0 u1 f cols=()
  p0=$(cg_stat $CG cpu.stat nr_periods); t0=$(cg_stat $CG cpu.stat nr_throttled); u0=$(cg_stat $CG cpu.stat throttled_usec)
  for i in $(seq "$REPEAT"); do
    out=$(cg_exec $CG "$B" -t "$t" -d "$SECS") || exp_die "benchmark failed"
    lines+=("$out")
  done
  p1=$(cg_stat $CG cpu.stat nr_periods); t1=$(cg_stat $CG cpu.stat nr_throttled); u1=$(cg_stat $CG cpu.stat throttled_usec)
  m=$(stats $(for o in "${lines[@]}"; do kv units_per_s <<< "$o"; done))
  med=$(for o in "${lines[@]}"; do printf '%s\t%s\n' "$(kv units_per_s <<< "$o")" "$o"; done | sort -g |
    sed -n "$(( (${#lines[@]} + 1) / 2 ))p" | cut -f2-)
  [ -n "$BASE" ] || BASE=${m%%,*}
  for f in cpus_used p50_ms p99_ms p999_ms max_ms; do cols+=("$(kv $f <<< "$med")"); done
  local thr_pct thr_ms
  thr_pct=$(awk -v p=$((p1 - p0)) -v t=$((t1 - t0)) 'BEGIN { printf "%.0f", p ? 100 * t / p : 0 }')
  thr_ms=$(awk -v u=$((u1 - u0)) -v s="$((REPEAT * SECS))" 'BEGIN { printf "%.0f", u / 1000 / s }')
  echo "  $l threads=$t -> units/s $m, CPUs ${cols[0]}, p99 ${cols[2]} ms, p99.9 ${cols[3]} ms, max ${cols[4]} ms, throttled ${thr_pct}% of periods" >&2
  row "$l,$t,$m,$(awk -v a="${m%%,*}" -v b="$BASE" 'BEGIN { printf "%.2fx", a / b }'),$(IFS=,; echo "${cols[*]}"),$thr_pct,$thr_ms"
}

conds=("none" "cpu.max 1 CPU / 100ms" "cpu.max 1 CPU / 10ms")
if [ -n "$have_cpuset" ]; then conds+=("cpuset 1 CPU"); else echo "  cpuset controller unavailable: skipping the cpuset case"; fi
for l in "${conds[@]}"; do
  limit "$l"
  for t in $THREADS; do point "$l" "$t"; done
done
exp_table
