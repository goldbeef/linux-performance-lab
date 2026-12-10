# description: Firewall drops SYNs at random: iptables statistic drops 30% of SYNs to tcp/18081
# symptom: Connecting to the local HTTP service (127.0.0.1:18081) sometimes takes more than a second
# root_cause: An iptables rule in INPUT drops 30% of SYNs to tcp/18081 (-m statistic --mode random --probability 0.3 -j DROP); dropped SYNs are retransmitted after the 1 s initial RTO, so those connects take over a second while the others are fast. The report should name the iptables DROP rule on port 18081.
# expect: iptables|firewall|NETFILTER|DROP rule|statistic
# expect: 18081
# requires: iptables
# warmup: 4
#@ category: network
#@ observe: iptables -L INPUT -v -n | grep 18081     # pkts of the DROP rule
#@ observe: nstat -az TcpExtTCPSynRetrans
#@ changes: add an iptables INPUT rule (comment "lab-syndrop") that drops 30% of SYNs to tcp/18081
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

RULE=(INPUT -p tcp --dport 18081 --syn -m statistic --mode random --probability 0.3 -m comment --comment lab-syndrop -j DROP)

setup() {
  local b; b=$(lab_bin sockdemo) || return 1
  iptables -I "${RULE[@]}" || return 1
  "$b" server -p 18081 &
  sleep 0.5
  # Short connections, paced: p99/max show the 1 s SYN retransmit.
  "$b" client -p 18081 -c 4 -m crr -i 20
}

teardown() { while iptables -D "${RULE[@]}" 2>/dev/null; do :; done; true; }

drop_pkts() { iptables -L INPUT -v -x -n | awk '/lab-syndrop/ { s += $1 } END { print s + 0 }'; }
verify() { expect_gt "SYNs dropped by the rule in 3s" "$(delta 3 drop_pkts)" 5; }
