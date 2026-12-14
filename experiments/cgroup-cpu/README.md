# cgroup-cpu

**Question:** with one CPU's worth of cgroup limit, what do 1, 2 and 4 threads of a CPU-bound program get?

## Method

`exp-cpuwork` runs T threads, each doing fixed CPU work units back to back: one unit is a chain of dependent xorshift rounds, about 0.15 ms here, touching no memory and taking no locks, so the threads compete for CPU time and nothing else. It reports:

- throughput, in units per second;
- the CPUs it actually used;
- the wall time of each unit (p50, p99, p99.9, max): a unit that is interrupted by a throttle or by another thread's turn takes longer.

`run.sh` runs it with 1, 2 and 4 threads (`THREADS`) in one cgroup under four limits:

| limit | setting | what it means |
| --- | --- | --- |
| none | `cpu.max max`, all CPUs | the control |
| cpu.max 1 CPU / 100ms | `cpu.max "100000 100000"` | a quota: 100 ms of CPU time per 100 ms period, on any CPUs; the default period |
| cpu.max 1 CPU / 10ms | `cpu.max "10000 10000"` | the same share with a 10× shorter period |
| cpuset 1 CPU | `cpuset.cpus` = the last CPU, no quota | the threads are confined to one CPU |

`throttled_pct` and `throttled_ms_per_s` come from the cgroup's `cpu.stat` (`nr_throttled` / `nr_periods`, and `throttled_usec` per second of run).

Each point runs `SECS` (default 5) seconds, `REPEAT` times. The table shows the median throughput, plus the latency fields of the run with the median throughput.

```bash
sudo ./lab exp run cgroup-cpu
sudo THREADS="1 2 4 8" ./lab exp run cgroup-cpu
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-13. A VM shares its host's CPUs, so treat these as one data point. Scheduler `base_slice_ns` 2.1 ms, `sched_cfs_bandwidth_slice_us` 5000.

| limit | threads | units/s | vs none, 1 thread | CPUs used | p50 ms | p99 ms | p99.9 ms | throttled periods | throttled ms/s |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| none | 1 | 6272 | 1.00x | 1.00 | 0.15 | 0.21 | 0.41 | 0% | 0 |
| none | 2 | 11511 | 1.84x | 2.00 | 0.17 | 0.23 | 0.82 | 0% | 0 |
| none | 4 | 19720 | 3.14x | 4.00 | 0.18 | 0.44 | 3.2 | 0% | 0 |
| cpu.max 1 CPU / 100ms | 1 | 6341 | 1.01x | 1.00 | 0.15 | 0.24 | 0.30 | 2% | 0 |
| cpu.max 1 CPU / 100ms | 2 | 6496 | 1.04x | 1.01 | 0.15 | 0.20 | **51** | 100% | 996 |
| cpu.max 1 CPU / 100ms | 4 | 6122 | 0.98x | 1.01 | 0.15 | 0.34 | **77** | 100% | 3015 |
| cpu.max 1 CPU / 10ms | 1 | 5374 | 0.86x | 1.00 | 0.17 | 0.31 | 0.80 | 3% | 10 |
| cpu.max 1 CPU / 10ms | 2 | 5564 | 0.89x | 1.00 | 0.17 | **7.2** | 7.4 | 99% | 1003 |
| cpu.max 1 CPU / 10ms | 4 | 5644 | 0.90x | 1.00 | 0.16 | **10.3** | 19.7 | 100% | 2999 |
| cpuset 1 CPU | 1 | 5268 | 0.84x | 1.00 | 0.18 | 0.23 | 0.35 | 0% | 0 |
| cpuset 1 CPU | 2 | 5345 | 0.85x | 1.00 | 0.18 | **3.2** | 3.2 | 0% | 0 |
| cpuset 1 CPU | 4 | 5142 | 0.82x | 1.00 | 0.20 | **9.2** | 9.7 | 0% | 0 |

Median of 5 runs ([CSV](results/ubuntu2204-20261213-064444.csv), with min/max throughput and the max latency).

### Reading the results

- **Throughput stops at one CPU, whatever the thread count.**
  - Without a limit, 4 threads do 3.1× the work of one (the VM does not quite scale linearly).
  - Under every 1-CPU limit, 1, 2 and 4 threads all get one CPU's worth.
  - Extra threads add nothing; they only wait.
  - The cpuset rows are about 15% lower even with one thread. That gap is the pinned vCPU, which was slower than an unpinned thread on this host, not the cgroup.
- **A quota (`cpu.max`) turns waiting into long stalls once per period.**
  - With T threads on T free CPUs, the threads use up the 100 ms quota in 100/T ms and are then all throttled until the period ends.
  - So a unit that hits the throttle waits about `period × (1 − 1/T)`: 50 ms with 2 threads, 75 ms with 4. The measured p99.9 is 51 and 77 ms.
  - Only one unit per thread per period is hit, under 1% here, so the p50 and even the p99 look fine. The damage is in the far tail, which is where request timeouts live.
  - `cpu.stat` shows it directly: throttled in 100% of periods, and `throttled_usec` grows by (T − 1) seconds per second, the CPU time the extra threads wanted and did not get.
  - One thread never exceeds a 1-CPU quota, so it is not throttled (apart from 2–3% of periods where accounting overshoots slightly).
- **A shorter period makes the stalls shorter but more frequent.**
  - With a 10 ms period, the wait shrinks to about 7–10 ms, but it now hits every 10 ms, so it reaches the p99.
  - Throughput is slightly lower, from the more frequent throttling and unthrottling.
- **cpuset gives short, regular waits instead of stalls.**
  - cpuset limits *where* the threads run, not *how much* CPU time they get. Nothing is frozen: `nr_throttled` stays 0. The threads queue for the one CPU instead.
  - The scheduler (EEVDF in kernel 6.8) lets a thread run for one time slice, `base_slice_ns`: 2.1 ms here (`/sys/kernel/debug/sched/base_slice_ns`). The kernel scales it with the number of CPUs.
  - The slice is checked only at the timer tick, every 1 ms with `CONFIG_HZ=1000` as here. A thread that has used up its 2.1 ms runs on to the next tick, so it really runs about 3 ms.
  - A unit needs only ~0.15 ms of CPU. When its thread is switched out, it waits one slice for every other runnable thread: about (threads − 1) × 3 ms.

    | threads | expected wait | measured p99 |
    | --- | --- | --- |
    | 2 | 1 × 3 = 3 ms | 3.2 ms |
    | 4 | 3 × 3 = 9 ms | 9.2 ms |

  - Throughput is about one CPU either way, but the latency differs in shape:
    - a quota (`cpu.max`) gives rare long stalls, up to nearly one period, while the cgroup waits for the next period;
    - cpuset gives frequent short waits, while each thread waits its turn.
  - **To tell them apart:**
    - If `nr_throttled` and `throttled_usec` in `cpu.stat` grow, it is the quota.
    - If they stay at 0 but latency is high, the threads are queueing for too few CPUs. This shows in `/proc/pressure/cpu` and in scheduling delay.

**In short:**
- Under a 1-CPU limit, a CPU-bound program gains no throughput from more threads.
- With a quota, every thread beyond the limit makes the once-per-period stall longer, up to nearly the whole period.
- Size thread pools to the quota, not to the host's CPU count. Many runtimes do not do this by themselves: for example Go before 1.25, and older JVMs.
- If tail latency matters more than burst capacity, a shorter `cpu.max` period, or a cpuset, trades the long stall for short frequent waits.
- The scenario [cgroup-throttle](../../scenarios/cgroup-throttle.sh) shows how this looks when you diagnose it.
