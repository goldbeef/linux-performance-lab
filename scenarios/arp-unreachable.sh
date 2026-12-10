# description: Unreachable next hop: UDP syslog sent to an unused address on the local subnet (no ARP reply)
# symptom: This host sends logs to the syslog server {dead_ip} (UDP 514); the other side says it receives nothing, and the application reports no errors
# root_cause: {dead_ip} is on the local subnet but no host answers ARP for it, so every datagram is dropped on this host while waiting for neighbour resolution (NEIGH_FAILED / NEIGH_QUEUEFULL, arp_cache unresolved_discards growing); nothing leaves the NIC. The report should name the failed ARP/neighbour resolution.
# expect: ARP|NEIGH|neighbou?r
# tools: drop_reasons|net_drops
# requires: ip ping
# warmup: 3
#@ category: network
#@ observe: ip neigh | grep -E 'FAILED|INCOMPLETE'
#@ observe: cat /proc/net/stat/arp_cache     # unresolved_discards (hex, per CPU)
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
  # bash's /dev/udp: one small datagram every 10 ms, errors ignored like a fire-and-forget logger.
  while :; do echo "lab syslog line $(date +%s)" > "/dev/udp/$ip/514" 2>/dev/null; sleep 0.01; done
}

teardown() { :; }

# unresolved_discards: packets dropped while waiting for ARP, summed over CPUs (hex).
arp_discards() {
  local s=0 v
  for v in $(awk 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == "unresolved_discards") c = i; next } c { print $c }' /proc/net/stat/arp_cache); do
    s=$((s + 16#$v))
  done
  echo "$s"
}
verify() { expect_gt "ARP unresolved discards in 3s" "$(delta 3 arp_discards)" 10; }
