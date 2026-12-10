# description: Unreachable next hop: UDP syslog sent to an unused address on the local subnet (no ARP reply)
# symptom: This host sends logs to the syslog server {dead_ip} (UDP 514); the other side says it receives nothing, and the application reports no errors
# root_cause: {dead_ip} is on the local subnet but no host answers ARP for it, so every datagram is dropped on this host while waiting for neighbour resolution (drop reasons NEIGH_FAILED / NEIGH_QUEUEFULL; arp_cache res_failed grows every 3 s, the neighbour entry stays INCOMPLETE/FAILED); nothing leaves the NIC. The report should name the failed ARP/neighbour resolution.
# expect: ARP|NEIGH|neighbou?r
# tools: drop_reasons|net_drops
# requires: ip ping
# warmup: 3
#@ category: network
#@ observe: ip neigh | grep -E 'FAILED|INCOMPLETE'
#@ observe: cat /proc/net/stat/arp_cache     # res_failed, unresolved_discards (hex, per CPU)
#@ changes: send small UDP datagrams to an unused address on the local subnet (port 514)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

# The default route's interface and its IPv4 prefix, e.g. "eth0 10.0.2.15/24".
_subnet() {
  local ifc; ifc=$(ip -4 route show default | awk '{ print $5; exit }')
  [ -n "$ifc" ] && echo "$ifc $(ip -4 -o addr show dev "$ifc" | awk '{ print $4; exit }')"
}

# dead_ip: the first of .250, .249 ... .240 in the local subnet that does not
# answer ARP (and is not this host). Checking first matters: a real host there
# would receive the traffic and the fault would not happen.
dead_ip() {
  local ifc cidr base ip i
  read -r ifc cidr <<< "$(_subnet)"
  [ -n "${cidr:-}" ] || return 1
  base=$(echo "${cidr%/*}" | cut -d. -f1-3)
  for i in $(seq 250 -1 240); do
    ip=$base.$i
    [ "$ip" = "${cidr%/*}" ] && continue
    ip neigh show "$ip" dev "$ifc" | grep -qE 'REACHABLE|STALE|DELAY|PERMANENT' && continue
    ping -c 1 -W 1 -I "$ifc" "$ip" >/dev/null 2>&1 && continue
    echo "$ip"; return 0
  done
  return 1
}

check() {
  local s; s=$(_subnet)
  [ -n "$s" ] || { echo "no IPv4 default route"; return 1; }
  [ "${s##*/}" -le 30 ] || { echo "the default interface has no shared subnet (${s#* })"; return 1; }
}

setup() {
  local ip; ip=$(dead_ip) || { log "no unused address found in the local subnet"; return 1; }
  log "sending to $ip:514 (no ARP reply)"
  mkdir -p "$LAB_STATE"; echo "$ip" > "$LAB_STATE/arp-target"
  # bash's /dev/udp: one small datagram every 10 ms, errors ignored like a fire-and-forget logger.
  while :; do echo "lab syslog line $(date +%s)" > "/dev/udp/$ip/514" 2>/dev/null; sleep 0.01; done
}

teardown() { rm -f "$LAB_STATE/arp-target"; }

# arp_stat COLUMN: a /proc/net/stat/arp_cache column summed over CPUs (hex).
arp_stat() {
  local s=0 v
  for v in $(awk -v k="$1" 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == k) c = i; next } c { print $c }' /proc/net/stat/arp_cache); do
    s=$((s + 16#$v))
  done
  echo "$s"
}

# Each resolution gives up after 3 s (mcast_solicit 3 x retrans_time 1 s), so a
# 10 s window sees about 3 failures. unresolved_discards only counts packets
# dropped from a full queue: how soon the queue fills depends on the NIC's
# buffer sizes (often on a VirtualBox NIC, rarely within 3 s on an EC2 Xen
# NIC), so it is shown but not checked.
verify() {
  local ip f0 d0 f1 d1
  ip=$(cat "$LAB_STATE/arp-target" 2>/dev/null)
  f0=$(arp_stat res_failed); d0=$(arp_stat unresolved_discards)
  sleep 10
  f1=$(arp_stat res_failed); d1=$(arp_stat unresolved_discards)
  echo "info target $ip: $(ip neigh show "$ip" 2>/dev/null | awk '{ print $NF }'); unresolved discards in 10s = $((d1 - d0))"
  expect_gt "failed ARP resolutions in 10s" $((f1 - f0)) 1 &&
    expect_gt "target neighbour INCOMPLETE or FAILED (1 = yes)" "$(ip neigh show "$ip" | grep -cE 'INCOMPLETE|FAILED')" 0
}
