# description: Memory pressure: stress-ng pins ~85% of memory while a file reader needs page cache
# symptom: The whole host becomes slow from time to time, and file reads are much slower than usual
# root_cause: stress-ng --vm keeps ~85% of memory resident as anonymous memory, and there is no swap to push it out. A buffered reader (fio, sequential reads of a 1 GiB file) needs more page cache than is left, so the kernel reclaims continuously (kswapd busy, direct reclaim, workingset refaults, PSI memory rising) and the reader keeps going back to disk. The report should name memory pressure / reclaim and stress-ng as the memory consumer.
# expect: memory pressure|reclaim|kswapd|PSI|refault|thrash|low (free|available) memory
# expect: stress-ng
# pid: stress-ng-vm
# requires: stress-ng fio
# warmup: 12
#@ category: memory
#@ observe: vmstat 1         # free low, bi high, cache not growing
#@ observe: cat /proc/pressure/memory
#@ observe: sar -B 1         # pgscank/s pgscand/s
#@ changes: write a 1 GiB scratch file under /var/tmp/linux-perf-lab/data (deleted afterwards)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/memory-pressure

setup() {
  mkdir -p "$DIR"
  # Lay the file down first (direct IO, so it is not cached yet).
  fio --name=lab-memread --directory="$DIR" --rw=write --bs=1M --size=1G --direct=1 >/dev/null || return 1
  # Two workers, each holding half of 85% of MemAvailable.
  stress-ng --vm 2 --vm-bytes "$(( $(mem_avail_pct_kb 85) / 2 ))k" --vm-keep --timeout 1d &
  sleep 5
  victim_sched &
  fio --name=lab-memread --directory="$DIR" --rw=read --bs=128k --size=1G --time_based --runtime=1d \
    --status-interval=10 --output-format=terse --terse-version=3 |
    awk -F';' '{ printf "[fio] since start: buffered read MB/s=%.0f\n", $7 / 1024; fflush() }'
}

teardown() { pkill -f 'fio --name=lab-memread' 2>/dev/null; sleep 1; rm -rf "$DIR"; }

pgscan() { awk '$1 ~ /^pgscan_(kswapd|direct)$/ { s += $2 } END { print s + 0 }' /proc/vmstat; }
verify() {
  local scan p
  scan=$(delta 3 pgscan)
  p=$(psi memory some avg10)
  echo "info PSI memory some avg10 = $p"
  expect_gt "pages scanned by reclaim in 3s" "$scan" 10000
}
