# question: How does network latency (RTT) change TCP and UDP throughput?
# RTTS (default "0 1 5 10 25 50 100") ms are added with netem on lo; socket
# buffers stay at their defaults (TCP autotuning). For the run lo's MTU is
# set to 1500 so TCP segments and slow start look like a real network (lo's
# 65536 would put 640 KB in the initial window), and netem's queue is made
# large enough that it only delays and never drops. Both are restored.
#   tcp bulk            one iperf3 stream for SECS: steady state is capped at
#                       about tcp_rmem max / RTT
#   tcp bulk, LOSS% loss  the same with random loss (default 0.1%, both
#                       directions): Mathis estimate 1.22 * MSS / (RTT * sqrt(p))
#   tcp fetch SIZE      a new connection that fetches SIZE (64K, 1M, 16M):
#                       handshake plus slow start, time to the last byte
#   udp RATE            iperf3 UDP at UDP_RATE (default 500M): no window
. "${LAB_ROOT:?}/lib/exp.sh"
. "$LAB_ROOT/lib/scenario.sh"
command -v iperf3 >/dev/null || exp_die "needs iperf3"
command -v python3 >/dev/null || exp_die "needs python3"
[ "$(id -u)" = 0 ] || exp_die "needs root (tc, lo MTU)"
SECS=${SECS:-5}
RTTS=${RTTS:-"0 1 5 10 25 50 100"}
LOSS=${LOSS:-0.1}
UDP_RATE=${UDP_RATE:-500M}
FETCH=${FETCH:-"64K 1M 16M"}
PORT=19660 FPORT=19661
PIDF=$LAB_STATE/exp-lat-iperf3.pid
OUT=$LAB_STATE/exp-lat-iperf3.json
MTU0=$(cat /sys/class/net/lo/mtu)
tc qdisc show dev lo | grep -qv -e noqueue -e '^$' && exp_die "lo already has a qdisc: $(tc qdisc show dev lo)"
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
}
trap cleanup EXIT
ip link set lo mtu 1500 || exp_die "cannot set lo mtu"
set_sysctl net.core.netdev_max_backlog 30000 || exp_die "cannot set netdev_max_backlog"
set_sysctl net.ipv4.tcp_no_metrics_save 1 || exp_die "cannot set tcp_no_metrics_save"
if [ -n "$TSO0" ]; then ethtool -K lo tso off gso off gro off || exp_die "cannot turn off offloads on lo"
else echo "  ethtool not found: lo keeps GSO, so netem loss and rate apply per 64 KB packet"; fi
iperf3 -s -p $PORT -D -I "$PIDF" >/dev/null 2>&1 || exp_die "cannot start iperf3 server on port $PORT"
sleep 0.5

RMEM_MAX=$(sysctl -n net.ipv4.tcp_rmem | awk '{ print $3 }')
MSS=1448
exp_init latency-throughput "test,rtt_ms,loss_pct,mbit_s_median,mbit_s_min,mbit_s_max,ceiling_mbit_s,time_ms,tcp_retransmits,udp_lost_pct"
sed -i "1a # lo mtu 1500, offloads off, netdev_max_backlog 30000, tcp_no_metrics_save 1 for the run; tcp_rmem $(sysctl -n net.ipv4.tcp_rmem | xargs), tcp_wmem $(sysctl -n net.ipv4.tcp_wmem | xargs), congestion control $(sysctl -n net.ipv4.tcp_congestion_control), initcwnd 10; $(iperf3 --version | head -1); secs $SECS" "$RESULTS"
echo "  congestion control $(sysctl -n net.ipv4.tcp_congestion_control), tcp_rmem max $RMEM_MAX; lo mtu $MTU0 -> 1500 for the run"

# netem RTT LOSS: delay RTT/2 each way (lo is both directions), optional loss.
netem() {
  local args=(delay "$(awk -v r="$1" 'BEGIN { printf "%gms", r / 2 }')" limit 1000000)
  [ "$2" = 0 ] || args+=(loss "$2%")
  if [ "$1" = 0 ] && [ "$2" = 0 ]; then netem_lo_clear; else netem_lo "${args[@]}" || exp_die "netem failed"; fi
}

