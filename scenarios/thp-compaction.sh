# description: THP compaction stalls: huge page faults with defrag=always while page cache fills memory
# symptom: This service (PID {pid}) has sporadic latency spikes when it allocates memory; average latency looks fine
# root_cause: Transparent huge pages defrag is set to "always" and the service maps memory with MADV_HUGEPAGE (lab-thpalloc), while free memory is used up by page cache from a large file. Every 2 MiB fault that finds no free huge page stalls in direct reclaim and memory compaction (compact_stall growing in /proc/vmstat, thp_fault_fallback), so page fault latency spikes 5-10x. The report should name THP direct compaction (defrag setting) as the cause.
# expect: compact|THP|transparent huge|hugepage|huge page
# expect: defrag|direct (compaction|reclaim)|compact_stall
# pid: lab-thpalloc
# requires: fio
# warmup: 8
#@ category: memory
#@ observe: grep -E 'compact_stall|thp_fault' /proc/vmstat   # run twice
#@ observe: cat /sys/kernel/mm/transparent_hugepage/defrag
#@ observe: perf record -g -p <pid> -- sleep 5   # stacks in __alloc_pages_direct_compact
#@ changes: set /sys/kernel/mm/transparent_hugepage/defrag to always (and enabled to madvise if it is never); write a scratch file of ~55% of RAM under /var/tmp/linux-perf-lab/data
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/thp-compaction
THP=/sys/kernel/mm/transparent_hugepage

check() {
  [ -d "$THP" ] || { echo "kernel without transparent huge pages"; return 1; }
  local need free_mb
  need=$(awk '/^MemTotal:/ { print int($2 * 0.55 / 1024) }' /proc/meminfo)
  free_mb=$(df -Pm "$LAB_TMP" | awk 'NR == 2 { print $4 }')
  [ "$free_mb" -gt $((need + 1024)) ] || { echo "needs $((need + 1024)) MB free disk under $LAB_TMP"; return 1; }
}

setup() {
  local mb b
  b=$(lab_bin thpalloc) || return 1
  mb=$(awk '/^MemTotal:/ { print int($2 * 0.55 / 1024) }' /proc/meminfo)
  mkdir -p "$DIR"
  fio --name=lab-thpfill --directory="$DIR" --rw=write --bs=1M --size="${mb}M" >/dev/null || return 1
  grep -q '\[never\]' "$THP/enabled" && set_choice "$THP/enabled" madvise
  set_choice "$THP/defrag" always
  # Keep the page cache full of this file.
  while :; do cat "$DIR"/* > /dev/null; sleep 5; done &
  sleep 3
  exec "$b" -s 1G
}

teardown() { restore_choice "$THP/defrag"; restore_choice "$THP/enabled"; rm -rf "$DIR"; }

verify() { expect_gt "compact_stall growth in 3s" "$(delta 3 vmstat_get compact_stall)" 20; }
