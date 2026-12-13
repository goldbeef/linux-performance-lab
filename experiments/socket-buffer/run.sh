# question: How much do TCP and UDP socket buffer sizes limit throughput?
# iperf3 over lo, buffer sizes BUFS (default "16K 64K 256K 1M 4M") set with
# -w (SO_SNDBUF and SO_RCVBUF on both ends), plus the default (no -w):
#   TCP  at RTTS (default "0 10 50") ms, added with netem on lo; without -w
#        the kernel autotunes within tcp_rmem/tcp_wmem. A TCP sender can have
#        at most one window in flight, so throughput <= window / RTT.
#        One more row per RTT: with net.core.rmem_max/wmem_max at their
#        defaults, setsockopt(4M) is silently capped at 2 x rmem_max; the
#        row measures that size (iperf3 -w refuses a buffer it cannot get).
#   UDP  at UDP_RATE (default 2G) on plain lo: no window, so the buffer only
#        absorbs bursts the receiver cannot drain at once; what does not fit
#        is dropped (the loss column).
# For the run net.core.rmem_max and wmem_max are raised to 16M so -w gets
# what it asks for; they, and lo's qdisc, are restored at the end.
# SECS (default 5) per iperf3 run.
. "${LAB_ROOT:?}/lib/exp.sh"
. "$LAB_ROOT/lib/scenario.sh"
command -v iperf3 >/dev/null || exp_die "needs iperf3"
command -v python3 >/dev/null || exp_die "needs python3 (to read iperf3's JSON)"
[ "$(id -u)" = 0 ] || exp_die "needs root (sysctl, tc)"
SECS=${SECS:-5}
RTTS=${RTTS:-"0 10 50"}
BUFS=${BUFS:-"16K 64K 256K 1M 4M"}
UDP_RATE=${UDP_RATE:-2G}
PORT=19650
PIDF=$LAB_STATE/exp-iperf3.pid
OUT=$LAB_STATE/exp-iperf3.json
netem_added=""
cleanup() {
  [ -s "$PIDF" ] && kill "$(cat "$PIDF")" 2>/dev/null
  rm -f "$PIDF" "$OUT" "$OUT.err"
  [ -z "$netem_added" ] || netem_lo_clear
  restore_sysctl net.core.rmem_max; restore_sysctl net.core.wmem_max
}
trap cleanup EXIT

DEF_RMEM=$(sysctl -n net.core.rmem_max) DEF_WMEM=$(sysctl -n net.core.wmem_max)
raise_max() { set_sysctl net.core.rmem_max 16777216; set_sysctl net.core.wmem_max 16777216; }
raise_max
iperf3 -s -p $PORT -D -I "$PIDF" >/dev/null 2>&1 || exp_die "cannot start iperf3 server on port $PORT"
sleep 0.5

exp_init socket-buffer "proto,rtt_ms,buffer,mbit_s_median,mbit_s_min,mbit_s_max,window_limit_mbit_s,sndbuf_kb,rcvbuf_kb,tcp_retransmits,udp_lost_pct"
sed -i "1a # defaults: rmem_max $DEF_RMEM, wmem_max $DEF_WMEM, rmem_default $(sysctl -n net.core.rmem_default), tcp_rmem $(sysctl -n net.ipv4.tcp_rmem | xargs), tcp_wmem $(sysctl -n net.ipv4.tcp_wmem | xargs); $(iperf3 --version | head -1); secs $SECS; udp rate $UDP_RATE" "$RESULTS"
echo "  defaults: rmem_max=$DEF_RMEM wmem_max=$DEF_WMEM tcp_rmem='$(sysctl -n net.ipv4.tcp_rmem | xargs)' (raised to 16M for the run)"

