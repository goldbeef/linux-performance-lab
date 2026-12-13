# question: How do TCP congestion control algorithms (reno, cubic, bbr) compare across latency, loss, jitter, socket buffer and bottleneck queue?
# One iperf3 stream per run, the algorithm chosen per connection (iperf3 -C,
# TCP_CONGESTION), so the system default is not changed. Network profiles
# are made with netem on lo (lo carries both directions, so delay, loss and
# rate apply to data and ACKs alike); lo's MTU is 1500 for the run.
#   LAN 1ms                    delay 0.5ms each way
#   WAN 50ms                   delay 25ms each way
#   WAN 50ms + 0.1% loss       random loss
#   WAN 50ms + 1% loss
#   WAN 50ms + jitter 5ms      delay 25ms 5ms each way (netem reorders packets)
#   WAN 50ms + 200K buffer     iperf3 -w 200K: the window, not the algorithm, limits
#   100Mbit + shallow queue    the data direction goes through a 100 Mbit/s
#                              bottleneck (tbf) with a 100 KB queue (~8 ms)
#   100Mbit + deep queue       the same with a 5 MB queue (~400 ms: bufferbloat)
# The bottleneck is a tbf after the delay, on data only (to the iperf3 port):
# netem's own rate and limit do not bound its queue (its limit counts packets
# differently), and ACKs must not wait behind data in the same queue.
# Columns: throughput, retransmits, and the sender's mean smoothed RTT: a
# queue the algorithm fills shows up as RTT above the 50 ms base.
# CCS (default "reno cubic bbr"); tcp_bbr is loaded if needed and unloaded
# afterwards. SECS (default 8) per run after 2 s that are not counted.
. "${LAB_ROOT:?}/lib/exp.sh"
. "$LAB_ROOT/lib/scenario.sh"
command -v iperf3 >/dev/null || exp_die "needs iperf3"
command -v python3 >/dev/null || exp_die "needs python3"
[ "$(id -u)" = 0 ] || exp_die "needs root (tc, lo MTU, modprobe)"
SECS=${SECS:-8}
CCS=${CCS:-"reno cubic bbr"}
PORT=19670
PIDF=$LAB_STATE/exp-cc-iperf3.pid
OUT=$LAB_STATE/exp-cc-iperf3.json
AVAIL=/proc/sys/net/ipv4/tcp_available_congestion_control
MTU0=$(cat /sys/class/net/lo/mtu)
tc qdisc show dev lo | grep -qv -e noqueue -e '^$' && exp_die "lo already has a qdisc: $(tc qdisc show dev lo)"
loaded=()
for cc in $CCS; do
  grep -qw "$cc" $AVAIL && continue
  modprobe "tcp_$cc" 2>/dev/null && grep -qw "$cc" $AVAIL && loaded+=("tcp_$cc")
done
# Two host defaults would add effects that are not the network profile, so
# both are changed for the run and restored:
#   net.core.netdev_max_backlog 1000 -> 30000: lo hands each packet netem
#     releases to the per-CPU backlog queue; at 1000 packets an unpaced
#     slow-start burst overflows it and is dropped (seen in
#     /proc/net/softnet_stat), which looks like network loss to TCP.
#   net.ipv4.tcp_no_metrics_save 1: otherwise one connection's ssthresh is
#     cached for 127.0.0.1 and caps slow start of the next one.
# lo hands netem up to 64 KB GSO packets: loss and rate would then apply per
# 64 KB packet, not per segment. Turn segmentation offload off for the run.
offl_get() { ethtool -k lo 2>/dev/null | awk -F': ' -v k="$1" '$1 == k { split($2, a, " "); print a[1] }'; }
TSO0=$(offl_get tcp-segmentation-offload) GSO0=$(offl_get generic-segmentation-offload) GRO0=$(offl_get generic-receive-offload)
cleanup() {
  [ -s "$PIDF" ] && kill "$(cat "$PIDF")" 2>/dev/null
  rm -f "$PIDF" "$OUT" "$OUT.err"
  netem_lo_clear
  ip link set lo mtu "$MTU0"
  restore_sysctl net.core.netdev_max_backlog; restore_sysctl net.ipv4.tcp_no_metrics_save
  [ -z "$TSO0" ] || ethtool -K lo tso "$TSO0" gso "$GSO0" gro "$GRO0" 2>/dev/null
  sleep 0.5
  for m in "${loaded[@]}"; do modprobe -r "$m" 2>/dev/null; done
}
trap cleanup EXIT
ccs=(); for cc in $CCS; do
  if grep -qw "$cc" $AVAIL; then ccs+=("$cc"); else echo "  $cc not available: skipped"; fi
