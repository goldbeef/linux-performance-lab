# description: CLOSE_WAIT leak: a server never closes connections its clients have closed
# symptom: The local service on port 19502 (PID {pid}) slowly stops accepting new clients and logs accept errors; the number of its sockets keeps growing
# root_cause: The server on 127.0.0.1:19502 (lab-sockdemo server -n) reads until the client closes, but never calls close() on its side, so every finished connection stays in CLOSE_WAIT and keeps a file descriptor. They pile up (thousands of CLOSE-WAIT sockets in ss) until the process hits its fd limit (ulimit -n 4096) and accept() fails with EMFILE. The report should identify the CLOSE_WAIT accumulation, i.e. the application not closing sockets, in that process.
# expect: CLOSE.WAIT
# expect: not clos|never clos|close\(\)|fail(s|ing)? to close|leak
# pid: lab-sockdemo server -p 19502
# warmup: 6
#@ category: network
#@ tags: app-bug
#@ observe: ss -tan state close-wait | wc -l
#@ observe: ss -tanp state close-wait sport = :19502 | head
#@ observe: ls /proc/<pid>/fd | wc -l
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  local b; b=$(lab_bin sockdemo) || return 1
  ( ulimit -n 4096; exec "$b" server -p 19502 -n ) &
  sleep 0.5
  "$b" client -p 19502 -c 4 -i 10
}

teardown() { :; }

verify() { expect_gt "CLOSE-WAIT sockets on :19502" "$(ss -Htan state close-wait sport = :19502 | wc -l)" 500; }
