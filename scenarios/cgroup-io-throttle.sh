# description: cgroup IO throttling: io.max limits writes to 1 MB/s while the disk is idle
# symptom: This job (PID {pid}) writes extremely slowly, but the disk looks idle and other processes write fine
# root_cause: The process runs in cgroup /sys/fs/cgroup/lab-iothrottle with io.max "wbps=1048576" on the disk, so the block layer throttles its direct writes to 1 MB/s (io.stat wbytes rising by ~1 MB/s, the process blocked in IO) while the device itself is almost idle. The report should name the cgroup IO limit (io.max / blkio throttling) as the cause.
# expect: io.max|wbps|blkio|throttl|io limit|IO limit
# pid: dd if=/dev/zero of=/var/tmp/linux-perf-lab/data/io-throttle
# warmup: 5
#@ category: disk
#@ tags: cgroup
#@ observe: cat /sys/fs/cgroup/lab-iothrottle/io.max /sys/fs/cgroup/lab-iothrottle/io.stat
#@ observe: iostat -x 1      # %util low
#@ observe: pidstat -d -p <pid> 1   # ~1024 kB_wr/s
#@ changes: create cgroup /sys/fs/cgroup/lab-iothrottle with io.max wbps=1048576 on the disk of /var/tmp
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/io-throttle

disk_majmin() {
  local src; src=$(findmnt -no SOURCE -T "$LAB_TMP")
  case $src in /dev/*) ;; *) return 1 ;; esac
  lsblk -dno MAJ:MIN "/dev/$(parent_disk "$(basename "$src")")" | tr -d ' '
}

check() {
  disk_majmin >/dev/null || { echo "$LAB_TMP is not on a block device (overlay/tmpfs?)"; return 1; }
  grep -qw io /sys/fs/cgroup/cgroup.controllers 2>/dev/null || { echo "cgroup v2 io controller not available"; return 1; }
}

setup() {
  local mm; mm=$(disk_majmin) || return 1
  mkdir -p "$DIR"
  cg_create iothrottle || return 1
  cg_set iothrottle io.max "$mm wbps=1048576"
  ( echo "$BASHPID" > "$(cg_path iothrottle)/cgroup.procs"
    while :; do dd if=/dev/zero of="$DIR/file" bs=64k count=160 oflag=direct conv=notrunc 2>&1 | sed -n 's/^/[dd] /; /copied/p'; done )
}

teardown() { cg_destroy iothrottle; rm -rf "$DIR"; }

wbytes() { awk '{ for (i = 2; i <= NF; i++) if ($i ~ /^wbytes=/) { split($i, a, "="); s += a[2] } } END { print s + 0 }' "$(cg_path iothrottle)/io.stat"; }
verify() {
  local r dev
  r=$(rate 4 wbytes)
  dev=$(disk_of "$LAB_TMP")
  expect_gt "cgroup writes KB/s" $((r / 1024)) 300 &&
    expect_gt "cgroup writes below 2 MB/s (2048 - KB/s)" $((2048 - r / 1024)) 0 &&
    expect_gt "$dev idle %" $((100 - $(disk_util_pct "$dev" 2))) 50
}