# iperf PROTO: one iperf3 run; prints "mbit_s=… retrans=… lost_pct=…".
iperf() {
  local args=(-c 127.0.0.1 -p $PORT -t "$SECS" -J)
  [ "$1" = udp ] && args+=(-u -b "$UDP_RATE" -l 1400)
  [ "$1" = tcp ] && args+=(-O 1)
  iperf3_retry "${args[@]}" || exp_die "iperf3 failed: ${args[*]}: $(cat "$OUT.err"; grep -o '"error":[^}]*' "$OUT")"
  python3 -I -c '
import json, sys
e = json.load(open(sys.argv[1]))["end"]
if "sum_received" in e:
    print("mbit_s=%.1f retrans=%d lost_pct=-" % (e["sum_received"]["bits_per_second"] / 1e6, e["sum_sent"].get("retransmits", 0)))
else:
    u = e["sum"]
    print("mbit_s=%.1f retrans=- lost_pct=%.2f" % (u["bits_per_second"] * (1 - u["lost_percent"] / 100) / 1e6, u["lost_percent"]))' "$OUT"
}

# fetch SIZES REPS: per size, REPS fresh connections that each fetch SIZE
# bytes; prints "SIZE ms1 ms2 ..." (connect to last byte).
fetch() {
  python3 -I -c '
import socket, struct, sys, threading, time
port, sizes, reps = int(sys.argv[1]), [int(s) for s in sys.argv[2].split(",")], int(sys.argv[3])
srv = socket.socket()
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", port)); srv.listen(8)
chunk = memoryview(b"x" * (1 << 20))
def serve():
    while True:
        c, _ = srv.accept()
        hdr = b""
        while len(hdr) < 4: hdr += c.recv(4 - len(hdr))
        n = struct.unpack("!I", hdr)[0]
        while n > 0: n -= c.send(chunk[:min(n, len(chunk))])
        c.close()
threading.Thread(target=serve, daemon=True).start()
for s in sizes:
    ts = []
    for _ in range(reps):
        t0 = time.perf_counter()
        c = socket.create_connection(("127.0.0.1", port))
        c.sendall(struct.pack("!I", s))
        got = 0
        while got < s:
            d = c.recv(1 << 20)
            if not d: break
            got += len(d)
        ts.append((time.perf_counter() - t0) * 1000)
        c.close()
    print(s, " ".join("%.3f" % t for t in ts))' "$FPORT" "$1" "$2"
}

# point TEST RTT LOSS CEIL: REPEAT iperf3 runs, one row.
point() {
  local proto=${1%% *} lines=() i m med
  for i in $(seq "$REPEAT"); do l=$(iperf "$proto"); [ -n "$l" ] || exp_die "no result: $1 rtt=$2"; lines+=("$l"); done
  m=$(stats $(for l in "${lines[@]}"; do kv mbit_s <<< "$l"; done))
  med=$(for l in "${lines[@]}"; do printf '%s\t%s\n' "$(kv mbit_s <<< "$l")" "$l"; done | sort -g |
    sed -n "$(( (${#lines[@]} + 1) / 2 ))p" | cut -f2-)
  echo "  $1 rtt=${2}ms loss=$3% -> $m Mbit/s (ceiling $4), retrans $(kv retrans <<< "$med"), lost $(kv lost_pct <<< "$med")%" >&2
  row "$1,$2,$3,$m,$4,-,$(kv retrans <<< "$med"),$(kv lost_pct <<< "$med")"
}

sizes=$(for s in $FETCH; do numfmt --from=iec "$s"; done | paste -sd,)
for rtt in $RTTS; do
  ceil=-; mathis=-
  if [ "$rtt" != 0 ]; then
    ceil=$(awk -v w="$RMEM_MAX" -v r="$rtt" 'BEGIN { printf "%.0f", w * 8 / (r / 1000) / 1e6 }')
    mathis=$(awk -v m=$MSS -v r="$rtt" -v p="$LOSS" 'BEGIN { printf "%.0f", 1.22 * m * 8 / ((r / 1000) * sqrt(p / 100)) / 1e6 }')
  fi
  netem "$rtt" 0
  point "tcp bulk" "$rtt" 0 "$ceil"
  point "udp $UDP_RATE" "$rtt" 0 -
  while read -r size times; do
    # shellcheck disable=SC2086
    t=$(stats $times); IFS=, read -r tmed tmin tmax <<< "$t"
    mbit() { awk -v s="$size" -v t="$1" 'BEGIN { printf "%.1f", s * 8 / (t / 1000) / 1e6 }'; }
    label="tcp fetch $(numfmt --to=iec "$size")"
    echo "  $label rtt=${rtt}ms -> $tmed ms (min $tmin, max $tmax), $(mbit "$tmed") Mbit/s" >&2
    row "$label,$rtt,0,$(mbit "$tmed"),$(mbit "$tmax"),$(mbit "$tmin"),-,$tmed,-,-"
  done < <(fetch "$sizes" "$REPEAT")
  netem "$rtt" "$LOSS"
  point "tcp bulk" "$rtt" "$LOSS" "$mathis"
done
exp_table
