# question: How do glibc malloc (ptmalloc), tcmalloc and jemalloc compare in throughput, CPU and memory?
# One benchmark binary, run unchanged under each allocator via LD_PRELOAD:
#   local   each thread frees and allocates in its own 1024 live blocks
#   remote  thread pairs, one allocates and the other frees
#   frag    fill MEM, free 9 of 10 blocks, refill with larger blocks, free all;
#           RSS after each phase is the memory the allocator keeps
# tcmalloc and jemalloc come from the distribution (apt install
# libtcmalloc-minimal4 libjemalloc2); a missing one is skipped.
# SECS (default 2) per local/remote point, MEM (default 256M) for frag.
. "${LAB_ROOT:?}/lib/exp.sh"
B=$LAB_BIN/exp-allocbench
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
SECS=${SECS:-2}
MEM=${MEM:-256M}

find_lib() { ldconfig -p 2>/dev/null | awk -v n="$1" '$1 == n { print $NF; exit }'; }
pkg_ver() { dpkg-query -W -f '${Version}' "$1" 2>/dev/null || rpm -q --qf '%{VERSION}' "$1" 2>/dev/null; }
declare -A LIB=([ptmalloc]="")
allocs=ptmalloc
tc=$(find_lib libtcmalloc_minimal.so.4); [ -n "$tc" ] || tc=$(find_lib libtcmalloc.so.4)
je=$(find_lib libjemalloc.so.2)
if [ -n "$tc" ]; then LIB[tcmalloc]=$tc; allocs+=" tcmalloc"; else echo "  tcmalloc not found: apt install libtcmalloc-minimal4 (dnf: gperftools-libs)"; fi
if [ -n "$je" ]; then LIB[jemalloc]=$je; allocs+=" jemalloc"; else echo "  jemalloc not found: apt install libjemalloc2 (dnf: jemalloc)"; fi

exp_init malloc "workload,threads,allocator,mops_median,mops_min,mops_max,vs_ptmalloc,cpu_ns_per_op,sys_pct,minflt,rss_peak_mb,rss_full_mb,rss_holes_mb,rss_refill_mb,live_mb,rss_empty_mb"
glibc=$(ldd --version 2>/dev/null | head -1 | grep -o '[0-9.]*$')
tcv=$(pkg_ver libtcmalloc-minimal4 || true); jev=$(pkg_ver libjemalloc2 || true)
sed -i "1a # allocators: ptmalloc (glibc $glibc)${tc:+, tcmalloc $tc ${tcv}}${je:+, jemalloc $je ${jev}}" "$RESULTS"
sed -i "2a # secs: $SECS, frag memory: $MEM" "$RESULTS"
echo "  allocators: $allocs (glibc $glibc${tcv:+, tcmalloc $tcv}${jev:+, jemalloc $jev})"

# run ALLOC ARGS...: one run; checks that ALLOC really provides malloc.
run() {
  local a=$1 out want; shift
  out=$(LD_PRELOAD=${LIB[$a]} "$B" "$@") || exp_die "$a $*: benchmark failed"
  case $a in ptmalloc) want=libc.so ;; tcmalloc) want=libtcmalloc ;; jemalloc) want=libjemalloc ;; esac
  [[ $(kv allocator <<< "$out") == *"$want"* ]] || exp_die "$a: malloc comes from $(kv allocator <<< "$out"), not $want"
  echo "$out"
}

# point WORKLOAD THREADS ALLOC: REPEAT runs; the throughput as median,min,max
# and the other fields from the run with the median throughput.
declare -A MED
point() {
  local w=$1 t=$2 a=$3 i lines=() m med f cols=()
  for i in $(seq "$REPEAT"); do lines+=("$(run "$a" -w "$w" -t "$t" -d "$SECS" -m "$MEM")"); done
  m=$(stats $(for l in "${lines[@]}"; do kv mops <<< "$l"; done))
  med=$(for l in "${lines[@]}"; do printf '%s\t%s\n' "$(kv mops <<< "$l")" "$l"; done | sort -g |
    sed -n "$(( (${#lines[@]} + 1) / 2 ))p" | cut -f2-)
  MED[$a]=${m%%,*}
  for f in cpu_ns_per_op sys_pct minflt rss_peak_mb rss_full_mb rss_holes_mb rss_refill_mb live_mb rss_empty_mb; do
    v=$(kv "$f" <<< "$med"); cols+=("${v:--}")
  done
  echo "  $w threads=$t $a -> mops $m, rss_peak ${cols[3]} MB$([ "$w" = frag ] && echo ", after freeing 90% ${cols[5]} MB, refilled ${cols[6]} MB (live ${cols[7]})")" >&2
  row "$w,$t,$a,$m,$(awk -v a="${m%%,*}" -v b="${MED[ptmalloc]}" 'BEGIN { printf "%.2fx", a / b }'),$(IFS=,; echo "${cols[*]}")"
}

threads="1"; t=2; while [ $t -le "$NCPU" ]; do threads="$threads $t"; t=$((t * 2)); done
[[ " $threads " == *" $NCPU "* ]] || threads="$threads $NCPU"
pairs=""; for t in $threads; do [ $((t % 2)) = 0 ] && pairs="$pairs $t"; done
[ -n "$pairs" ] || pairs=2

for t in $threads; do for a in $allocs; do point local "$t" "$a"; done; done
for t in $pairs; do for a in $allocs; do point remote "$t" "$a"; done; done
for a in $allocs; do point frag "$NCPU" "$a"; done
exp_table
