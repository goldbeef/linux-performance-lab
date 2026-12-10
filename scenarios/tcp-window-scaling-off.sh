# description: TCP window scaling off: window scaling and receive autotuning disabled, tcp_rmem max 256K, 10ms RTT on lo
# symptom: Copying large files between local services is very slow, only a few MB/s, and the host is idle
# root_cause: net.ipv4.tcp_window_scaling=0 and tcp_moderate_rcvbuf=0 with tcp_rmem max 256K, plus 10 ms RTT on lo (netem 5ms); without window scaling the receive window cannot exceed 64 KB, so one connection (iperf3 on port 5215) gets at most 64KB/10ms ≈ 6.5 MB/s (rwnd_limited; 2.3 MB/s measured on the arm64 VM) although the buffer could hold more. The report should name window scaling disabled / receive window or buffer limit as the throughput cap.
# expect: window_scaling|wscale|window scal
# expect: 64 ?KB|64K|65535|receive window|rwnd|tcp_rmem
# pid: iperf3 -c 127.0.0.1 -p 5215
# requires: iperf3 tc
# warmup: 6
#@ category: network
#@ observe: ss -tmi dport = :5215    # no wscale:, rcv_space / snd_wnd stuck near 64K
#@ observe: sysctl net.ipv4.tcp_window_scaling net.ipv4.tcp_moderate_rcvbuf net.ipv4.tcp_rmem
#@ changes: set net.ipv4.tcp_window_scaling=0, tcp_moderate_rcvbuf=0, tcp_rmem "4096 87380 262144" (new connections on the whole host get no window scaling); add a netem qdisc (delay 5ms) on lo
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  set_sysctl net.ipv4.tcp_window_scaling 0
  set_sysctl net.ipv4.tcp_moderate_rcvbuf 0
  set_sysctl net.ipv4.tcp_rmem "4096 87380 262144"
  netem_lo delay 5ms || return 1
  iperf3 -s -p 5215 >/dev/null 2>&1 &
  sleep 0.5
  iperf3 -c 127.0.0.1 -p 5215 -t 86400 -i 5 --forceflush 2>&1 | grep --line-buffered -E 'sec .*bits/sec' | sed -u 's/^/[iperf3] /'
}

# Window scaling first: SSH and everything else get it back for new connections.
teardown() {
  restore_sysctl net.ipv4.tcp_window_scaling
  restore_sysctl net.ipv4.tcp_moderate_rcvbuf
  restore_sysctl net.ipv4.tcp_rmem
  netem_lo_clear
}

lo_bytes() { awk -F'[: ]+' '$2 == "lo" { print $3 }' /proc/net/dev; }
verify() {
  local kb; kb=$(($(rate 3 lo_bytes) / 1024))
  if ss -tin dport = :5215 | grep -q wscale; then echo "FAIL the transfer negotiated window scaling (wscale in ss -ti)"; return 1; fi
  echo "ok   the transfer has no window scaling (no wscale in ss -ti)"
  # Both directions count on lo; ~6.5 MB/s of data plus ACKs.
  expect_gt "loopback KB/s (traffic flows)" "$kb" 1000 && expect_gt "loopback below 16 MB/s (16384 - KB/s)" $((16384 - kb)) 0
}
