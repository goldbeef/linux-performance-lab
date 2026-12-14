# linux-performance-lab

Reproducible Linux performance problems, one command each. `lab run <scenario>` injects a fault with a known root cause, proves with kernel counters that the fault is really happening, and undoes every system change afterwards. `lab exp run <experiment>` measures what a kernel mechanism costs, with a control group.

The lab has two halves:

- **Fault scenarios** (`scenarios/`, 36): a symptom, a known root cause, a self-check. Use them to practise diagnosis, as an eval set for diagnosis tools (they are drop-in compatible with `perfdiag eval`), or as material for "symptom → tool → root cause" write-ups.
- **Experiments** (`experiments/`, 13): one question each ("how much does false sharing cost?"), answered with numbers.

Design notes: [DESIGN.md](DESIGN.md).

## Contents

- [Quick start](#quick-start)
- [Commands](#commands)
- [Scenarios](#scenarios)
- [Experiments](#experiments)
- [How a run works](#how-a-run-works)
- [Using it with perfdiag](#using-it-with-perfdiag)
- [Safety](#safety)
- [Writing a scenario](#writing-a-scenario)
- [Layout](#layout)

## Quick start

Run it on a disposable Linux VM: scenarios change sysctls, tc, iptables and cgroups, and generate real load (all undone afterwards).

```bash
rsync -a linux-performance-lab/ <vm>:linux-performance-lab/
ssh <vm>
cd linux-performance-lab
sudo ./lab setup          # apt/dnf: stress-ng fio iperf3 netperf rt-tests gcc make ...; builds bin/
./lab check               # what this host supports
./lab list
./lab info cgroup-throttle
sudo ./lab run cgroup-throttle -d 120   # inject; Ctrl-C stops early and cleans up
sudo ./lab verify          # self-test every scenario (15-25 minutes, longer on slow disks)
./lab exp list            # the experiments
sudo ./lab exp run tcp-congestion   # one experiment; CSV in experiments/tcp-congestion/results/
```

Requirements: Linux with cgroup v2, bash, make, a C compiler, and per scenario the tools in its `requires` line. Tested on arm64 (Ubuntu 22.04, kernel 6.8, VirtualBox) and x86-64 (Ubuntu 26.04, kernel 7.0, AWS EC2): all 36 scenarios pass on the arm64 VM; on x86 the first 31 passed on a 4-vCPU c5a.xlarge, and the five moved from perfdiag on a 2-vCPU t2.medium. membw-noisy-neighbor needs at least 4 vCPUs and skips otherwise. Containers are not supported.

## Commands

| Command | What it does |
| --- | --- |
| `lab list [-c CATEGORY] [-t TAG]` | List scenarios by category (`cpu`, `memory`, `disk`, `network`, `baseline`); `-t app-bug` lists those whose root cause is application code |
| `lab info NAME` | Symptom, root cause, the keywords a diagnosis must contain, commands to watch it, system changes |
| `sudo lab run NAME [-d SEC] [-y] [-q] [-r]` | Inject the fault for SEC seconds (default 300) or until Ctrl-C. `-y` skips the confirmation, `-q` hides the live log, `-r` records metrics (see below) |
| `lab plot [RUN_DIR \| NAME]` | Chart a recorded run as `metrics.png` (needs gnuplot); NAME picks that scenario's latest recorded run |
| `sudo lab verify [NAME...] [-v]` | Run each scenario briefly and check with `verify()` that the fault happens and teardown leaves nothing behind |
| `sudo lab stop` | Stop the running scenario (from another terminal) and clean up |
| `lab check` | Kernel features, tools, and which scenarios can run here |
| `sudo lab setup` | Install the tools and build the C demos |
| `lab exp list` / `sudo lab exp run NAME` | Run an experiment; results go to `experiments/NAME/results/` |
| `lab help [COMMAND]` / `lab COMMAND -h` | The command list, or one command's options and what it does |

## Scenarios

Grouped by the subsystem where the symptom shows (the USE-method order of investigation). `app-bug` marks scenarios whose root cause is in application code. "Injected with" names the tool; `lab-*` are the small C demos in `workloads/`, written only where no stock tool can produce the behaviour.

"Check" is the signal `lab verify` tests, with its threshold. The two right-hand columns are what one full `lab verify` run measured on each test host (both 31/31, 2026-12-09), except the five scenarios moved from perfdiag (2026-12-10, see ¹) and fork-storm on arm64 (re-measured after its threshold changed):

- **arm64**: VirtualBox VM on Apple silicon, 4 vCPU, 3.8 GiB, Ubuntu 22.04, kernel 6.8, stress-ng 0.13.
- **x86-64**: AWS EC2 c5a.xlarge, AMD EPYC 7R32, 4 vCPU (2 cores × 2 SMT), 7.6 GiB, EBS gp3 disk, Ubuntu 26.04, kernel 7.0, stress-ng 0.20.

⚠ marks a value within 20% of its threshold. ¹ measured on a t2.medium (Xeon E5-2686 v4, 2 vCPU, same OS and kernel), the five scenarios moved from perfdiag; there membw-noisy-neighbor is skipped (one neighbour CPU did not slow the service at all, 1.00×) and fork-storm made 856 new processes/s against its threshold of 300. ² three runs each on a c3.2xlarge (Xeon E5-2680 v2, 8 vCPU, 25 MiB L3, Ubuntu 24.04, kernel 7.0) after both checks were reworked on 2026-12-10; the old checks failed there (49% of the NET_RX count on CPU0; 1.20× with a 64M working set).

### CPU and scheduling (9)

| Scenario | Injected with | Check | arm64 | x86-64 |
| --- | --- | --- | --- | --- |
| cpu-saturation | `stress-ng --cpu 2×nproc` | runnable tasks > nproc, CPU busy > 90% | 9 runnable, 100% | 9 runnable, 100% |
| cgroup-throttle | cgroup `cpu.max 20000 100000` + `stress-ng --cpu 2` | nr_throttled +10 in 3s, host > 50% idle | +30, 95% idle | +31, 95% idle |
| cpu-pinned-contention | `stress-ng --cpu 8 --taskset 0` | CPU0 > 90% busy, others > 60% idle | 100% / 100% idle | 100% / 100% idle |
| syscall-storm | `stress-ng --null` (cheap syscalls on /dev/null in a loop) | system CPU > 40% | 84% | 65% |
| context-switch-storm | `stress-ng --switch` | > 100 k context switches/s | 3.46 M/s | 915 k/s |
| wakeup-storm | `stress-ng --hrtimers` | > 20 k interrupts/s | 90 k/s | 229 k/s |
| fork-storm | `stress-ng --exec` (as nobody: it refuses root) | > 150 new processes/s per CPU (600 on 4 CPUs) | 12.5 k/s | 1.1 k/s |
| false-sharing | `lab-falseshare` | padded > 2× packed throughput, CPU > 90% | 4.1×, 100% | 14.0×, 100% |
| lock-contention `app-bug` | `lab-lockconvoy` (sleeps while holding a mutex) | > half the threads in futex wait, process > 50% idle | 15 of 17, 97% idle | 15 of 17, 95% idle |

### Memory (7)

| Scenario | Injected with | Check | arm64 | x86-64 |
| --- | --- | --- | --- | --- |
| memory-pressure | `stress-ng --vm` holding 85% of MemAvailable + a buffered `fio` reader | > 10 k pages scanned by reclaim in 10s | 2.5 M | 95 k |
| memcg-reclaim | cgroup `memory.high=150M` + `stress-ng --vm 400M` | memory.events high +10 in 3s, host > 500 MB available | +119, 3.1 GB | +120, 7.1 GB |
| memory-leak `app-bug` | `lab-memleak` (up to 20 MB/s, slower on small hosts so the 50%-of-RAM cap takes ≥ 6 min; never freed) | RSS growth in 5s > half the rate × 5s | +25 MB (5 MB/s, 4 GB) | +98 MB (at 20 MB/s, before the rate scaled with RAM) |
| page-cache-thrash | cgroup `memory.max=128M` + `fio --ioengine=mmap` random reads of 512M | cgroup major faults +1000 and memory.events max growing, in 3s | 20.8 k, +351 | 5.2 k, +80 |
| thp-compaction | THP `defrag=always`, page cache filling all free memory, `lab-thpalloc` | compact_stall +20 in 3s | +11.2 k | +297 |
| dentry-bloat | shell loops testing for missing files (`[ -e ]`, no fork): 1 M names per CPU fast, then 1000/s | > 1 M negative dentries | 4.0 M | 2.3 M |
| membw-noisy-neighbor | `stress-ng --stream` on other cores beside `lab-latprobe -m L3` (the shared L3's size, at least 16M); needs ≥ 2 CPUs outside the service's core | same work > 1.3× slower than alone | 1.97–2.56× | 1.80–1.85× ² |

### Disk and file system (5)

| Scenario | Injected with | Check | arm64 | x86-64 |
| --- | --- | --- | --- | --- |
| io-latency | `fio` 4k random direct writes, iodepth 64 × 4 | disk > 80% utilised | 100% | 100% |
| fsync-storm | `fio --fdatasync=1` × 16 jobs | > 100 flushes/s; on write-through disks (EBS) > 500 writes/s | 900 flushes/s | 3.3 k writes/s (no flushes: write-through) |
| dirty-writeback-stall | `vm.dirty_bytes=8M` + `dd` buffered writes | > 100 `balance_dirty_pages` events in 3s | 4.2 k | 333 |
| cgroup-io-throttle | cgroup `io.max wbps=1048576` + `dd oflag=direct` | cgroup writes 0.3–2 MB/s, disk > 50% idle | 1024 KB/s, 100% idle | 1024 KB/s, 99% idle |
| fd-leak `app-bug` | `ulimit -n 1024` + `lab-fdleak` | > 1000 open fds | 1024 | 1024 |

### Network (14), on loopback except arp-unreachable

| Scenario | Injected with | Check | arm64 | x86-64 |
| --- | --- | --- | --- | --- |
| net-loss | netem `loss 5% delay 20ms` + `netperf` | > 10 retransmitted segments in 3s | 20 | 24 |
| net-delay-jitter | netem `delay 50ms 30ms` + `netperf TCP_RR` | ping RTT > 50 ms | 105 ms | 101 ms |
| listen-overflow | `lab-sockdemo server -b 4 -a 100` + 32 short-connection clients | ListenOverflows growing | +54 in 3s | +55 in 3s |
| close-wait-leak `app-bug` | `lab-sockdemo server -n` (never closes) | > 500 CLOSE-WAIT sockets | 2149 | 2176 |
| ephemeral-port-exhaustion | `ip_local_port_range` 200 ports, `tcp_tw_reuse=0`, `lab-sockdemo client` | > 150 TIME-WAIT sockets | 200 (every port) | 200 (every port) |
| conntrack-full | `nf_conntrack_max=256`, conntrack on lo only | conntrack drops growing | 256/256, 8 drops in 3s | 256/256, 8 drops in 3s |
| tcp-small-buffers | `tcp_rmem` max 16K + netem 20ms + `iperf3` | lo traffic 20 KB/s–2 MB/s | 192 KB/s | 218 KB/s |
| udp-rcvbuf-overflow | `iperf3 -u -b 1G -w 4K` | > 100 Udp RcvbufErrors in 3s | 48.6 k | 574 |
| softirq-hotspot | lo `rps_cpus=1` + 3 small-packet `iperf3 -u` streams | > 5 k NET_RX/s; CPU0 %soft > 30 and > 3× the other CPUs' average | 41 k/s; 98% vs 1–2% | 62–74 k/s; 71–75% vs 1–2% ² |
| udp-burst | python3 collector on 19090 with `SO_RCVBUF=4096`, 3000-datagram burst every 15 s, light traffic between | > 100 Udp RcvbufErrors in 16s | 19.6 k | 6.0 k ¹ |
| iptables-syn-drop | iptables `statistic --probability 0.3 -j DROP` on SYNs to 18081 + `lab-sockdemo` short connections | rule drops > 5 SYNs in 3s | 10; connects take 1–3 s | 10 ¹ |
| slow-peer | lo `prio` qdisc + u32 filter sends dport 19100 to netem 30ms; 19200 untouched | RTT to 19100 > 20 ms, to 19200 < 5 ms | 30 ms vs < 1 ms | 30 ms vs < 1 ms ¹ |
| tcp-window-scaling-off | `tcp_window_scaling=0`, `tcp_moderate_rcvbuf=0`, netem 5ms + `iperf3` | no wscale, lo traffic 1–16 MB/s | no wscale, 1.9 MB/s | no wscale, 4.2 MB/s ¹ |
| arp-unreachable | UDP to an unused address on the local subnet (checked first: no ARP reply, not this host) | > 1 failed ARP resolution in 10s, neighbour INCOMPLETE/FAILED | 4 | 4 ¹ |

### Baseline (1)

| Scenario | Injected with | Check | arm64 | x86-64 |
| --- | --- | --- | --- | --- |
| healthy | nothing | CPU > 80% idle; a diagnosis should find no problem (false-positive check) | 100% idle | 100% idle |

## Experiments

Grouped by subsystem, like the scenarios. "Data" lists the hosts whose results are in the experiment's `results/` and README: arm64 is the VirtualBox VM on Apple silicon; Skylake is an Intel Xeon (AWS Lightsail); Zen 2 is an AMD EPYC 7R32 (AWS EC2).

| Area | Experiment | Question | Needs | Data |
| --- | --- | --- | --- | --- |
| CPU | [false-sharing](experiments/false-sharing/) | How much slower is it when threads write neighbouring variables in one cache line? | 2+ CPUs | arm64, Skylake, Zen 2 |
| CPU | [syscall-vdso](experiments/syscall-vdso/) | What does one system call cost, and how much does the vDSO save? | anything | arm64, Skylake, Zen 2 |
| CPU | [cpufreq-tail](experiments/cpufreq-tail/) | How much does the CPU frequency governor change tail latency? | writable cpufreq (usually bare metal) | none yet |
| CPU | [cgroup-cpu](experiments/cgroup-cpu/) | With one CPU's worth of cgroup limit, what do 1, 2 and 4 threads of a CPU-bound program get, under a `cpu.max` quota and under `cpuset`? | root, cgroup v2 | arm64 |
| memory | [thp](experiments/thp/) | What do transparent huge pages change for random access and for page faults? | THP not `never` | arm64, Zen 2 |
| memory | [numa](experiments/numa/) | How much slower is memory on the other NUMA node? | 2+ NUMA nodes | none yet |
| memory | [pagecache-reclaim](experiments/pagecache-reclaim/) | Once page cache fills memory, how much slower does getting new memory become? | root, cgroup v2 | arm64, Zen 2 |
| memory | [malloc](experiments/malloc/) | How do glibc malloc (ptmalloc), tcmalloc and jemalloc compare in throughput, CPU and memory? | tcmalloc/jemalloc libraries (`lab setup` installs them; a missing one is skipped) | arm64 |
| disk | [disk-fio](experiments/disk-fio/) | How do block size, random vs sequential, read vs write, and direct vs buffered I/O change disk performance? | fio, python3, free space for the test file (1G) | arm64 |
| disk | [io-scheduler](experiments/io-scheduler/) | What does the block I/O scheduler (none, mq-deadline, bfq, kyber) change for throughput and for latency under contention? | root, fio, python3, a disk with a selectable scheduler | arm64 |
| network | [socket-buffer](experiments/socket-buffer/) | How much do TCP and UDP socket buffer sizes limit throughput, with and without network delay? | root, iperf3, python3, tc | arm64 |
| network | [latency-throughput](experiments/latency-throughput/) | How does network latency (RTT) change TCP and UDP throughput, for bulk transfers and for short fetches? | root, iperf3, python3, tc; ethtool (without it netem loss is far too weak) | arm64 |
| network | [tcp-congestion](experiments/tcp-congestion/) | How do reno, cubic and bbr compare across latency, loss, jitter, socket buffer size and bottleneck queue depth? | root, iperf3, python3, tc; ethtool (as above); the tcp_bbr module, or bbr is skipped | arm64 |

Each experiment's README has the method and the results measured so far, with the environment they were measured in. `REPEAT=N` (default 5) sets the repetitions per data point; tables report median, min and max.

When requirements are not met:
- If the host cannot run the experiment at all (one NUMA node, no writable cpufreq, THP set to `never`, a disk with only one scheduler), it prints `skip:` and why.
- If a required tool is missing, it stops with an error.
- If an optional part is missing (an allocator, bbr), that part is skipped and the rest runs.

Experiments that change system settings (sysctls, lo's MTU and offloads, qdiscs, the disk scheduler, kernel modules) restore them when they exit, also after an error. The network experiments run over lo only.

## Recording a run

`sudo lab run NAME -r` records the whole run for charts and write-ups:

- It samples for 10 s before injecting (baseline) and 10 s after teardown (recovery); `RECORD_PAD=SEC` changes both.
- Every second, `lib/recorder.sh` appends one row to `metrics.csv`: CPU split (usr, sys, iowait, irq+soft, steal, idle), runnable tasks, context switches, interrupts and forks per second, MemAvailable, page cache, dirty and anonymous memory, reclaim scans, major faults, allocation and compaction stalls, disk reads/writes and utilisation, NIC and loopback traffic, TCP retransmits, UDP receive-buffer and listen-queue drops, conntrack entries, and PSI. Each row carries its phase: `baseline`, `prepare` (scenarios that prepare data first), `fault`, `teardown`, `after`; `phases.csv` lists when each began.
- If sysstat is installed, the stock tools' own output is kept too (`mpstat.txt`, `vmstat.txt`, `iostat.txt`), for reading by eye.
- With gnuplot installed (`lab setup` tries to install it), the run ends with a seven-panel chart, `metrics.png`, each phase on its own background colour; `lab plot` redraws it.

## How a run works

1. Check: Linux, root, the `requires` commands, and the scenario's own `check()` (e.g. "needs a real block device").
2. Show the system changes it will make (`#@ changes`) and ask, unless `-y`. Build the C demos if needed.
3. Write `runs/<time>-<name>/meta.json`: symptom, root cause, start time, host. This is the answer key.
4. Start `setup()` in its own session and process group; its output goes to `setup.log` and is shown live.
5. If the scenario prepares data first (writes scratch files, fills caches), wait until `setup()` calls `lab_ready` (the scenario declares `# ready: SECONDS`, the longest wait): that takes seconds on a fast disk and minutes on a slow one. Then wait for the warmup, run `verify()` and print its evidence; print suggested commands to watch the fault.
6. Wait for the duration, Ctrl-C or `lab stop`; kill the process group; run `teardown()`.
7. Check for leftovers: unrestored sysctls, `lab-*` cgroups, netem on lo, iptables rules tagged `lab-`, scratch files, and stray processes (programs from `bin/`, `fio --name=lab-*`, anything using the scratch directory; fio moves its jobs into a new session, out of reach of the process group kill). Any leftover marks the run as failed, and stray processes are killed so they cannot disturb the next run.

## Using it with perfdiag

Scenario headers use the same `# key: value` format as [perfdiag](https://github.com/goldbeef/ai-performance-assistant) `eval`; lab-only metadata uses `#@ key: value`, which perfdiag ignores. perfdiag sources scenarios from a temp file, so the shared library is found through `LAB_ROOT`:

```bash
export LAB_ROOT=$HOME/linux-performance-lab
sudo env LAB_ROOT=$LAB_ROOT perfdiag eval -scenarios $LAB_ROOT/scenarios -yes -o eval-lab
```

Every scenario has `symptom`, `root_cause`, `expect` keywords and, where it makes sense, a `pid` pattern for `{pid}`. Scenarios that prepare data first declare `# ready: SECONDS`; perfdiag waits for setup to signal (through `READY_FILE`) before the warmup.

### Results

The first full run (2026-12-09, arm64 VM, gpt-5, `-max-turns 8 -max-duration 5`): **27 of 30 passed**, one more errored before diagnosis; 2 h 37 min, 1.49 M tokens. After fixing what was the lab's or the setup's fault and rerunning those three once each, **30 of 31 pass**:

| Scenario | First run | Rerun | Cause |
| --- | --- | --- | --- |
| thp-compaction | error | pass | perfdiag did not wait for setup to finish preparing; it now honours `# ready:` |
| syscall-storm | 6/10 | 10/10 | The root cause said "write() to /dev/null"; `strace -c` shows stress-ng 0.13's null worker makes ~14 calls per loop (lseek, fcntl, ioctl, mmap/msync/munmap, write, and fallocate/fdatasync that fail at once), write only 7% of them. perfdiag had named that mix; the root cause now does too |
| healthy | 2/10 | 10/10 | Days of scenario runs without a reboot had left huge since-boot drop counters, which perfdiag read as a risk; after a reboot it reports healthy |
| membw-noisy-neighbor | 2/10 | — | **perfdiag's gap**: the VM has no PMU, so cache misses and memory bandwidth cannot be measured; it blamed CPU pinning, with high confidence |

The other 27 scored 8–10 (judge mean 9.6).

Rechecks on 2026-12-10, after perfdiag got the `cpu_counters` tool and a present-evidence rule for health checks (`-repeat 3`, 573 k tokens): healthy 3/3 (judge 10, 10, 10), syscall-storm 3/3 (10, 10, 10), thp-compaction 3/3 (8, 9, 8), membw-noisy-neighbor **2/3** (8, 9, 4). In the miss, perfdiag blamed interrupts on the victim's CPU: without hardware counters in the VM, this scenario stays the least reliable. The five scenarios that moved over from perfdiag passed 5/5 (arp-unreachable 9, iptables-syn-drop 10, slow-peer 10, tcp-window-scaling-off 10, udp-burst 8).

After a second round of perfdiag fixes (judge interrupts by the CPU time they take, not their count; name the busy neighbours; name the responsible process or socket in the summary) and a fix to udp-burst (one long-lived receiver socket instead of iperf3, whose server opens a new socket per test, so the per-socket drop counters vanished): membw-noisy-neighbor **3/3** (10, 10, 10), udp-burst 3/3 (10, 9, 9, each naming python3 on 127.0.0.1:19090), and softirq-hotspot 3/3 (10, 10, 10) as a check that the interrupt rule did not hide a real softirq problem; 491 k tokens.

Health-check mode (`perfdiag eval -health-check`: no symptom or PID, as plain `perfdiag`), 2026-12-10. A health check run by hand during cgroup-throttle had called the host healthy: it saw CPU PSI some at 56% with 94% idle CPUs and stress-ng at 90% %wait, and dismissed both as test noise. perfdiag's `system_overview` now samples every cgroup's `cpu.stat` for 1 s and lists those being throttled, and the prompt says that tasks waiting on idle CPUs are a present problem whatever the process is called. Afterwards, with no symptom given: cgroup-throttle **3/3** (all 10), cpu-pinned-contention 3/3 (all 10), healthy 3/3 (no false positive); 340 k tokens.

Two more scenarios that a hand-run health check missed. **lock-contention** was called healthy: the waiting threads sleep, so CPUs are idle and PSI is zero, and process-level pidstat shows 4% CPU. `system_overview` now also samples every thread's voluntary context switches for the same 1 s and lists processes with at least 3/4 of their threads waiting on a futex and at least 100 switches/s; idle thread pools also wait on futexes but hardly switch (lab-lockconvoy: 15 of 17 threads, 365/s; snapd: 9 of 11, 0/s). The scan costs 10–30 ms of CPU with 2,000 extra threads, and skips perfdiag itself, whose Go runtime parks about half its threads while tools run (it was listed in every healthy run until then). Afterwards: lock-contention **3/3** (mean 9.7, confirmed with offcpu_profile: `__pthread_mutex_lock`, the holder in nanosleep), healthy 3/3 (10.0). **false-sharing** was called "CPU saturated by one process": the check now asks whether busy CPU time is productive (cpu_profile, cpu_counters), but the arm64 VM has no PMU, so the report can only list false sharing as a candidate and say under Not covered that CPU efficiency could not be measured: 0/3 (judge 5/10). It needs a host with hardware counters. **dentry-bloat** was called healthy as well: 790 MB of SReclaimable counts as MemAvailable, and no tool said what the slab held. `free_memory` now shows the largest `/proc/slabinfo` caches and `dentry-state` and flags slab over 10% of RAM, one cache over 5% and a million negative dentries (dentry: 19.6% of RAM, 4.0 M negative). Afterwards healthy 3/3 (10.0, slab "ok" each time) and dentry-bloat 8, 8, plus a third run whose judge call failed (the API account ran out of credits). The judge wanted the process and path: the shell loops finished their million lookups 10–15 s after start, before a diagnosis began, so nothing was left to trace. They now go on at 1000 lookups/s, and perfdiag's new `failed_lookups` (bpftrace on open/stat/access/exec returning ENOENT) names the four bash loops and the directory; not yet re-evaluated.

Reboot before a full eval, or `healthy` measures the lab's own history.

## Safety

- Run only on a machine you can rebuild. `lab run` refuses to run on non-Linux or without root.
- Saved originals live in `/var/tmp/linux-perf-lab/orig*` until restored, so `teardown()` works even when it runs in another process (as under perfdiag).
- Network scenarios only touch `lo`, except `arp-unreachable`: it sends small UDP datagrams to an address on the local subnet that it has checked is unused; they never leave the host, but its ARP requests are broadcast on that subnet. `tcp-window-scaling-off` turns off window scaling host-wide while it runs, so new connections (SSH too) get no window scaling until teardown. A netem qdisc is never put over an existing non-default qdisc. `conntrack-full` tracks loopback traffic only, so a full table cannot cut off SSH. `ephemeral-port-exhaustion` narrows the port range for the whole host while it runs.
- Memory scenarios size themselves from MemAvailable and cap growth (the leak stops at 50% of RAM). Scratch files go under `/var/tmp/linux-perf-lab/data`; the largest, thp-compaction's, is about the size of MemAvailable, capped at free disk space minus 1 GiB.
- If something is left behind, `lab verify` reports it, and `sudo lab stop` or re-running the scenario's teardown cleans up.

## Writing a scenario

A scenario is one bash file in `scenarios/`:

```bash
# description: one line
# symptom: what a user would report ({pid} is replaced by the pid pattern's PID)
# root_cause: the injected fault, precisely, and what a correct diagnosis must say
# expect: keyword|alternative|regexp      (one line per required concept)
# pid: pgrep -f pattern of the suspect process
# requires: commands it needs
# warmup: seconds before verify
#@ category: cpu | memory | disk | network | baseline
#@ tags: app-bug cgroup
#@ observe: a command that shows the fault
#@ changes: a system change it makes (shown before running)
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"

setup()    { ...; }   # start the fault and block; the process group is killed at the end
teardown() { ...; }   # undo system changes and kill what escaped the process group; idempotent
verify()   { ...; }   # optional: print evidence, return 0 if the fault is happening
check()    { ...; }   # optional: print why it cannot run here and return 1
```

Prefer stock tools; write a C demo in `workloads/` only when no tool produces the behaviour, and say why in its header. `lib/scenario.sh` has helpers for saving/restoring sysctls and sysfs files, cgroup v2, netem on lo, counter deltas, PSI, and latency victims (cyclictest, netperf TCP_RR). Verify against rates in a sampling window, never since-boot totals, so leftovers from an earlier run cannot pass the check. If setup prepares data before the fault starts, declare `# ready: 900`, call `lab_ready` when the fault is running (and `lab_unready` in teardown) instead of relying on a long warmup. `perfdiag eval` honours the same header: both runners pass `READY_FILE` and wait for it. To compare a victim before and after, calibrate once and reuse the result (`lab-latprobe -l`): calibrating again under load hides the slowdown.

## Layout

```
lab                   entry point (bash)
lib/scenario.sh       helpers for scenarios
lib/exp.sh            helpers for experiments
scenarios/*.sh        fault scenarios
workloads/*.c         C demos -> bin/lab-*
experiments/*/        run.sh, README.md, bench sources -> bin/exp-*, results/*.csv
lib/recorder.sh       per-second sampler behind lab run -r
lib/plot.sh           gnuplot chart of a recorded run
runs/                 one directory per scenario run: meta.json, setup.log, verify.txt;
                      with -r also metrics.csv, phases.csv, mpstat/vmstat/iostat.txt, metrics.png
```
