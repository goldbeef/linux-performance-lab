# numa

**Question:** how much slower is memory on the other NUMA node?

## Method

The CPU is pinned to node 0 with `numactl --cpunodebind=0`, and memory is bound to each node in turn with `--membind`. `exp-ptrchase` measures the latency of a dependent random load (1 GiB buffer, 4 KiB pages) and sequential read bandwidth (`-b`). The local/remote ratio is the result.

The experiment needs a host with at least 2 NUMA nodes (`ls /sys/devices/system/node`); elsewhere it prints `skip:`. Intel MLC is the usual tool for this on x86 servers; this version also runs on arm64.

```bash
./lab exp run numa
```

## Results

No data yet: the test VM has a single NUMA node.
