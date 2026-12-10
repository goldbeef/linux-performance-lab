# description: UDP receive buffer overflow: a 4 KiB socket buffer receives a 1 Gbit/s UDP stream
# symptom: The local log/metrics collector silently loses messages; neither side reports errors
# root_cause: An iperf3 UDP receiver on 127.0.0.1:5212 uses a 4 KiB socket buffer (-w 4K) while the sender pushes ~1 Gbit/s, so the kernel drops datagrams at the socket because its receive buffer is full (Udp RcvbufErrors / InErrors growing in /proc/net/snmp, drops in ss -uam). UDP has no feedback, so neither application reports an error. The report should name the socket receive buffer overflow (RcvbufErrors) on port 5212.
# expect: RcvbufErrors|SOCKET_RCVBUFF|receive buffer|rcvbuf|SO_RCVBUF|InErrors|socket buffer
# expect: 5212|iperf3
# pid: iperf3 -s -p 5212
# requires: iperf3
# warmup: 5
#@ category: network
#@ observe: nstat -az UdpRcvbufErrors UdpInErrors   # run twice
#@ observe: ss -uamn sport = :5212    # skmem ... d<drops>
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  iperf3 -s -p 5212 >/dev/null 2>&1 &
  sleep 0.5
  iperf3 -c 127.0.0.1 -p 5212 -u -b 1G -l 1400 -w 4K -t 86400 -i 5 --forceflush 2>&1 | grep --line-buffered -E 'sec ' | sed -u 's/^/[iperf3 sender] /'
}

teardown() { :; }

verify() { expect_gt "Udp RcvbufErrors in 3s" "$(delta 3 snmp snmp Udp RcvbufErrors)" 100; }