done
[ "${#ccs[@]}" -ge 1 ] || exp_die "none of $CCS is available"
ip link set lo mtu 1500 || exp_die "cannot set lo mtu"
set_sysctl net.core.netdev_max_backlog 30000 || exp_die "cannot set netdev_max_backlog"
set_sysctl net.ipv4.tcp_no_metrics_save 1 || exp_die "cannot set tcp_no_metrics_save"
if [ -n "$TSO0" ]; then ethtool -K lo tso off gso off gro off || exp_die "cannot turn off offloads on lo"
else echo "  ethtool not found: lo keeps GSO, so netem loss and rate apply per 64 KB packet"; fi
iperf3 -s -p $PORT -D -I "$PIDF" >/dev/null 2>&1 || exp_die "cannot start iperf3 server on port $PORT"
sleep 0.5

exp_init tcp-congestion "profile,cc,mbit_s_median,mbit_s_min,mbit_s_max,vs_cubic,retransmits,mean_rtt_ms"
sed -i "1a # algorithms: ${ccs[*]} (system default $(sysctl -n net.ipv4.tcp_congestion_control), unchanged); lo mtu 1500, offloads off, netdev_max_backlog 30000, tcp_no_metrics_save 1 for the run; tcp_rmem $(sysctl -n net.ipv4.tcp_rmem | xargs); $(iperf3 --version | head -1); secs $SECS" "$RESULTS"
echo "  algorithms: ${ccs[*]}${loaded[*]:+ (loaded for this run: ${loaded[*]})}"

profiles=(
  "LAN 1ms|delay 0.5ms|"
  "WAN 50ms|delay 25ms|"
  "WAN 50ms + 0.1% loss|delay 25ms loss 0.1%|"
  "WAN 50ms + 1% loss|delay 25ms loss 1%|"
  "WAN 50ms + jitter 5ms|delay 25ms 5ms|"
  "WAN 50ms + 200K buffer|delay 25ms|-w 200K"
  "100Mbit + shallow queue|delay 25ms||100kb"
  "100Mbit + deep queue|delay 25ms||5mb"
)

# shape NETEM QUEUE: netem NETEM on lo for all traffic; with QUEUE, data to
# the iperf3 port also goes through a 100 Mbit/s tbf holding QUEUE bytes.
shape() {
  # shellcheck disable=SC2086
  if [ -z "$2" ]; then netem_lo_clear; netem_lo $1 limit 1000000; return; fi
  netem_lo_clear
  tc qdisc add dev lo root handle 1: prio bands 2 priomap 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 &&
  tc qdisc add dev lo parent 1:1 handle 10: netem $1 limit 1000000 &&
  tc qdisc add dev lo parent 10:1 handle 11: tbf rate 100mbit burst 64kb limit "$2" &&
  tc qdisc add dev lo parent 1:2 handle 20: netem $1 limit 1000000 &&
  tc filter add dev lo parent 1: protocol ip u32 match ip dport $PORT 0xffff flowid 1:1
}

# run CC EXTRA: one iperf3 run; prints "mbit_s=… retrans=… rtt_ms=…".
run() {
  # shellcheck disable=SC2086
  iperf3_retry -c 127.0.0.1 -p $PORT -t "$SECS" -O 2 -C "$1" $2 -J || exp_die "iperf3 failed: -C $1 $2: $(cat "$OUT.err"; grep -o '"error":[^}]*' "$OUT")"
  python3 -I -c '
import json, sys
e = json.load(open(sys.argv[1]))["end"]
s = e["streams"][0]["sender"]
print("mbit_s=%.1f retrans=%d rtt_ms=%.1f" % (e["sum_received"]["bits_per_second"] / 1e6,
      e["sum_sent"].get("retransmits", 0), s.get("mean_rtt", 0) / 1000))' "$OUT"
}

for p in "${profiles[@]}"; do
  IFS='|' read -r name net extra queue <<< "$p"
  # netem's own queue is made large enough that it never drops
  shape "$net" "$queue" || exp_die "cannot shape lo: $net${queue:+, queue $queue}"
  declare -A med=()
  rows=()
  for cc in "${ccs[@]}"; do
    lines=()
    for i in $(seq "$REPEAT"); do l=$(run "$cc" "$extra"); [ -n "$l" ] || exp_die "no result: $name $cc"; lines+=("$l"); done
    m=$(stats $(for l in "${lines[@]}"; do kv mbit_s <<< "$l"; done))
    mid=$(for l in "${lines[@]}"; do printf '%s\t%s\n' "$(kv mbit_s <<< "$l")" "$l"; done | sort -g |
      sed -n "$(( (${#lines[@]} + 1) / 2 ))p" | cut -f2-)
    med[$cc]=${m%%,*}
    echo "  $name $cc -> $m Mbit/s, retrans $(kv retrans <<< "$mid"), mean RTT $(kv rtt_ms <<< "$mid") ms" >&2
    rows+=("$cc|$m|$(kv retrans <<< "$mid")|$(kv rtt_ms <<< "$mid")")
  done
  for r in "${rows[@]}"; do
    IFS='|' read -r cc m re rt <<< "$r"
    vs=-; [ -n "${med[cubic]:-}" ] && vs=$(awk -v a="${m%%,*}" -v b="${med[cubic]}" 'BEGIN { printf "%.2fx", (b > 0 ? a / b : 0) }')
    row "$name,$cc,$m,$vs,$re,$rt"
  done
  unset med
done
exp_table
