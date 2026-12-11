# thp

**Question:** what do transparent huge pages change, for random memory access and for page faults?

## Method

`exp-ptrchase` maps a buffer aligned to 2 MiB and calls `madvise(MADV_HUGEPAGE)` or `madvise(MADV_NOHUGEPAGE)` on it. It measures two things:

- **First touch:** the time to write one byte per 4 KiB page of the whole buffer, i.e. the page faults. With huge pages one fault maps 2 MiB (but must zero 2 MiB).
- **Random access:** a pointer chase with one node per cache line, linked in a random cycle, so every load depends on the previous one and usually lands on a different page. The time per load includes TLB misses and page walks; huge pages cover 512 times more memory per TLB entry.

Buffer sizes 64M, 256M and 1G.

`huge_pct` is the share of the buffer actually backed by huge pages: after the first touch, `exp-ptrchase` reads `AnonHugePages` from `/proc/self/smaps_rollup` and divides it by the buffer size (a 256M buffer with `AnonHugePages: 262144 kB` is 100%). It is measured in a separate run with few accesses, since only the faults matter. `MADV_HUGEPAGE` is a request, not a guarantee: each fault needs a free, physically contiguous 2 MiB block, and when there is none and `defrag` does not allow compaction at fault time (`never`, or `defer`), the kernel silently maps 4 KiB pages instead (`thp_fault_fallback` grows in `/proc/vmstat`). Without this column a "huge" row made of small pages would look like THP brings nothing. `run.sh` warns and marks the row "(too few huge pages)" when the huge-page run gets under 50%; check `transparent_hugepage/defrag` and the free 2 MiB blocks in `/proc/buddyinfo` then. The 4k rows use `MADV_NOHUGEPAGE` and should read 0. When compaction is allowed, getting those 2 MiB blocks has its own cost: see the `thp-compaction` scenario.

```bash
./lab exp run thp            # SIZES="64M 256M 1G" REPEAT=5
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-09. A VM shares its host's cache and memory system, so treat these as one data point, not as properties of the CPU. THP `enabled=madvise`.

| buffer | ns per random load, 4k | huge | saving | first touch ms, 4k | huge | huge_pct |
| --- | --- | --- | --- | --- | --- | --- |
| 64M | 93.5 | 72.7 | 22% | 7.6 | 1.0 | 100 |
| 256M | 112.4 | 93.1 | 17% | 36.1 | 5.3 | 100 |
| 1G | 124.7 | 102.0 | 18% | 120.1 | 18.7 | 100 |

Median of 5 runs ([CSV](results/ubuntu2204-20261209-012754.csv)).

- Random access gets about 20 ns (17–22%) faster per load with huge pages at every size: the TLB miss and page walk shrink, the DRAM access stays. In a VM every TLB miss walks two levels of page tables (guest and host), so bare metal may show a smaller gain.
- Faulting the buffer in is 6–7× faster: one fault maps 2 MiB instead of 4 KiB, 512 times fewer faults.
- The flip side is in the `thp-compaction` scenario: when no free 2 MiB block exists, `defrag=always` makes these same faults stall in compaction.

### x86-64: AWS, Skylake-SP (no data)

The experiment ran on an AWS Lightsail instance (Xeon 8175M, 2 vCPU, 412 MB) but got no huge pages at all (`huge_pct` 0 in every run), so its numbers are not a THP comparison and are not kept. The host has `transparent_hugepage/defrag=never`, and its free memory had no 2 MiB blocks left (largest free block 512 KiB in `/proc/buddyinfo`); even with `defrag=madvise` the faults fell back to 4 KiB pages (`thp_fault_fallback` grew, `thp_fault_alloc` stayed 0). `run.sh` now prints a warning and marks the row when fewer than half of the buffer's pages are huge.

### x86-64: AWS, AMD Zen 2

AWS EC2 c5a.xlarge: AMD EPYC 7R32 (Zen 2), 4 vCPU = 2 cores × 2 SMT threads, 7.6 GB, Ubuntu 26.04, kernel 7.0.0-1021-aws, 2026-12-09. Idle apart from the experiment. THP `enabled=madvise`, `defrag=madvise`.

| buffer | ns per random load, 4k | huge | saving | first touch ms, 4k | huge | huge_pct |
| --- | --- | --- | --- | --- | --- | --- |
| 64M | 114.8 | 98.5 | 14% | 28.2 | 4.5 | 100 |
| 256M | 125.5 | 105.2 | 16% | 110.7 | 17.7 | 100 |
| 1G | 134.2 | 107.5 | 20% | 437.1 | 69.4 | 100 |

Median of 5 runs ([CSV](results/ip-172-31-47-82-20261209-050731.csv)).

- Same picture as on Apple silicon: huge pages save 14–20% per random load, more as the buffer grows (more TLB misses to save), and fault the buffer in 6× faster.
- Faulting is much slower here than on the Apple-silicon VM for 4k pages (437 vs 120 ms for 1 GiB), so on this host the fault-time saving is worth more in absolute terms.
