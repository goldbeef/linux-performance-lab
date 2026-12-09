# description: Ephemeral port exhaustion: 200 local ports, short connections, TIME_WAIT reuse disabled
# symptom: A client on this host (PID {pid}) intermittently fails to connect to a local service with "Cannot assign requested address"
# root_cause: net.ipv4.ip_local_port_range is narrowed to 40000-40199 (200 ports) and net.ipv4.tcp_tw_reuse is 0. The client (lab-sockdemo client, crr mode) opens and closes short connections to 127.0.0.1:19503, every closed connection keeps its local port in TIME_WAIT for 60 s, so all ports are in TIME_WAIT and connect() fails with EADDRNOTAVAIL. The report should name ephemeral (local) port exhaustion with TIME_WAIT and the narrow ip_local_port_range.
# expect: ephemeral|local port|port exhaust|ip_local_port_range|EADDRNOTAVAIL|assign requested address
# expect: TIME.WAIT
# pid: lab-sockdemo client -p 19503
# warmup: 6
#@ category: network
#@ observe: ss -tan state time-wait | wc -l
#@ observe: sysctl net.ipv4.ip_local_port_range net.ipv4.tcp_tw_reuse
#@ changes: set net.ipv4.ip_local_port_range to "40000 40199" and net.ipv4.tcp_tw_reuse to 0 (this affects every outgoing connection on the host while it runs)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  local b; b=$(lab_bin sockdemo) || return 1
  set_sysctl net.ipv4.ip_local_port_range "40000 40199"
  set_sysctl net.ipv4.tcp_tw_reuse 0   # default 2 reuses TIME_WAIT ports on loopback
  "$b" server -p 19503 &
  sleep 0.5
  "$b" client -p 19503 -c 8
}

teardown() { restore_sysctl net.ipv4.ip_local_port_range; restore_sysctl net.ipv4.tcp_tw_reuse; }

verify() { expect_gt "TIME-WAIT sockets to :19503" "$(ss -Htan state time-wait dport = :19503 | wc -l)" 150; }
