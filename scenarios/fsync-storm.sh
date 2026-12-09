# description: fsync storm: 16 fio jobs each fdatasync() after every 4 KiB write
# symptom: Database commits got slow; the disk shows many small writes but low throughput
# root_cause: fio runs 16 jobs that do 4 KiB random writes and call fdatasync() after each one, so the disk receives a constant stream of cache flush requests and tiny synchronous writes; every commit waits for a flush (high sync latency, low MB/s, many flushes). The report should name the synchronous write / fsync (fdatasync, flush) rate and fio as the source.
# expect: fsync|fdatasync|sync(hronous)? write|flush|journal
# expect: fio
# pid: fio --name=lab-fsync
# requires: fio
# warmup: 6
#@ category: disk
#@ observe: iostat -x 1      # w/s high, wkB/s low, f/s (flushes) high on newer sysstat (0 on write-through disks such as EBS)
#@ observe: fsslower-bpfcc 1 # or: perf trace -s -p <pid>  (fdatasync dominates)
#@ observe: cat /proc/pressure/io
#@ changes: write 512 MiB of scratch files under /var/tmp/linux-perf-lab/data (deleted afterwards)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/fsync-storm

setup() {
  mkdir -p "$DIR"
  fio --name=lab-fsync --directory="$DIR" --rw=randwrite --bs=4k --size=32M --numjobs=16 --fdatasync=1 \
    --time_based --runtime=1d --group_reporting --status-interval=10 --output-format=terse --terse-version=3 |
    awk -F';' '{ split($71, p99, "="); printf "[fio] since start: write iops=%s KB/s=%s clat_p99_us=%s\n", $49, $48, p99[2]; fflush() }'
}

teardown() { pkill -f 'fio --name=lab-fsync' 2>/dev/null; sleep 1; rm -rf "$DIR"; }

verify() {
  local disk; disk=$(parent_disk "$(disk_of "$LAB_TMP")")
  if [ "$(cat "/sys/block/$disk/queue/write_cache" 2>/dev/null)" = "write through" ]; then
    # e.g. AWS EBS: no volatile cache, so the kernel sends no flush requests.
    # Each fdatasync() still turns into a small synchronous write.
    echo "info $disk reports a write-through cache: the kernel sends it no flushes, so count small sync writes"
    expect_gt "$disk write requests/s" "$(rate 3 disk_writes "$disk")" 500
  else
    expect_gt "$disk flush requests/s" "$(rate 3 disk_flushes "$disk")" 100
  fi
}
