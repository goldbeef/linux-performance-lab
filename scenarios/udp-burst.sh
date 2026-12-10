# description: Intermittent UDP loss: a burst every 15 seconds into a log collector with a 4 KiB receive buffer, light traffic otherwise
# symptom: The log collector now and then loses a batch of logs, and the application reports no errors
# root_cause: A log collector (python3, UDP 127.0.0.1:19090) reads slowly with SO_RCVBUF=4096 (the kernel doubles it: ss shows rb8192). Every ~15 s a sender bursts 3000 datagrams at it, overflowing the socket buffer for about a second (Udp RcvbufErrors jump, drop reason SOCKET_RCVBUFF, the socket's own drop counter in ss -uamp grows); the rest of the time traffic is light and nothing is dropped. The report should find the intermittent socket receive buffer overflow (bursts) on that socket, not conclude the network is healthy.
# expect: RcvbufErrors|SOCKET_RCVBUFF|receive buffer|rcvbuf|RCVBUF
# expect: burst|intermittent|periodic|every \d+ ?s|spik
# requires: python3
# warmup: 2
#@ category: network
#@ observe: nstat -az UdpRcvbufErrors      # jumps every ~15 s, flat in between
#@ observe: ss -uamp sport = :19090         # skmem rb8192 ... d<drops>, owned by the collector
#@ changes: run a UDP receiver on 127.0.0.1:19090 and a bursty sender (python3)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

# python3 rather than iperf3: an iperf3 server opens a new socket for every
# test and closes it after, so per-socket drop counters (ss) would vanish
# with each burst. A real collector keeps one socket.
setup() {
  python3 -c '
import socket, time  # lab-udp-collector
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
s.bind(("127.0.0.1", 19090))
while True:
    s.recv(65535); time.sleep(0.002)
' &
  sleep 0.5
  python3 -u -c '
import socket, time  # lab-udp-sender
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
time.sleep(3)
while True:
    print("[burst] %s 3000 datagrams" % time.strftime("%H:%M:%S"), flush=True)
    for _ in range(3000):
        s.sendto(b"x" * 512, ("127.0.0.1", 19090))
    for _ in range(140):          # ~14 s of light traffic: 10 small datagrams/s
        s.sendto(b"y" * 100, ("127.0.0.1", 19090)); time.sleep(0.1)
'
}

teardown() { :; }

# The window spans a burst (one every ~15 s).
verify() { expect_gt "Udp RcvbufErrors in 16s" "$(delta 16 snmp snmp Udp RcvbufErrors)" 100; }
