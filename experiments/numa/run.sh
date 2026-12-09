# question: How much slower is memory on the other NUMA node?
# CPU pinned to node 0, memory bound to each node in turn: random pointer
# chase (latency) and sequential reads (bandwidth).
. "${LAB_ROOT:?}/lib/exp.sh"
B=$LAB_BIN/exp-ptrchase
[ -x "$B" ] || exp_die "build first: make -C $LAB_ROOT"
command -v numactl >/dev/null || exp_skip "numactl is not installed"
nodes=$(ls -d /sys/devices/system/node/node[0-9]* 2>/dev/null | wc -l)
[ "$nodes" -ge 2 ] || exp_skip "this host has $nodes NUMA node(s); the experiment needs at least 2"
SIZE=${SIZE:-1G}

exp_init numa "cpu_node,mem_node,ns_per_access_median,ns_min,ns_max,read_gbps_median,gbps_min,gbps_max"
for node in $(seq 0 $((nodes - 1))); do
  ns() { numactl --cpunodebind=0 --membind="$node" "$B" -s "$SIZE" -N | kv ns; }
  bw() { numactl --cpunodebind=0 --membind="$node" "$B" -s "$SIZE" -N -b | kv read_gbps; }
  r=$(measure "$REPEAT" ns); b=$(measure "$REPEAT" bw)
  echo "  cpu node 0, memory node $node -> ns $r, GB/s $b" >&2
  row "0,$node,$r,$b"
done
exp_table
