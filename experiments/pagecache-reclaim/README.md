# pagecache-reclaim

**Question:** once page cache fills memory, how much slower does getting new memory become?

## Method

Everything runs in a cgroup with `memory.max=512M`, so the result does not depend on how much RAM the host has.

- `exp-alloclat` maps 64 MiB of anonymous memory, touches every page and unmaps it, 200 times, and reports the time per round.
- **Idle cgroup:** nothing else runs in the cgroup, so the cgroup has free room and the pages come straight from the free lists.
- **Page cache full:** a reader keeps streaming a 1 GiB file through the same cgroup, so the cgroup is always at its limit with page cache. Every allocation has to reclaim cache first (memcg direct reclaim), which is counted as `pgscan_direct` in the cgroup's `memory.stat`.

Each condition runs 5 times; the table shows the median, min and max of the per-run p50 and p99, plus direct-reclaim scans per run.

```bash
sudo ./lab exp run pagecache-reclaim
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-09. A VM shares its host's cache and memory system, so treat these as one data point, not as properties of the CPU.

| condition | p50 ms per 64 MiB | p99 ms | pages scanned by direct reclaim per run |
| --- | --- | --- | --- |
| idle cgroup | 9.8 | 14.9 | 0 |
| page cache full (reader running) | 13.9 | 15.8 | 894,190 |

Median of 5 runs of 200 rounds ([CSV](results/ubuntu2204-20261209-012908.csv)).

- With the cgroup full of page cache, getting 64 MiB takes 42% longer at the median (9.8 → 13.9 ms, about 0.25 µs more per 4 KiB page); every round reclaims its own memory (0.9 M pages scanned per run, against none when idle).
- The tail barely moves (p99 14.9 → 15.8 ms): clean page cache is cheap to drop, so reclaim adds a steady cost rather than stalls. Dirty pages, swap-backed memory or a slow disk behind the cache would change that; the `dirty-writeback-stall` and `memory-pressure` scenarios show those cases.
- Part of the slowdown is CPU contention with the reader in the same small VM, not reclaim alone. Pinning the reader and the probe to different CPUs would separate the two.

### x86-64: AWS, AMD Zen 2

AWS EC2 c5a.xlarge: AMD EPYC 7R32 (Zen 2), 4 vCPU = 2 cores × 2 SMT threads, 7.6 GB, Ubuntu 26.04, kernel 7.0.0-1021-aws, 2026-12-09. Idle apart from the experiment.

| condition | p50 ms per 64 MiB | p99 ms | pages scanned by direct reclaim per run |
| --- | --- | --- | --- |
| idle cgroup | 33.8 | 34.7 | 0 |
| page cache full (reader running) | 34.1 | 35.4 | 221,580 |

Median of 5 runs of 200 rounds ([CSV](results/ip-172-31-47-82-20261209-050917.csv)).

- **No measurable slowdown** (+1% at p50, +2% at p99), although every run reclaims about 220 k pages directly.
- Reclaiming clean page cache is cheap next to faulting and zeroing the new pages (33.8 ms per 64 MiB, ~2 µs per page).
- So the 42% measured on the Apple-silicon VM is not explained by reclaim alone. That VM also has 4 vCPUs, but they and the reader's disk IO share one laptop with the host OS; contention there is the likelier cause. Not verified: pinning the reader and the probe to separate CPUs on the VM would tell.
