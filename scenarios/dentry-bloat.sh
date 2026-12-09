# description: Dentry cache bloat: millions of lookups of files that do not exist
# symptom: Used memory keeps rising and does not belong to any process; free memory is low but no process has a large RSS
# root_cause: A few shell loops keep checking for files that do not exist (unique names under /var/tmp/linux-perf-lab/data/dentry-bloat), so the kernel caches millions of negative dentries. The memory sits in the dentry slab (SReclaimable, slabtop dentry, /proc/sys/fs/dentry-state nr_negative in the millions), not in any process. The report should name the dentry cache / slab (negative dentries) as where the memory went.
# expect: dentr|slab|SReclaimable
# warmup: 10
#@ category: memory
#@ observe: cat /proc/sys/fs/dentry-state   # 5th field: negative dentries
#@ observe: slabtop -o -s c | head          # dentry on top
#@ observe: grep -E 'Slab|SReclaimable' /proc/meminfo
#@ changes: create millions of negative dentries (freed when the directory is removed)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

DIR=$LAB_TMP/dentry-bloat
PER_LOOP=1000000

setup() {
  mkdir -p "$DIR"
  local j
  for j in $(seq "$NCPU"); do
    # [ -e ] is a shell builtin: one stat() per name, no fork.
    ( i=0; while [ $i -lt $PER_LOOP ]; do [ -e "$DIR/missing-$j-$i" ]; i=$((i + 1)); done
      echo "[loop $j] looked up $PER_LOOP missing names"; sleep infinity ) &
  done
  while :; do echo "[lab] dentry-state: $(cat /proc/sys/fs/dentry-state)"; sleep 10; done
}

# Removing the directory drops its negative dentries.
teardown() { rm -rf "$DIR"; }

verify() { expect_gt "negative dentries (millions x 10)" $(($(awk '{ print $5 }' /proc/sys/fs/dentry-state) / 100000)) 10; }
