# io-scheduler

**Question:** what does the block I/O scheduler (`none`, `mq-deadline`, `bfq`, `kyber`) change, for throughput, and for latency when small I/O competes with bulk I/O?

## Method

`run.sh` finds the disk under `DIR` (from a partition to its disk; through LVM or dm-crypt to the disk below). It then runs three fio tests under each scheduler the disk offers. `bfq` and `kyber` are loaded with `modprobe` if they are missing. All I/O is `O_DIRECT` with libaio, so the page cache stays out of it.

| test | jobs | what it shows |
| --- | --- | --- |
| alone | 4k random reads, queue depth 32 | the scheduler's own overhead at high IOPS |
| vs seq read | a probe (4k random reads, queue depth 1) next to a bulk reader (1M sequential reads, queue depth 16) | how long a small request waits behind bulk reads |
| vs seq write | the same probe next to a bulk writer (1M sequential writes, queue depth 16) | the same, behind bulk writes |

The probe stands for a latency-sensitive service (a database lookup), the bulk job for a backup or a log shipper on the same disk.

- **Key metric:** IOPS for `alone`; the probe's p99 latency for the other two tests. `REPEAT` runs per point, median shown.
- **Restored at the end:** the original scheduler is selected again, and modules the run loaded are unloaded.
- **Tuning:** `SIZE` (default 1G) per test file, `RUNTIME` (default 5) seconds per test.

```bash
sudo ./lab exp run io-scheduler
sudo DIR=/mnt/data ./lab exp run io-scheduler    # test another disk
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-13. The disk is VirtualBox's emulated SATA disk (`sda`, `nr_requests` 1024, original scheduler `none`). Behind it is a disk image on the Mac's SSD, which the host caches; see [disk-fio](../disk-fio/) for its basic speed.

### Alone: 4k random reads, queue depth 32

| scheduler | IOPS | p50 µs | p99 µs |
| --- | --- | --- | --- |
| none | 31108 | 881 | 3293 |
| mq-deadline | 34386 | 815 | 3326 |
| bfq | 25229 | 987 | 6455 |
| kyber | 34993 | 831 | 1565 |

### A 4k probe next to bulk I/O

| bulk job | scheduler | probe IOPS | probe p50 µs | probe p99 µs | bulk MB/s |
| --- | --- | --- | --- | --- | --- |
| 1M seq read | none | 115 | 7832 | 29229 | 970 |
| 1M seq read | mq-deadline | 117 | 7438 | 33161 | 1051 |
| 1M seq read | bfq | **851** | **140** | 13304 | 1021 |
| 1M seq read | kyber | 110 | 8585 | 24773 | 1027 |
| 1M seq write | none | 69 | 2089 | 74973 | 465 |
| 1M seq write | mq-deadline | 46 | 23986 | 53215 | 502 |
| 1M seq write | bfq | **2321** | **140** | **469** | 562 |
| 1M seq write | kyber | 60 | 8585 | 61604 | 440 |

Median of 5 runs ([CSV](results/ubuntu2204-20261213-070501.csv), with min/max). Alone, the probe reads in about 150 µs (see disk-fio), so everything above that is waiting.

### Reading the results

- **Alone, the scheduler matters little,** except `bfq`.
  - `none`, `mq-deadline` and `kyber` land within 10% of each other.
  - `bfq` does the most bookkeeping per request (per-process queues and budgets), so it is the slowest and varies most: 25K IOPS, ranging 12K–40K.
  - `kyber` had the best tail (p99 1.6 ms): it limits how many requests it sends to the device at once to keep read latency near its target (`read_lat_nsec`, 2 ms).
- **Under contention, only `bfq` protected the small requests.**
  - With `none`, `mq-deadline` and `kyber`, the probe's request queues behind the bulk job's 16 outstanding 1M requests. Its median latency goes from ~150 µs to 2–24 ms, and it completes only 46–117 reads a second.
  - `mq-deadline` sorts requests and favours reads, but its deadlines (500 ms for reads, 5 s for writes) are far above these delays, so it never steps in.
  - `kyber` throttles by request class (reads, synchronous writes, other). In the read test the probe and the bulk job are both reads, and against the writer it did not help either.
  - `bfq` gives each process its own queue and a share of the disk's time, and briefly waits for a synchronous reader's next request instead of handing the disk to the bulk job. The probe keeps its unloaded latency: p50 140 µs, 7–40× the IOPS of the others.
  - The bulk job lost nothing: 1021 and 562 MB/s, as high as any.
- **`bfq`'s tail is not steady.** Its probe p99 varied between runs from 0.24 to 23 ms (reads) and from 0.22 to 129 ms (writes), against a steadier 20–80 ms for the others. Its medians are far better, but its p99 is the least predictable.

**In short:**
- On a fast SSD with one workload, use `none`, or `mq-deadline` (the usual default for SATA and virtio disks); the scheduler costs more than it gives.
- When a latency-sensitive process shares a disk with bulk I/O, `bfq` keeps the small requests fast. Of these four schedulers it is the only one that separates processes. It costs CPU and some IOPS, and its tail is less steady.
- `kyber` trims tail latency for a single workload but does not separate processes.
- `bfq` also honours `ionice` priorities, and per-cgroup weights (`io.bfq.weight`). The other schedulers do not. On cgroup v2, `io.max` and `io.latency` (see the scenario [cgroup-io-throttle](../../scenarios/cgroup-io-throttle.sh)) isolate workloads under any scheduler.
- This VM's virtual disk hides most of the device's own queueing. On real NVMe or spinning disks the numbers will differ, especially for `mq-deadline` on spinning disks, where sorting by sector matters.
