# question: What do transparent huge pages change for random memory access and for page faults?
# The same buffer, mapped with MADV_HUGEPAGE or MADV_NOHUGEPAGE: a random
# pointer chase (one dependent load per cache line, so TLB reach matters) and
# the time to fault the whole buffer in.
. "${LAB_ROOT:?}/lib/exp.sh"
B=$LAB_BIN/exp-ptrchase
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
grep -q '\[never\]' /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null &&
  exp_skip "THP is disabled (enabled=never); set it to madvise to run this"
SIZES=${SIZES:-"64M 256M 1G"}

exp_init thp "size,pages,ns_per_access_median,ns_min,ns_max,first_touch_ms_median,huge_pct"
for size in $SIZES; do
  for mode in N H; do
    name=$([ $mode = H ] && echo huge || echo 4k)
    ns() { "$B" -s "$size" -$mode | kv ns; }
    touch() { "$B" -s "$size" -$mode -a 1000 | kv touch_ms; }
    r=$(measure "$REPEAT" ns)
    t=$(measure "$REPEAT" touch)
    h=$("$B" -s "$size" -$mode -a 1000 | kv huge_pct)
    echo "  $size $name -> ns $r, touch_ms $t, huge $h%" >&2
    if [ $mode = H ] && [ "${h%.*}" -lt 50 ]; then
      echo "  WARNING: only $h% of the buffer got huge pages, so the 'huge' row is not a huge-page measurement." >&2
      echo "  Check /sys/kernel/mm/transparent_hugepage/defrag (never = no compaction) and free 2 MiB blocks in /proc/buddyinfo." >&2
      h="$h (too few huge pages)"
    fi
    row "$size,$name,$r,${t%%,*},$h"
  done
done
exp_table
