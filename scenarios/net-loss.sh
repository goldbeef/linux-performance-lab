# description: Packet loss: netem on lo adds 5% loss and 20ms delay
# symptom: Calls between local services are sometimes slow and sometimes time out
# root_cause: A netem qdisc on lo adds 5% packet loss and 20 ms delay, so TCP traffic over 127.0.0.1 (netperf TCP_RR and TCP_STREAM against netserver) keeps retransmitting (TcpRetransSegs growing, RTO-sized latency spikes). The report should name the netem qdisc (loss/delay) on lo as the cause.
# expect: netem
# expect: loss|retrans
# requires: tc netperf netserver
# warmup: 6
#@ category: network
#@ observe: tc -s qdisc show dev lo
#@ observe: nstat -az TcpRetransSegs   # run twice
#@ observe: tcpretrans-bpfcc
#@ changes: add a netem qdisc (loss 5% delay 20ms) on lo; start netserver if not running
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  start_netserver || return 1
  netem_lo loss 5% delay 20ms || return 1
  while :; do netperf -H 127.0.0.1 -t TCP_STREAM -l 30 >/dev/null 2>&1; done &
  victim_rr
}

teardown() { netem_lo_clear; stop_netserver; }

verify() { expect_gt "TCP segments retransmitted in 3s" "$(delta 3 snmp snmp Tcp RetransSegs)" 10; }
