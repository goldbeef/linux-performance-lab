# description: Disk IO saturation: fio 4k random direct writes, iodepth 64 x 4 jobs
# symptom: Database write latency went up and writes sometimes time out
# root_cause: fio does 4k random direct writes with iodepth 64 x 4 jobs in /var/tmp/linux-perf-lab/data; the disk is saturated (high await, queue depth, %util, long-tailed block IO latency, IO pressure). The report should name disk saturation and fio.
# expect: await|biolatency|saturat|%util|util|queue
# expect: fio
# pid: fio --name=lab-randwrite
# requires: fio
# warmup: 8
#@ category: disk
#@ observe: iostat -x 1      # await, aqu-sz, %util
#@ observe: biolatency-bpfcc 5 1
#@ observe: cat /proc/pressure/io
#@ changes: write 1 GiB of scratch files under /var/tmp/linux-perf-lab/data (deleted afterwards)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/io-latency

setup() {
  mkdir -p "$DIR"
  fio --name=lab-randwrite --directory="$DIR" --rw=randwrite --bs=4k --size=256M \
    --ioengine=libaio --iodepth=64 --direct=1 --numjobs=4 --time_based --runtime=1d \
    --group_reporting --status-interval=10 --output-format=terse --terse-version=3 |
    awk -F';' '{ split($71, p99, "="); printf "[fio] since start: write iops=%s lat_mean_us=%.0f clat_p99_us=%s\n", $49, $81, p99[2]; fflush() }'
}

teardown() { pkill -f 'fio --name=lab-randwrite' 2>/dev/null; sleep 1; rm -rf "$DIR"; }

# PSI io stays near 0 here: fio waits for libaio completions outside
# io_schedule(), so it is not counted as an IO stall. Device busy time is the
# reliable signal.
verify() {
  local dev; dev=$(disk_of "$LAB_TMP")
  [ -n "$dev" ] || { echo "FAIL cannot find the device under $LAB_TMP"; return 1; }
  expect_gt "$dev %util over 3s" "$(disk_util_pct "$dev" 3)" 80
}
