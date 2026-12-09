# question: How much slower is it when threads write neighbouring variables in one cache line?
# Each thread increments its own counter; only the distance between counters
# changes: 8 bytes (all in one line), 64 bytes (one line each), 128 bytes
# (two lines each, which also defeats adjacent-line prefetch).
. "${LAB_ROOT:?}/lib/exp.sh"
B=$LAB_BIN/lab-falseshare
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
SECS=${SECS:-2}

exp_init false-sharing "threads,pad_bytes,mops_median,mops_min,mops_max,vs_pad128"
threads="1"; t=2; while [ $t -le "$NCPU" ]; do threads="$threads $t"; t=$((t * 2)); done
[[ " $threads " == *" $NCPU "* ]] || threads="$threads $NCPU"
mops() { "$B" -t "$1" -p "$2" -d "$SECS" | kv mops; }
for t in $threads; do
  declare -A res=()
  for pad in 128 64 0; do
    res[$pad]=$(measure "$REPEAT" mops "$t" "$pad")
    echo "  threads=$t pad=$pad -> ${res[$pad]}" >&2
  done
  ref=${res[128]%%,*}
  for pad in 0 64 128; do
    m=${res[$pad]%%,*}
    row "$t,$pad,${res[$pad]},$(awk -v a="$m" -v b="$ref" 'BEGIN { printf "%.2fx", a / b }')"
  done
done
exp_table
