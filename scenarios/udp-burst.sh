# description: Intermittent UDP loss: a 1-second burst every 15 seconds into a 4 KiB receive buffer, light traffic otherwise
# symptom: The log collector now and then loses a batch of logs, and the application reports no errors
# root_cause: Every ~15 s a sender bursts UDP at 1 Gbit/s for one second at a receiver on 127.0.0.1:5214 whose socket buffer is 4 KiB (iperf3 -w 4K), overflowing it (Udp RcvbufErrors jump, drop reason SOCKET_RCVBUFF); the rest of the time traffic is light and nothing is dropped. The report should find the intermittent socket receive buffer overflow (bursts) on that socket, not conclude the network is healthy.
# expect: RcvbufErrors|SOCKET_RCVBUFF|receive buffer|rcvbuf|RCVBUF
# expect: burst|intermittent|periodic|every \d+ ?s|spik
# requires: iperf3
# warmup: 2
#@ category: network
#@ observe: nstat -az UdpRcvbufErrors      # jumps every ~15 s, flat in between
#@ observe: ss -uamn sport = :5214          # skmem rb4096
#@ changes: run iperf3 servers on ports 5213 and 5214
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  iperf3 -s -p 5213 >/dev/null 2>&1 &
  iperf3 -s -p 5214 >/dev/null 2>&1 &
  sleep 0.5
  # Light, steady traffic: nothing is dropped.
  iperf3 -c 127.0.0.1 -p 5213 -u -b 200K -l 200 -t 86400 >/dev/null 2>&1 &
  sleep 3
  while :; do
    echo "[burst] $(date +%T) 1 s at 1 Gbit/s into a 4 KiB buffer"
    iperf3 -c 127.0.0.1 -p 5214 -u -b 1G -l 1400 -w 4K -t 1 >/dev/null 2>&1
    sleep 14
  done
}

teardown() { :; }

# The window spans a burst (one every ~15 s).
verify() { expect_gt "Udp RcvbufErrors in 16s" "$(delta 16 snmp snmp Udp RcvbufErrors)" 100; }
