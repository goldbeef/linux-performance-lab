# description: Softirq hot spot: lo's RPS mask sends all receive processing to CPU0
# symptom: Local service traffic has become slow and jittery; one CPU is always busy, and not with any process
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
# The other CPUs are busy too, with the senders and receivers themselves (an
# unthrottled iperf3 stream keeps one CPU busy at each end), but almost none of
# their time is softirq. Fewer streams leave CPUs idle only on large hosts:
# with 2 streams an 8-CPU c3.2xlarge was 25% idle with CPU0 at 72% softirq,
# a 4-CPU VM 5% idle; with 1 stream the VM's CPU0 reached only 7%. iperf3 -b
# pacing of 64-byte packets was too uneven to use.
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

net_rx_all() { awk '$1 == "NET_RX:" { s = 0; for (i = 2; i <= NF; i++) s += $i; print s }' /proc/softirqs; }
# cpu_soft: per CPU, "softirq-ticks total-ticks" from /proc/stat.
cpu_soft() { awk '$1 ~ /^cpu[0-9]+$/ { t = 0; for (i = 2; i <= 9; i++) t += $i; print $8, t }' /proc/stat; }
# Judged by time, not by count: with RPS the sending CPU also runs a short
# NET_RX softirq to hand each batch to CPU0, so on 8 CPUs CPU0 had only 49% of
# the NET_RX count while spending 70% of its time in softirq (others 0-4%).
# The rate check keeps an idle host, whose few NIC interrupts may sit on CPU0,
# from passing.
verify() {
  local aa ba a b cpu0 rest
  aa=$(net_rx_all); a=$(cpu_soft); sleep 3; ba=$(net_rx_all); b=$(cpu_soft)
  read -r cpu0 rest < <(paste <(echo "$a") <(echo "$b") | awk '
    { p = 100 * ($3 - $1) / ($4 - $2 + 1) }
    NR == 1 { c0 = p; next } { s += p; n++ }
    END { printf "%d %d\n", c0, n ? s / n : 0 }')
  expect_gt "NET_RX softirqs/s" $(( (ba - aa) / 3 )) 5000 &&
    expect_gt "CPU0 %soft" "$cpu0" 30 &&
    expect_gt "CPU0 %soft minus 3x the other CPUs' average ($rest)" $(( cpu0 - 3 * rest )) 0
}
