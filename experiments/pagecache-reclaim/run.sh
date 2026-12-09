# question: Once page cache fills memory, how much slower does getting new memory become?
# Inside a 512M memory cgroup, a program repeatedly maps 64M, touches every
# page and unmaps it. Baseline: nothing else in the cgroup. Loaded: a reader
# keeps a 1G file streaming through the same cgroup's page cache, so every
# allocation has to reclaim cache first (memcg direct reclaim).
. "${LAB_ROOT:?}/lib/exp.sh"
. "$LAB_ROOT/lib/scenario.sh"
B=$LAB_BIN/exp-alloclat
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
[ "$(id -u)" = 0 ] || exp_die "needs root (cgroup)"
command -v fio >/dev/null || exp_die "needs fio"
DIR=$LAB_TMP/exp-pagecache
cleanup() { cg_destroy expreclaim; rm -rf "$DIR"; }
trap cleanup EXIT

mkdir -p "$DIR"
fio --name=exp-fill --directory="$DIR" --rw=write --bs=1M --size=1G --direct=1 >/dev/null || exp_die "fio failed"
cg_create expreclaim || exp_die "cgroup v2 needed"
cg_set expreclaim memory.max 512M

exp_init pagecache-reclaim "condition,p50_ms_median,p50_min,p50_max,p99_ms_median,p99_min,p99_max,max_ms_median,pgscan_direct_per_run"
run_case() {
  local p50=() p99=() mx=() i out s0 s1
  s0=$(cg_stat expreclaim memory.stat pgscan_direct)
  for i in $(seq "$REPEAT"); do
    out=$(cg_exec expreclaim "$B" -s 64M -n 200)
    p50+=("$(kv p50_ms <<< "$out")"); p99+=("$(kv p99_ms <<< "$out")"); mx+=("$(kv max_ms <<< "$out")")
  done
  s1=$(cg_stat expreclaim memory.stat pgscan_direct)
  echo "  $1 -> p50 $(stats "${p50[@]}") p99 $(stats "${p99[@]}")" >&2
  row "$1,$(stats "${p50[@]}"),$(stats "${p99[@]}"),$(stats "${mx[@]}" | cut -d, -f1),$(( (s1 - s0) / REPEAT ))"
}
run_case "idle cgroup"
( echo "$BASHPID" > "$(cg_path expreclaim)/cgroup.procs"; while :; do cat "$DIR"/* > /dev/null; done ) &
reader=$!
sleep 5
run_case "page cache full (reader running)"
kill "$reader" 2>/dev/null
exp_table