# run PROTO BUF: one iperf3 run; prints "mbit_s=… sndbuf_kb=… rcvbuf_kb=… retrans=… lost_pct=…".
run() {
  local args=(-c 127.0.0.1 -p $PORT -t "$SECS" -J)
  [ "$2" = default ] || args+=(-w "$2")
  [ "$1" = udp ] && args+=(-u -b "$UDP_RATE" -l 1400)
  iperf3_retry "${args[@]}" || exp_die "iperf3 failed: $*: $(cat "$OUT.err"; grep -o '"error":[^}]*' "$OUT")"
  python3 -I -c '
import json, sys
j = json.load(open(sys.argv[1]))
s, e = j["start"], j["end"]
snd, rcv = s.get("sndbuf_actual", 0) / 1024, s.get("rcvbuf_actual", 0) / 1024
if "sum_received" in e:   # TCP
    print("mbit_s=%.0f sndbuf_kb=%.0f rcvbuf_kb=%.0f retrans=%d lost_pct=-" % (
        e["sum_received"]["bits_per_second"] / 1e6, snd, rcv, e["sum_sent"].get("retransmits", 0)))
else:                     # UDP: what arrived
    u = e["sum"]
    print("mbit_s=%.0f sndbuf_kb=%.0f rcvbuf_kb=%.0f retrans=- lost_pct=%.1f" % (
        u["bits_per_second"] * (1 - u["lost_percent"] / 100) / 1e6, snd, rcv, u["lost_percent"]))' "$OUT"
}

# point PROTO RTT LABEL BUF: REPEAT runs, one row.
point() {
  local proto=$1 rtt=$2 label=$3 buf=$4 lines=() i m med lim c=()
  for i in $(seq "$REPEAT"); do l=$(run "$proto" "$buf"); [ -n "$l" ] || exp_die "no result: $proto $label"; lines+=("$l"); done
  m=$(stats $(for l in "${lines[@]}"; do kv mbit_s <<< "$l"; done))
  med=$(for l in "${lines[@]}"; do printf '%s\t%s\n' "$(kv mbit_s <<< "$l")" "$l"; done | sort -g |
    sed -n "$(( (${#lines[@]} + 1) / 2 ))p" | cut -f2-)
  for f in sndbuf_kb rcvbuf_kb retrans lost_pct; do c+=("$(kv $f <<< "$med")"); done
  lim=-
  if [ "$proto" = tcp ] && [ "$rtt" != 0 ] && [ "$buf" != default ]; then
    local bytes; bytes=$(numfmt --from=iec "$buf")
    [ "$(sysctl -n net.core.rmem_max)" -ge "$bytes" ] || bytes=$(sysctl -n net.core.rmem_max)   # capped by setsockopt
    lim=$(awk -v b="$bytes" -v r="$rtt" 'BEGIN { printf "%.0f", b * 8 / (r / 1000) / 1e6 }')
  fi
  echo "  $proto rtt=${rtt}ms $label -> $m Mbit/s (window/RTT ${lim}), sndbuf ${c[0]}K rcvbuf ${c[1]}K, retrans ${c[2]}, lost ${c[3]}%" >&2
  row "$proto,$rtt,$label,$m,$lim,$(IFS=,; echo "${c[*]}")"
}

for rtt in $RTTS; do
  if [ "$rtt" = 0 ]; then
    [ -z "$netem_added" ] || { netem_lo_clear; netem_added=""; }
  else
    netem_lo delay "$((rtt / 2))ms" limit 100000 || exp_die "cannot add netem on lo"
    netem_added=1
  fi
  for b in $BUFS; do point tcp "$rtt" "$b" "$b"; done
  point tcp "$rtt" "default (autotuning)" default
  # With the default caps, setsockopt(4M) silently gets 2 x rmem_max (iperf3
  # itself refuses to run when -w is not granted), so measure that size.
  set_sysctl net.core.rmem_max "$DEF_RMEM"; set_sysctl net.core.wmem_max "$DEF_WMEM"
  got=$(python3 -I -c 'import socket; s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20); print(s.getsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF) // 1024)')
  point tcp "$rtt" "4M asked; rmem_max default gives ${got}K" "$DEF_RMEM"
  raise_max
done
[ -z "$netem_added" ] || { netem_lo_clear; netem_added=""; }
for b in $BUFS; do point udp 0 "$b" "$b"; done
point udp 0 "default (rmem_default)" default
exp_table
