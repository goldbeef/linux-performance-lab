# description: Softirq hot spot: lo's RPS mask sends all receive processing to CPU0
# symptom: CPUs are not maxed out overall, but local service traffic has become slow and jittery, and one CPU is always busy
# root_cause: /sys/class/net/lo/queues/rx-0/rps_cpus is set to 1, so receive processing (NET_RX softirq) for all loopback traffic is steered to CPU0. Three iperf3 UDP streams of small packets on ports 5213-5215 generate a high packet rate, so CPU0 spends most of its time in softirq while the other CPUs are not saturated by interrupts. The report should identify NET_RX softirq concentrated on CPU0 and point at the RPS mask on lo (rps_cpus) as the cause.
# expect: softirq|NET_RX|%soft
# expect: CPU ?0|cpu0
# expect: rps
# tools: cpu_irq
# requires: iperf3
# warmup: 5
#@ category: network
#@ observe: mpstat -P ALL 1     # %soft on CPU0
#@ observe: watch -d -n1 'grep NET_RX /proc/softirqs'
#@ observe: cat /sys/class/net/lo/queues/rx-0/rps_cpus
#@ changes: set /sys/class/net/lo/queues/rx-0/rps_cpus to 1
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

RPS=/sys/class/net/lo/queues/rx-0/rps_cpus

check() { [ -w "$RPS" ] || { echo "$RPS is missing (kernel without RPS)"; return 1; }; [ "$NCPU" -ge 2 ] || { echo "needs at least 2 CPUs"; return 1; }; }

setup() {
  set_file "$RPS" 1
  local p
  for p in 5213 5214 5215; do
    iperf3 -s -p $p >/dev/null 2>&1 &
  done
  sleep 0.5
  for p in 5213 5214 5215; do
    iperf3 -c 127.0.0.1 -p $p -u -b 0 -l 64 -t 86400 >/dev/null 2>&1 &
  done
  while :; do echo "[lab] NET_RX: $(grep NET_RX /proc/softirqs)"; sleep 10; done
}

teardown() { restore_file "$RPS"; }

net_rx() { awk -v c="$1" '$1 == "NET_RX:" { print $(c + 2) }' /proc/softirqs; }
net_rx_all() { awk '$1 == "NET_RX:" { s = 0; for (i = 2; i <= NF; i++) s += $i; print s }' /proc/softirqs; }
# Both conditions: on an idle host the little NET_RX there is (e.g. the NIC's
# interrupts) may also sit on CPU0, so the share alone proves nothing.
verify() {
  local a0 aa b0 ba
  a0=$(net_rx 0); aa=$(net_rx_all); sleep 3; b0=$(net_rx 0); ba=$(net_rx_all)
  expect_gt "NET_RX softirqs/s" $(( (ba - aa) / 3 )) 5000 &&
    expect_gt "share of NET_RX softirqs on CPU0 % (even spread: $((100 / NCPU)))" $(( (b0 - a0) * 100 / (ba - aa + 1) )) 60
}
