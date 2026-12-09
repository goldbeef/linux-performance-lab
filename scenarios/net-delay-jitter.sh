# description: Latency and jitter: netem on lo adds 50ms +/- 30ms delay, no loss
# symptom: Every call between local services became slow and response times vary a lot, but nothing is failing
# root_cause: A netem qdisc on lo delays every packet by 50 ms with +/- 30 ms jitter (no loss), so each round trip over 127.0.0.1 takes ~100 ms with wide variance and request/response latency (netperf TCP_RR) rises accordingly. CPU, memory and disk are idle. The report should name the netem delay/jitter qdisc on lo as the cause.
# expect: netem
# expect: delay|latency|jitter|RTT
# requires: tc netperf netserver ping
# warmup: 6
#@ category: network
#@ observe: tc qdisc show dev lo
#@ observe: ping -c 5 127.0.0.1
#@ observe: ss -ti dst 127.0.0.1    # rtt:
#@ changes: add a netem qdisc (delay 50ms 30ms) on lo; start netserver if not running
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  start_netserver || return 1
  netem_lo delay 50ms 30ms || return 1
  victim_rr
}

teardown() { netem_lo_clear; stop_netserver; }

verify() {
  expect_gt "ping 127.0.0.1 avg RTT ms" "$(ping -q -c 5 -i 0.2 127.0.0.1 | awk -F/ '/^rtt|^round-trip/ { printf "%d", $5 }')" 50
}
