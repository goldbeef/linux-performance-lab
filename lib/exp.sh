# Shared helpers for experiments/*/run.sh.
#
# Every experiment writes one CSV per run to
#   experiments/<name>/results/<host>-<timestamp>.csv
# whose "#" header lines record the environment, and prints a Markdown table.
# REPEAT (default 5) sets how many times each data point is measured; the
# table reports median, min and max.

: "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}"
LAB_BIN=$LAB_ROOT/bin
REPEAT=${REPEAT:-5}
NCPU=$(nproc)

exp_die() { echo "experiment: $*" >&2; exit 1; }
exp_skip() { echo "skip: $*"; exit 0; }

cpu_model() {
  local m; m=$(lscpu 2>/dev/null | sed -n 's/^Model name: *//p' | head -1)
  [ -n "$m" ] && [ "$m" != "-" ] || m="$(lscpu 2>/dev/null | sed -n 's/^Vendor ID: *//p' | head -1) $(sed -n 's/^CPU part[[:space:]]*: //p' /proc/cpuinfo | head -1 | grep -v '^0x000$')"
  echo "$m"
}

# exp_init NAME "col1,col2,...": start the results file and print the environment.
exp_init() {
  local dir=$LAB_ROOT/experiments/$1/results
  mkdir -p "$dir"
  RESULTS=$dir/$(hostname)-$(date +%Y%m%d-%H%M%S).csv
  {
    echo "# experiment: $1"
    echo "# date: $(date -Is)"
    echo "# kernel: $(uname -r) $(uname -m)"
    echo "# cpu: $(cpu_model) x $NCPU"
    echo "# virtualization: $(systemd-detect-virt 2>/dev/null || true)"
    echo "# memory: $(awk '/^MemTotal:/ { printf "%.1f GiB", $2 / 1048576 }' /proc/meminfo)"
    echo "# thp: $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || echo n/a)"
    echo "# governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo n/a)"
    echo "# repeat: $REPEAT"
    echo "$2"
  } > "$RESULTS"
  sed -n 's/^# //p' "$RESULTS" | sed 's/^/  /'
  echo
}

row() { echo "$*" >> "$RESULTS"; }

# stats V1 V2 ...: "median,min,max" (numeric, keeps one decimal).
stats() {
  printf '%s\n' "$@" | sort -g | awk '{ v[NR] = $1 } END {
    m = NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2
    printf "%.1f,%.1f,%.1f\n", m, v[1], v[NR] }'
}

# measure N CMD...: run CMD N times; CMD prints one number; print "median,min,max".
measure() {
  local n=$1 i out=(); shift
  for i in $(seq "$n"); do out+=("$("$@")"); done
  stats "${out[@]}"
}

# exp_table: print the results CSV as a Markdown table.
exp_table() {
  echo
  grep -v '^#' "$RESULTS" | awk -F, 'NR == 1 { h = "|"; s = "|"; for (i = 1; i <= NF; i++) { h = h " " $i " |"; s = s " --- |" } print h; print s; next }
    { r = "|"; for (i = 1; i <= NF; i++) r = r " " $i " |"; print r }'
  echo
  echo "results: $RESULTS"
  [ -z "${SUDO_UID:-}" ] || chown -R "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$(dirname "$RESULTS")"
}

# iperf3_retry ARGS...: iperf3 client into $OUT (stderr in $OUT.err). The
# server takes one test at a time and may still be closing the previous one
# ("the server is busy"), so try up to 3 times, 1 s apart.
iperf3_retry() {
  local i
  for i in 1 2 3; do
    iperf3 "$@" > "$OUT" 2> "$OUT.err" && return 0
    sleep 1
  done
  return 1
}

# kv KEY: read "a=1 b=2" lines on stdin, print the value of KEY.
kv() { tr ' ' '\n' | sed -n "s/^$1=//p"; }
