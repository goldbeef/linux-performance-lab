# description: File descriptor leak: a service opens a log file per session and never closes it
# symptom: This service (PID {pid}) logs "Too many open files" and new sessions fail
# root_cause: lab-fdleak opens a session log file in open_session_log() for every session and never closes it. With "ulimit -n 1024" it reaches RLIMIT_NOFILE within seconds, after which every open() fails with EMFILE (Too many open files). The report should identify the file descriptor leak in that process (fd count at the limit, EMFILE).
# expect: file descriptor|fd|EMFILE|too many open files|nofile
# expect: leak|limit|ulimit
# pid: lab-fdleak
# warmup: 8
#@ category: disk
#@ tags: app-bug
#@ observe: ls /proc/<pid>/fd | wc -l; grep 'open files' /proc/<pid>/limits
#@ observe: ls -l /proc/<pid>/fd | awk '{ print $NF }' | sort | uniq -c | sort -rn | head
#@ observe: strace -f -e trace=openat -p <pid> 2>&1 | head   # EMFILE
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  local b; b=$(lab_bin fdleak) || return 1
  ulimit -n 1024
  exec "$b" -r 200 -f "$LAB_TMP/fdleak-session.log"
}

teardown() { rm -f "$LAB_TMP/fdleak-session.log"; }

verify() {
  local pid; pid=$(pgrep -n -f lab-fdleak) || { echo "FAIL lab-fdleak is not running"; return 1; }
  expect_gt "open fds of PID $pid" "$(ls "/proc/$pid/fd" | wc -l)" 1000
}
