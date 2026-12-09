# description: Accept queue overflow: a server with backlog 4 accepts only 10 connections per second
# symptom: Clients sometimes need 1 or 3 seconds to connect to the local service on port 19501, or time out, while the server's CPU is idle
# root_cause: The service on 127.0.0.1:19501 (lab-sockdemo server) listens with backlog 4 and accepts one connection every 100 ms, while clients open short connections much faster. The accept queue is full, so the kernel drops handshakes (TcpExt ListenOverflows / ListenDrops growing, Recv-Q at the backlog in ss -lnt) and clients wait for SYN retransmissions (1s, 3s). The report should name the listen/accept queue overflow (backlog too small, slow accept) on port 19501.
# expect: ListenOverflow|ListenDrop|accept queue|listen queue|backlog|SYN (drop|overflow)|somaxconn
# expect: 19501|lab-sockdemo
# pid: lab-sockdemo server -p 19501
# warmup: 5
#@ category: network
#@ observe: ss -lnt sport = :19501      # Recv-Q stuck at Send-Q (backlog)
#@ observe: nstat -az TcpExtListenOverflows TcpExtListenDrops   # run twice
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  local b; b=$(lab_bin sockdemo) || return 1
  "$b" server -p 19501 -b 4 -a 100 &
  sleep 0.5
  "$b" client -p 19501 -c 32
}

teardown() { :; }

verify() { expect_gt "TcpExt ListenOverflows in 3s" "$(delta 3 snmp netstat TcpExt ListenOverflows)" 0; }
