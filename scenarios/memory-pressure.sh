# description: Memory pressure: stress-ng pins ~85% of memory while a file reader needs page cache
# symptom: The whole host becomes slow from time to time, and file reads are much slower than usual
# root_cause: stress-ng --vm keeps ~85% of memory resident as anonymous memory, and there is no swap to push it out. Page cache is squeezed to a few hundred MB, smaller than the file a buffered reader (fio) reads over and over (30% of MemAvailable, at least 1 GiB), so kswapd reclaims page cache continuously (pgscan_kswapd in the hundreds of thousands of pages/s) and every pass of the reader goes back to disk. The reclaimed pages are clean cache and kswapd keeps up, so there is almost no direct reclaim, and the kernel sees the re-reads as streaming rather than thrashing (few workingset refaults): memory PSI stays near zero while IO PSI is high (about 20% on the arm64 VM). The report should name memory pressure / reclaim and stress-ng as the memory consumer.
# expect: memory pressure|reclaim|kswapd|PSI|refault|thrash|low (free|available) memory
# expect: stress-ng
# pid: stress-ng-vm
# requires: stress-ng fio
# warmup: 12
# ready: 900
#@ category: memory
#@ observe: vmstat 1         # free low, bi high, cache not growing
#@ observe: sar -B 1         # pgscank/s high, pgscand/s near 0
#@ observe: cat /proc/pressure/memory /proc/pressure/io   # memory PSI near 0, IO PSI high: low memory PSI does not mean no memory problem
#@ changes: write a scratch file of 30% of MemAvailable (at least 1 GiB) under /var/tmp/linux-perf-lab/data (deleted afterwards)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/memory-pressure

setup() {
  mkdir -p "$DIR"
  # Lay the file down first (direct IO, so it is not cached yet).
  # The file must not fit in what stress-ng leaves free (15% of MemAvailable):
  # 30% of MemAvailable, at least 1 GiB.
  FILE_MB=$(( $(mem_avail_pct_kb 30) / 1024 )); [ "$FILE_MB" -ge 1024 ] || FILE_MB=1024
  fio --name=lab-memread --directory="$DIR" --rw=write --bs=1M --size="${FILE_MB}M" --direct=1 >/dev/null || return 1
  # Two workers holding 85% of MemAvailable between them (--vm-bytes is the
  # total, split across the workers).
  stress-ng --vm 2 --vm-bytes "$(mem_avail_pct_kb 85)k" --vm-keep --timeout 1d &
  sleep 5
  victim_sched &
  # Ready once memory is full (free below 5% of RAM), so reclaim must run.
  ( for _ in $(seq 300); do
      awk '/^MemTotal:/ { t = $2 } /^MemFree:/ { f = $2 } END { exit !(f < t / 20) }' /proc/meminfo && break
      sleep 1
    done; lab_ready ) &
  fio --name=lab-memread --directory="$DIR" --rw=read --bs=128k --size="${FILE_MB}M" --time_based --runtime=1d \
    --status-interval=10 --output-format=terse --terse-version=3 |
    awk -F';' '{ printf "[fio] since start: buffered read MB/s=%.0f\n", $7 / 1024; fflush() }'
}

teardown() { lab_unready; stop_procs 'fio --name=lab-memread'; rm -rf "$DIR"; }

pgscan() { awk '$1 ~ /^pgscan_(kswapd|direct)$/ { s += $2 } END { print s + 0 }' /proc/vmstat; }
verify() {
  local scan
  # 10s, not 3s: kswapd (especially with MGLRU) reclaims in bursts several
  # seconds apart, so a short window can fall between two bursts.
  scan=$(delta 10 pgscan)
  # Shown, not checked: reclaim of clean cache by kswapd stalls no task, so
  # memory PSI stays near zero; the reader's waits count as IO pressure.
  echo "info PSI some avg10: memory $(psi memory) io $(psi io)"
  expect_gt "pages scanned by reclaim in 10s" "$scan" 10000
}
