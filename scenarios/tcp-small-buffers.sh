# description: Tiny TCP receive buffer: tcp_rmem max 16K with 40ms RTT caps a bulk transfer
# symptom: A bulk transfer between local services crawls at a few hundred KB/s, yet CPU, disk and the network are idle and nothing is dropped
# root_cause: net.ipv4.tcp_rmem is set to "4096 16384 16384", so receive windows cannot grow beyond ~16 KiB, and a netem qdisc adds 20 ms delay on lo (40 ms RTT). Throughput is capped by window/RTT (bandwidth-delay product) at a few hundred KB/s for the iperf3 transfer on port 5211, with no loss or retransmission. The report should name the small TCP receive buffer / window (tcp_rmem) relative to the RTT as the limit.
# expect: tcp_rmem|receive (buffer|window)|rcv_?(buf|wnd|space)|window
# expect: bandwidth.delay|BDP|RTT|latency|delay
# pid: iperf3 -c 127.0.0.1 -p 5211
# requires: iperf3 tc
# warmup: 8
#@ category: network
#@ observe: ss -tmi dport = :5211   # rcv_space, rtt, wscale, skmem rb
#@ observe: sysctl net.ipv4.tcp_rmem
#@ changes: set net.ipv4.tcp_rmem to "4096 16384 16384"; add a netem qdisc (delay 20ms) on lo
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  set_sysctl net.ipv4.tcp_rmem "4096 16384 16384"
  netem_lo delay 20ms || return 1
  iperf3 -s -p 5211 >/dev/null 2>&1 &
  sleep 0.5
  iperf3 -c 127.0.0.1 -p 5211 -t 86400 -i 5 --forceflush 2>&1 | grep --line-buffered -E 'sec .*bits/sec' | sed -u 's/^/[iperf3] /'
}

teardown() { netem_lo_clear; restore_sysctl net.ipv4.tcp_rmem; }

lo_bytes() { awk -F'[: ]+' '$2 == "lo" { print $3 }' /proc/net/dev; }
verify() {
  local kb; kb=$(($(rate 3 lo_bytes) / 1024))
  expect_gt "loopback KB/s (traffic flows)" "$kb" 20 && expect_gt "loopback below 2 MB/s (2048 - KB/s)" $((2048 - kb)) 0
}
