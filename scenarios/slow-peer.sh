# description: One slow service: 30ms added only to packets for 127.0.0.1:19100; 19200 is normal
# symptom: The gateway's calls to the order service (127.0.0.1:19100) are always tens of milliseconds slow, while calls to the user service (127.0.0.1:19200) are fast; both services run on this host and the CPU is idle
# root_cause: A prio qdisc on lo with a u32 filter sends packets to dport 19100 into a netem band adding 30 ms; only the orders service path has ~30 ms RTT while 19200 stays sub-millisecond. The report should name the netem delay applied to port 19100 (tc filter/qdisc on lo).
# expect: netem|tc |qdisc|u32|filter
# expect: 19100
# tools: tcp_conn|net_drops
# requires: tc
# warmup: 3
#@ category: network
#@ observe: ss -ti dst 127.0.0.1:19100    # rtt: ~30 ms
#@ observe: ss -ti dst 127.0.0.1:19200    # rtt: < 1 ms
#@ observe: tc -s filter show dev lo
#@ changes: replace lo's root qdisc with prio + netem (delay 30ms) for dport 19100, removed afterwards
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup() {
  local b; b=$(lab_bin sockdemo) || return 1
  if tc qdisc show dev lo | grep -qv -e noqueue -e '^$'; then
    log "lo already has a qdisc: $(tc qdisc show dev lo); refusing to replace it"; return 1
  fi
  modprobe sch_netem 2>/dev/null
  tc qdisc add dev lo root handle 1: prio || return 1
  tc qdisc add dev lo parent 1:3 handle 30: netem delay 30ms || return 1
  tc filter add dev lo protocol ip parent 1:0 prio 1 u32 match ip dport 19100 0xffff flowid 1:3 || return 1
  "$b" server -p 19100 &
  "$b" server -p 19200 &
  sleep 0.5
  # Persistent connections, one request every 50 ms: the orders path shows ~30 ms, users ~0.
  "$b" client -p 19100 -c 3 -m rr -i 50 | sed -u 's/^/[orders 19100] /' &
  "$b" client -p 19200 -c 3 -m rr -i 50 | sed -u 's/^/[users 19200] /'
}

teardown() { tc qdisc show dev lo | grep -q 'qdisc prio 1:' && tc qdisc del dev lo root 2>/dev/null; true; }

# max_rtt PORT: the largest smoothed RTT (ms) of client sockets to 127.0.0.1:PORT.
max_rtt() { local r; r=$(ss -tin dst "127.0.0.1:$1" | grep -o ' rtt:[0-9.]*' | cut -d: -f2 | sort -n | tail -1 | cut -d. -f1); echo "${r:-0}"; }
conns() { ss -tn state established dst "127.0.0.1:$1" | tail -n +2 | wc -l; }
verify() {
  # Without connections max_rtt reads 0, which would pass the :19200 check.
  expect_gt "connections to :19200" "$(conns 19200)" 0 &&
    expect_gt "RTT to :19100 ms" "$(max_rtt 19100)" 20 &&
    expect_gt "30 minus RTT to :19200 ms (needs < 5)" $((30 - $(max_rtt 19200))) 25
}
