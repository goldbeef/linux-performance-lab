# description: Dirty page throttling: vm.dirty_bytes=8M while dd streams buffered writes
# symptom: Writes from this process (PID {pid}) stall for long periods although it uses plain buffered writes, and other services' fsync latency jumps
# root_cause: vm.dirty_bytes is set to 8 MiB (vm.dirty_background_bytes 4 MiB), far below normal. dd writes a 1 GiB file with buffered writes, so it exceeds the dirty limit almost immediately and the kernel throttles it in balance_dirty_pages() until writeback catches up; the disk is kept busy with writeback, and an unrelated fio job doing fdatasync sees its latency spike. The report should name dirty page throttling (balance_dirty_pages / vm.dirty_* limits) as the cause.
# expect: balance_dirty_pages|dirty|writeback
# expect: vm.dirty|dirty_bytes|dirty_ratio|dirty (page )?limit|throttl
# pid: dd if=/dev/zero of=/var/tmp/linux-perf-lab/data/dirty-writeback
# requires: fio perf
# warmup: 6
#@ category: disk
#@ observe: grep -E 'Dirty|Writeback:' /proc/meminfo
#@ observe: perf stat -e writeback:balance_dirty_pages -a -- sleep 3
#@ observe: sysctl vm.dirty_bytes vm.dirty_background_bytes vm.dirty_ratio
#@ changes: set vm.dirty_bytes=8388608 and vm.dirty_background_bytes=4194304; write a 1 GiB scratch file under /var/tmp/linux-perf-lab/data
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/dirty-writeback

setup() {
  mkdir -p "$DIR"
  # Writing *_bytes zeroes the matching *_ratio, so remember all four.
  save_sysctl vm.dirty_ratio; save_sysctl vm.dirty_background_ratio
  set_sysctl vm.dirty_bytes 8388608
  set_sysctl vm.dirty_background_bytes 4194304
  fio --name=lab-dirty-victim --directory="$DIR" --rw=randwrite --bs=4k --size=16M --fdatasync=1 \
    --time_based --runtime=1d --status-interval=10 --output-format=terse --terse-version=3 |
    awk -F';' '{ split($71, p99, "="); printf "[fio victim] since start: fdatasync write clat_p99_us=%s\n", p99[2]; fflush() }' &
  while :; do
    dd if=/dev/zero of="$DIR/big" bs=1M count=1024 conv=notrunc 2>&1 | sed -n 's/^/[dd] /; /copied/p'
  done
}

# Restore the ratios last when they were the active setting (bytes were 0).
teardown() {
  local p
  # fio runs its job in a new session, out of reach of the process group kill.
  pkill -f 'fio --name=lab-dirty-victim' 2>/dev/null; sleep 1
  for p in dirty_bytes dirty_background_bytes; do
    if [ "$(cat "$(_orig "$(sysctl_path vm.$p)")" 2>/dev/null)" = 0 ]; then rm -f "$(_orig "$(sysctl_path vm.$p)")"; else restore_sysctl vm.$p; fi
  done
  restore_sysctl vm.dirty_ratio; restore_sysctl vm.dirty_background_ratio
  rm -rf "$DIR"
}

# On fast (host-cached) virtual disks each throttling pause is short, so
# sampling dd's stack rarely catches it; counting the tracepoint does.
verify() { expect_gt "balance_dirty_pages throttling events in 3s" "$(tracepoint_count writeback:balance_dirty_pages 3)" 100; }
