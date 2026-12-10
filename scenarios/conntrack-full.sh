# description: Conntrack table full: nf_conntrack_max=256 while clients open short connections over lo
# symptom: New connections to a local service on port 19504 randomly hang for seconds or time out; established connections are fine
# root_cause: Connection tracking is active for loopback traffic (an iptables conntrack rule) and net.netfilter.nf_conntrack_max is lowered to 256. Short connections to 127.0.0.1:19504 each leave a conntrack entry (TIME_WAIT for 120 s), the table stays full, and the kernel drops packets of new connections ("nf_conntrack: table full, dropping packet", conntrack -S drop growing), so clients wait for SYN retransmissions. The report should name the conntrack table being full (nf_conntrack_max).
# expect: conntrack
# expect: table full|nf_conntrack_max|full|exhaust|limit|drop
# requires: iptables conntrack
# warmup: 6
#@ category: network
#@ observe: sysctl net.netfilter.nf_conntrack_count net.netfilter.nf_conntrack_max
#@ observe: conntrack -S | head -2      # drop=
#@ observe: dmesg | grep -i conntrack | tail -3
#@ changes: load nf_conntrack; set net.netfilter.nf_conntrack_max=256; add iptables rules (comment "lab-conntrack") that track only loopback traffic
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

# table | chain | match: each rule is added with -I and removed with -D.
RULES=(
  "raw|PREROUTING|! -i lo -j CT --notrack -m comment --comment lab-conntrack"
  "raw|OUTPUT|! -o lo -j CT --notrack -m comment --comment lab-conntrack"
  "filter|INPUT|-i lo -m conntrack --ctstate NEW,ESTABLISHED,RELATED -j ACCEPT -m comment --comment lab-conntrack"
)

rule() {  # rule -I|-D "table|chain|match"
  local t c m
  IFS='|' read -r t c m <<< "$2"
  # shellcheck disable=SC2086
  iptables -t "$t" "$1" "$c" $m
}

setup() {
  local b r; b=$(lab_bin sockdemo) || return 1
  modprobe nf_conntrack || return 1
  # Only loopback is tracked, so a full table cannot cut off SSH to this host.
  for r in "${RULES[@]}"; do rule -I "$r" || return 1; done
  set_sysctl net.netfilter.nf_conntrack_max 256
  "$b" server -p 19504 &
  sleep 0.5
  "$b" client -p 19504 -c 8
}

# Restore the limit first so new connections work again even if a delete fails.
teardown() {
  local r i
  restore_sysctl net.netfilter.nf_conntrack_max
  for r in "${RULES[@]}"; do
    for i in 1 2 3 4 5; do rule -D "$r" 2>/dev/null || break; done
  done
  true
}

ct_drops() { conntrack -S 2>/dev/null | grep -o ' drop=[0-9]*' | awk -F= '{ s += $2 } END { print s + 0 }'; }
verify() {
  echo "info nf_conntrack_count = $(cat /proc/sys/net/netfilter/nf_conntrack_count) of $(cat /proc/sys/net/netfilter/nf_conntrack_max)"
  expect_gt "conntrack drops in 3s" "$(delta 3 ct_drops)" 0
}
