# description: Page cache thrashing: random reads over a 512M file inside a 128M memory cgroup
# symptom: Reads in this service (PID {pid}) became very slow, and the disk is busy although the data set is small and was read before
# root_cause: fio reads a 512 MiB file at random through mmap, but runs in cgroup /sys/fs/cgroup/lab-pcthrash with memory.max=128M. The working set does not fit, so the page cache of that cgroup is constantly evicted and re-read from disk (major faults: pgmajfault in the cgroup's memory.stat grows by thousands per second; memory.events max grows; steady disk reads). The report should identify page cache thrashing caused by the cgroup memory limit (memory.max), with major faults / refaults as evidence.
# expect: thrash|refault|major (page )?fault|majflt|page cache
# expect: memory.max|memory limit|memcg|cgroup
# pid: fio --name=lab-pcthrash
# requires: fio
# warmup: 8
# ready: 900
#@ category: memory
#@ tags: cgroup
#@ observe: grep -E '^(file|pgmajfault|workingset_refault_file) ' /sys/fs/cgroup/lab-pcthrash/memory.stat
#@ observe: pidstat -r -p <pid> 1          # majflt/s
#@ observe: iostat -x 1                    # steady reads
#@ changes: create cgroup /sys/fs/cgroup/lab-pcthrash with memory.max 128M; write a 512 MiB scratch file under /var/tmp/linux-perf-lab/data
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/page-cache-thrash

setup() {
  mkdir -p "$DIR"
  fio --name=lab-pcthrash --directory="$DIR" --rw=write --bs=1M --size=512M --direct=1 >/dev/null || return 1
  cg_create pcthrash || return 1
  cg_set pcthrash memory.max 128M
  # Fill the cgroup to its limit first with a fast sequential read; otherwise on
  # a slow disk (a few thousand IOPS) the random reader takes minutes to get there
  # and its first major faults are only cold misses, not thrashing.
  cg_exec pcthrash cat "$DIR"/lab-pcthrash.* > /dev/null
  lab_ready
  # --invalidate=0: by default fio drops the file's page cache before the job,
  # which would throw away the prefill above.
  cg_exec pcthrash fio --name=lab-pcthrash --directory="$DIR" --ioengine=mmap --rw=randread --bs=4k --invalidate=0 \
    --size=512M --time_based --runtime=1d --status-interval=10 --output-format=terse --terse-version=3 |
    awk -F';' '{ split($31, p99, "="); printf "[fio] since start: read iops=%s clat_p99_us=%s\n", $8, p99[2]; fflush() }'
}

teardown() { lab_unready; cg_destroy pcthrash; rm -rf "$DIR"; }

# workingset_refault_file can stay 0 with MGLRU (Ubuntu 6.8 kernels), so
# count major faults in the cgroup instead.
verify() {
  expect_gt "cgroup major faults in 3s" "$(delta 3 cg_stat pcthrash memory.stat pgmajfault)" 1000 &&
    expect_gt "memory.events max growth in 3s" "$(delta 3 cg_stat pcthrash memory.events max)" 0
}
