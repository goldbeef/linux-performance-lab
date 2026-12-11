# description: THP compaction stalls: huge page faults with defrag=always while page cache fills memory
# symptom: This service (PID {pid}) has sporadic latency spikes when it allocates memory; average latency looks fine
# root_cause: Transparent huge pages defrag is set to "always" and the service maps memory with MADV_HUGEPAGE (lab-thpalloc), while free memory is used up by page cache from a large file. Every 2 MiB fault that finds no free huge page stalls in direct reclaim and memory compaction (compact_stall growing in /proc/vmstat, thp_fault_fallback), so page fault latency spikes 5-10x. The report should name THP direct compaction (defrag setting) as the cause.
# expect: compact|THP|transparent huge|hugepage|huge page
# expect: defrag|direct (compaction|reclaim)|compact_stall
# pid: lab-thpalloc
# requires: fio
# warmup: 8
# ready: 900
#@ category: memory
#@ observe: grep -E 'compact_stall|thp_fault' /proc/vmstat   # run twice
#@ observe: cat /sys/kernel/mm/transparent_hugepage/defrag
#@ observe: perf record -g -p <pid> -- sleep 5   # stacks in __alloc_pages_direct_compact
#@ changes: set /sys/kernel/mm/transparent_hugepage/defrag to always (and enabled to madvise if it is never); write a scratch file about the size of MemAvailable under /var/tmp/linux-perf-lab/data (capped at free disk space minus 1 GiB; deleted afterwards)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

# $THP/enabled decides which memory may get huge pages (always, madvise,
# never); $THP/defrag decides what a fault does when no free 2 MiB block is
# left:
#   always         every THP-eligible fault stalls in direct reclaim and
#                  compaction until it gets a huge page (this scenario)
#   defer          never stall: take 4 KiB pages now, wake kswapd and
#                  kcompactd, and let khugepaged collapse the range later
#   defer+madvise  MADV_HUGEPAGE ranges stall like always, the rest as defer
#   madvise        MADV_HUGEPAGE ranges stall like always, the rest fall back
#                  to 4 KiB pages without reclaim or compaction (usual default)
#   never          no reclaim or compaction at fault time: use a free huge
#                  page if there is one, else 4 KiB pages
# lab-thpalloc uses MADV_HUGEPAGE, so it stalls under always, defer+madvise
# and madvise alike; always is set so that the stalls do not depend on how
# the program asks for huge pages. khugepaged/defrag (0/1) is a separate
# switch for khugepaged's own background compaction.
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
  # Enough file data to fill all free memory with page cache, so free 2 MiB
  # blocks run out and huge page faults must reclaim and compact.
  mb=$(( $(mem_avail_pct_kb 95) / 1024 ))
  mkdir -p "$DIR"
  local free_mb; free_mb=$(df -Pm "$DIR" | awk 'NR == 2 { print $4 - 1024 }')
  [ "$mb" -le "$free_mb" ] || mb=$free_mb
  [ "$mb" -gt 256 ] || { echo "not enough disk space for the page cache file"; return 1; }
  fio --name=lab-thpfill --directory="$DIR" --rw=write --bs=1M --size="${mb}M" >/dev/null || return 1
  grep -q '\[never\]' "$THP/enabled" && set_choice "$THP/enabled" madvise
  set_choice "$THP/defrag" always
  # Keep the page cache full of this file.
  while :; do cat "$DIR"/* > /dev/null; sleep 5; done &
  sleep 3
  lab_ready
  exec "$b" -s 1G
}

# The cat loop dies with setup's process group; stopping it here is a safety net
# in case something left the group (fio only writes the file and exits).
teardown() { lab_unready; stop_procs "cat $DIR/"; restore_choice "$THP/defrag"; restore_choice "$THP/enabled"; rm -rf "$DIR"; }

verify() { expect_gt "compact_stall growth in 3s" "$(delta 3 vmstat_get compact_stall)" 20; }
