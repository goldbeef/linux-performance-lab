# Linux Performance Lab: Design

2026-12-09

## Goals

linux-performance-lab is a lab of reproducible Linux performance problems. One command injects a performance problem with a known root cause and checks that the problem is really happening. It is PT2 in side-project-ideas, and grows out of perfdiag's `scenarios/inject.sh` (6 scenarios), which was removed in 2026-12 once `lab run` covered it; perfdiag's 17 eval scenarios moved here at the same time.

The lab has two parts, plus a rule for where the load comes from:

| Part | Contents | Used for |
| --- | --- | --- |
| Fault scenarios (`scenarios/`) | 36 injectable performance problems, each with a known root cause, expected symptoms and a self-check | Diagnosis practice; the evaluation set for perfdiag (PT1); "symptom → tool → root cause" material for blog posts |
| Experiments (`experiments/`) | 13 controlled experiments, each answering one question with numbers | A blog series; baseline workloads for PT3 regression detection |
| Where the load comes from | Stock tools first (stress-ng, fio, iperf3, netperf, tc, ...); small hand-written C demos (12) only where stock tools cannot produce the behaviour | Less code, trustworthy results, and readers can reproduce with the same tools |

Design principles:

- **One known root cause**: each scenario introduces exactly one cause, described in words, so a diagnosis can be graded.
- **Self-checking**: each scenario has a `verify()` that proves with kernel counters that the fault is happening, so "injected but no symptom" cannot go unnoticed.
- **Leave no trace**: every sysctl, tc and cgroup change is recorded and restored on exit, including on Ctrl-C. After each teardown the lab checks for leftovers.
- **Stock tools first**: inject with existing tools wherever possible; write a C demo only when they cannot, and document why.
- **bash as the entry point**: the `lab` command and all scenarios are bash. They handle arguments, dependency checks, and changing and restoring system settings. The C demos only generate load.
- **Compatible with perfdiag**: scenario files use perfdiag eval's header format, so `perfdiag eval -scenarios <lab>/scenarios` works directly.

## Architecture

The lab is one bash entry point, `lab`, plus a set of scenario scripts (which call stock tools) and a few C demos. The target machine needs bash, make, a C compiler and the tools the scenarios use (`lab setup` installs them). No Go. `lab` itself does not use Python. python3 appears only where it is the simplest tool: as a load generator in one scenario (udp-burst: the slow UDP receiver and its bursty sender), to read fio's and iperf3's JSON output in five experiments (disk-fio, io-scheduler and the network ones), and as a small fetch client and server in latency-throughput.

### Layout

```
linux-performance-lab/
  lab                    # CLI entry point (bash)
  Makefile               # builds workloads/*.c and experiments/*/*.c into bin/
  lib/scenario.sh        # scenario helpers: sysctl save/restore, cgroup v2, counter deltas, PSI
  lib/exp.sh             # experiment helpers: environment header, CSV, median/min/max
  lib/recorder.sh        # per-second sampler for lab run -r; lib/plot.sh charts it
  scenarios/<name>.sh    # one fault scenario per file
  workloads/*.c          # C demos (only where stock tools fall short), built as bin/lab-<name>
  experiments/<name>/    # README.md (question/method/results) + run.sh + benchmark source + results/
  runs/<time>-<name>/    # record of each run: meta.json, setup.log, verify result
```

### The lab command

| Command | What it does |
| --- | --- |
| `lab list [-c cpu] [-t app-bug]` | List scenarios: name, category, tags, one-line description, whether dependencies are met |
| `lab info <name>` | Show symptom, root cause, suggested commands to observe it, system settings it changes |
| `sudo lab run <name> [-d 300] [-y]` | Inject the fault for d seconds or until Ctrl-C, then clean up |
| `sudo lab verify [name...]` | Self-test: run each scenario briefly, confirm with `verify()` that the fault happens and nothing is left behind, print a pass table |
| `sudo lab run <name> -r` / `lab plot <run>` | Record metrics every second from a baseline before the fault to recovery after it (`metrics.csv`, phase-tagged, plus mpstat / vmstat / iostat logs) and chart them with gnuplot |
| `sudo lab stop` | Stop the running scenario and clean up |
| `sudo lab setup` | Install the tools with apt / dnf and build the C demos |
| `lab check` | Check the environment: cgroup v2, PSI, netem module, THP, NUMA, cpufreq, required commands |
| `lab exp list` / `lab exp run <name>` | Run an experiment; results go to `experiments/<name>/results/` |

### Scenario file format

The header uses perfdiag eval's `# key: value` lines (description, symptom, root_cause, expect, tools, pid, requires, warmup), which perfdiag reads as is. Lab-only metadata is written as `#@ key: value`; perfdiag's parsing regex does not match those lines and ignores them:

```bash
# description: cgroup CPU throttling: cpu.max=20ms/100ms while the process wants 2 CPUs
# symptom: the service (PID {pid}) is slow, but the host CPU is not busy
# root_cause: the process's cgroup has a cpu.max quota that is too low; nr_throttled keeps growing ...
# expect: throttl|cpu.max|quota
# pid: stress-ng-cpu
# requires: stress-ng
# warmup: 3
#@ category: cpu
#@ tags: cgroup
#@ observe: cat /sys/fs/cgroup/lab-throttle/cpu.stat
#@ observe: wakeup latency p99 of cyclictest or bin/lab-latprobe jumps to ~80ms
#@ changes: creates cgroup /sys/fs/cgroup/lab-throttle
. "${LAB_ROOT:?export LAB_ROOT=<path to linux-performance-lab>}/lib/scenario.sh"
setup()    { ... }   # start the fault and keep running; the whole process group is killed at the end
teardown() { ... }   # restore system changes; runs on success, failure and Ctrl-C
verify()   { ... }   # optional: prove with counters that the fault is happening, print evidence, return 0/1
check()    { ... }   # optional: preconditions (e.g. a block device, several NUMA nodes); skip if unmet
```

### What `lab run` does

1. Parse the header; check Linux, root, the `requires` commands and `check()`. If anything is missing, say why and exit.
2. List the `#@ changes` and ask for confirmation (`-y` skips it); run `make` if needed.
3. Create `runs/<time>-<name>/` and write meta.json (symptom, root cause, start time, host). This is the answer key for evaluation.
4. Start `setup()` in its own session and process group; its output goes to setup.log.
5. If setup prepares data first (scratch files, filled caches), wait until it calls `lab_ready` (up to the `# ready:` seconds it declares, 900 in practice): preparation takes seconds on a fast disk and minutes on a slow one, so a fixed warmup cannot cover both. Then wait for the warmup, resolve `pid`, run `verify()`, record the result and print the `#@ observe` hints.
6. Wait until the duration ends, setup exits early, or Ctrl-C; kill the process group, run `teardown()`, check for leftovers and record the end time. Any leftover marks the run as failed.

The running scenario is recorded in `/run/linux-perf-lab/current`. `lab stop` and a second `lab run` both read it, so two scenarios never run on top of each other.

## Fault scenarios

36 scenarios, grouped by the subsystem where the symptom shows: CPU and scheduling, memory, disk and file system, network, plus a fault-free baseline. This is also the order of investigation in the USE method: first find which resource is abnormal. Scenarios whose root cause is in application code (lock-contention, memory-leak, fd-leak, close-wait-leak) also carry `#@ tags: app-bug`, so `lab list -t app-bug` filters by root cause without changing the main grouping. ★ marks the 6 scenarios carried over from inject.sh, now with a verify. In the "Injected with" column, `lab-*` are the hand-written C demos; everything else is a stock tool. All network scenarios but one touch only lo and do not affect the machine's outside connections. The exception, arp-unreachable, sends small UDP datagrams to an unused address on the local subnet: the datagrams never leave the host (no ARP reply), but its ARP requests are broadcast on that subnet.

Each scenario comes with a "victim", so the symptom has a measurable p99 rather than just "the machine is busy": cyclictest for scheduling latency, netperf TCP_RR for network latency, fio's own clat percentiles for IO latency. The hand-written `lab-latprobe` is used only where "time to do a fixed amount of work" is needed (work stretched by preemption, frequency scaling or cache misses).

### CPU and scheduling (9)

| Scenario | Injected with | Expected symptom / root cause to find | Verified by |
| --- | --- | --- | --- |
| cpu-saturation ★ | `stress-ng --cpu 2×nproc` + cyclictest | Run queue longer than the CPU count, runqlat tail, cyclictest latency up | runnable tasks > nproc and CPU busy > 90% |
| cgroup-throttle ★ | cgroup v2 `cpu.max=20000 100000` running `stress-ng --cpu 2` + cyclictest | Host CPU idle, but the process is throttled; cyclictest max ≈ 80ms | cpu.stat nr_throttled +10 in 3s while the host is > 50% idle |
| cpu-pinned-contention | `stress-ng --cpu 8 --taskset 0`, cyclictest also pinned to CPU0 | One CPU at 100%, the rest idle; low overall utilisation but high latency | CPU0 busy > 90%, other CPUs > 60% idle |
| syscall-storm ★ | `stress-ng --null nproc` (cheap syscalls on /dev/null in a loop: write, lseek, fcntl, ioctl, mmap/msync/munmap, failing fallocate/fdatasync; `--get` was used first, but since stress-ng 0.17 its mix includes blocking calls) | Very high %sys; syscount shows huge numbers of write calls from one process | system CPU > 40% |
| context-switch-storm | `stress-ng --switch nproc` (pipe ping-pong) | Hundreds of thousands of context switches/s; high voluntary switches in pidstat -w | context switches > 100k/s |
| wakeup-storm | `stress-ng --hrtimers 2×nproc` (many high-resolution timers expiring) | Interrupt and wakeup storm; scheduling overhead and %sys up | interrupts > 20k/s (hrtimers expire in hard-IRQ context, so the HRTIMER softirq count does not grow) |
| fork-storm | `stress-ng --exec nproc` (fork+exec storm; the exec stressor refuses to run as root, so it runs as nobody via setpriv) | High %sys, execsnoop floods, process count fluctuates | new processes > 150/s per CPU (each exec loads stress-ng itself: ~3 k/s per CPU on the arm64 VM, 270–430 on EC2 x86) |
| false-sharing | `lab-falseshare`: threads write different counters in the same cache line (no stock tool offers "same program, only the padding differs") | CPU at 100% but throughput far below expectation, low IPC, perf c2c shows HITM | padded run > 2× the packed run's throughput, CPU > 90% busy |
| lock-contention | `lab-lockconvoy -t 16`: sleeps while holding a mutex (stress-ng --mutex does not sleep with the lock held, so it shows high CPU rather than a lock convoy) | Low CPU but low throughput and high latency; threads blocked in futex | more than half the threads waiting in futex, process > 50% idle |

### Memory (7)

| Scenario | Injected with | Expected symptom / root cause to find | Verified by |
| --- | --- | --- | --- |
| memory-pressure ★ | `stress-ng --vm` holding 85% of MemAvailable between its workers (`--vm-bytes` is the total, in bytes), plus a fio buffered reader of a file of 30% of MemAvailable (at least 1G); ready once free memory is below 5% | kswapd busy, page cache reclaimed constantly, reads keep going back to disk; memory PSI near zero (clean cache, no direct reclaim, re-reads seen as streaming), IO PSI high | pgscan > 10k in 10s (kswapd reclaims in bursts seconds apart, so 3s windows can see nothing) |
| memcg-reclaim | cgroup `memory.high=150M` running `stress-ng --vm 1 --vm-bytes 400M --vm-keep` | The host has plenty of memory, but the process is reclaimed and throttled constantly | memory.events high +10 in 3s while the host has > 500 MB available |
| memory-leak | `lab-memleak -r RATE`: mallocs at a fixed rate and never frees (stress-ng frees its memory, so it cannot produce slow growth); RATE is 20 MB/s, lower on small hosts so the cap (half of RAM) takes at least 6 minutes and RSS still grows during a diagnosis | RSS grows linearly; memleak points to one allocation stack | RSS growth in 5s above half of RATE × 5s |
| page-cache-thrash | cgroup `memory.max=128M`, prefilled by a sequential read, then `fio --ioengine=mmap --rw=randread --size=512M --invalidate=0` (by default fio drops the file's cache first) | Many major faults, high read latency, cache evicted over and over | cgroup memory.stat pgmajfault +1000 in 3s and memory.events max growing (under MGLRU workingset_refault_file can stay at 0) |
| thp-compaction | `defrag=always`; fio writes a file of about MemAvailable (capped by free disk) and keeps reading it so page cache fills all free memory; `lab-thpalloc` keeps allocating with MADV_HUGEPAGE (stress-ng 0.13's `--vm-madvise hugepage` gets no huge pages in practice) | Fault latency p99 up about 5×, compact_stall growing | compact_stall +20 in 3s |
| dentry-bloat | one bash loop per CPU running `[ -e <missing file> ]` (a builtin: no fork; stress-ng --dentry cleans up after itself and leaves no negative dentries): 1M names fast, then 1000/s so the culprit is still active during a diagnosis | "used" memory grows with no process owning it; dentry slab explodes | more than 1M negative dentries in dentry-state |
| membw-noisy-neighbor | `stress-ng --stream` saturating memory bandwidth on every CPU outside the victim's core (SMT siblings excluded, so the slowdown is memory, not a shared core); `lab-latprobe -m` (memory-bound work) over a working set the size of the shared L3 (at least 16M; a set that fits the cache alone but is evicted by the neighbour slows the most: on a 25M-L3 Xeon 16M gave 1.57×, 64M 1.21×, and doubling the stream workers changed nothing) pinned to the last CPU, with the work calibrated once alone and reused under load | The victim's work time grows (not its wakeup time); high LLC misses | latprobe work p50 > 1.3× running alone |

### Disk and file system (5)

| Scenario | Injected with | Expected symptom / root cause to find | Verified by |
| --- | --- | --- | --- |
| io-latency ★ | fio 4k random direct writes, iodepth 64 × 4 | High iostat await / aqu-sz, biolatency tail | disk %util > 80 (libaio waits do not count toward PSI io) |
| fsync-storm | `fio --rw=randwrite --bs=4k --fdatasync=1 --numjobs=16` | High write latency, frequent journal commits; low throughput but high IOPS | whole-disk flush requests > 100/s (/proc/diskstats); on disks with a write-through cache (EBS), which receive no flushes, write requests > 500/s |
| dirty-writeback-stall | `vm.dirty_bytes=8M` with dd doing heavy buffered writes; a single-job fio fdatasync as the victim | Writers blocked in balance_dirty_pages, fsync spikes in the victim | writeback:balance_dirty_pages tracepoint > 100 hits in 3s (on a fast disk each pause is short, so stack sampling rarely catches it) |
| cgroup-io-throttle | cgroup `io.max wbps=1M` running sequential dd writes | The process writes very slowly, but the disk is idle | cgroup writes between 300 KB/s and 2 MB/s while the disk is > 50% idle (needs a real block device; skipped otherwise) |
| fd-leak | `ulimit -n 1024`, `lab-fdleak` opens and never closes (stress-ng --open closes in a loop, which is not a leak) | The application reports EMFILE / Too many open files | more than 1000 entries in /proc/<pid>/fd |

### Network (14, on lo except arp-unreachable)

| Scenario | Injected with | Expected symptom / root cause to find | Verified by |
| --- | --- | --- | --- |
| net-loss ★ | netem loss 5% delay 20ms + `netperf -t TCP_RR` traffic | More retransmissions, bimodal latency (200ms RTO) | RetransSegs in /proc/net/snmp +10 in 3s |
| net-delay-jitter | netem delay 50ms 30ms | Both mean and tail latency up, no loss | ping average RTT > 50ms |
| listen-overflow | `lab-sockdemo server --backlog 4 --accept-delay-ms 100` + concurrent short-connection clients (stock servers cannot tune the backlog or accept rate) | Connection setup times out at 1s/3s, ListenOverflows grows | TcpExt ListenOverflows growing |
| close-wait-leak | `lab-sockdemo server --no-close`: never closes after receiving FIN | CLOSE_WAIT connections pile up, eventually exhausting fds | more than 500 CLOSE-WAIT in ss |
| ephemeral-port-exhaustion | `ip_local_port_range` narrowed to 200 ports, `tcp_tw_reuse=0` (the default, 2, reuses TIME_WAIT ports on lo), short connections from `lab-sockdemo client` | connect fails with EADDRNOTAVAIL, TIME_WAIT piles up | more than 150 TIME-WAIT sockets |
| conntrack-full | `nf_conntrack_max=256` + iptables tracking lo only (other traffic is NOTRACK, so a full table cannot cut off SSH), short connections from `lab-sockdemo client` | SYNs of new connections dropped, "table full" in dmesg | conntrack drops growing |
| tcp-small-buffers | `tcp_rmem` max of 16K + netem delay 20ms, throughput measured with `iperf3` | Throughput capped by the BDP (≈ 16K/40ms), CPU and NIC both idle | lo traffic between 20 KB/s and 2 MB/s |
| udp-rcvbuf-overflow | `iperf3 -u -b 1G -w 4K`: 4K receive buffer, the sender floods | Silent packet loss, no application errors | Udp RcvbufErrors in /proc/net/snmp +100 in 3s |
| softirq-hotspot | lo `rps_cpus=1` + several small-packet, high-pps `iperf3 -u` streams | NET_RX softirqs concentrated on CPU0; the other CPUs are busy with the iperf3 processes themselves, but almost none of their time is softirq | NET_RX > 5000/s; CPU0 %soft (from /proc/stat) > 30 and more than 3× the other CPUs' average. Not the share of the NET_RX count: with RPS the sending CPU also runs a short NET_RX to hand each batch to CPU0, so on 8 CPUs CPU0 had only 49% of the count while spending 70% of its time in softirq |
| udp-burst | python3 collector (one long-lived socket, `SO_RCVBUF=4096`, slow reader) on 19090; a 3000-datagram burst every 15 s, light traffic between. Not iperf3: its server opens a new socket per test, so per-socket drop counters vanish with each burst | Intermittent silent loss; a short sampling window sees nothing | Udp RcvbufErrors +100 in a 16 s window |
| iptables-syn-drop | iptables `-m statistic --probability 0.3 -j DROP` on SYNs to tcp/18081, `lab-sockdemo` short connections | Some connects take > 1 s (SYN retransmit after the 1 s initial RTO), the rest are fast | the rule's packet counter +5 in 3s |
| slow-peer | lo `prio` qdisc, u32 filter sends dport 19100 into a netem 30ms band; 19200 untouched | Calls to one service ~30 ms slower, another fast, CPU idle | ss RTT to 19100 > 20 ms and to 19200 < 5 ms |
| tcp-window-scaling-off | `tcp_window_scaling=0`, `tcp_moderate_rcvbuf=0`, `tcp_rmem` max 256K + netem 5ms, `iperf3` | Throughput capped at 64 KB per RTT (≈ 6.5 MB/s) although the buffer allows more | no wscale on the connection; lo traffic 1–16 MB/s |
| arp-unreachable | bash `/dev/udp` datagrams to an unused address on the local subnet (probed first: no ARP reply, not this host) | Peer receives nothing, sender sees no errors; drops at neighbour resolution, nothing leaves the NIC | arp_cache res_failed > 1 in 10s and the neighbour INCOMPLETE/FAILED. Not unresolved_discards: that counts only packets dropped from a full queue, which filled within seconds on VirtualBox but never in 10 s on EC2 (Xen NIC) |

### Baseline (1)

| Scenario | Injected with | Expected symptom / root cause to find | Verified by |
| --- | --- | --- | --- |
| healthy | nothing; idles | A diagnosis should find no significant problem; checks for false positives | CPU > 80% idle |

Every `verify()` uses deltas within a sampling window, never totals since boot, so leftovers from an earlier scenario cannot cause a false result (the main reason perfdiag's first evaluation round failed). As a check, every `verify()` except healthy's was also run on an idle host with no fault injected, and every one correctly failed.

## Experiments

The first 6 experiments cover the topics listed in the PT2 idea. Seven more were added on 2026-12-13: memory allocators, cgroup CPU limits, disk I/O and I/O schedulers, and network throughput (socket buffers, latency, congestion control). Each answers one question with numbers from a controlled comparison, and can become one blog post.

| Experiment | Question | Method (control) | Main metrics | Needs |
| --- | --- | --- | --- | --- |
| false-sharing | How much slower is it when two threads write neighbouring variables? | lab-falseshare: counters packed into one cache line vs. 64B apart (and 128B, to cover adjacent-line prefetch); 1–N threads; perf c2c as supporting evidence | ops/s, speedup, perf c2c HITM | any multi-core machine |
| syscall-vdso | What does a system call really cost, and how much does the vDSO save? | exp-syscall (perf bench syscall basic as a reference): empty loop, `clock_gettime` via the vDSO, the same function through `syscall()`, `getppid`, 1-byte `read(/dev/zero)`; optionally switch the clocksource (tsc / hpet) | ns/op | anything; clocksource comparison x86 only |
| thp | What do transparent huge pages change for random access and for page faults? | exp-ptrchase: the same buffer with `MADV_HUGEPAGE` vs. `MADV_NOHUGEPAGE`; random pointer chase + first-touch time | ns per access, first-touch time, AnonHugePages | THP set to madvise or always |
| numa | How much slower is remote NUMA memory than local? | exp-ptrchase with `numactl --cpunodebind=0` + `--membind=0/1`: pointer chase (latency) and sequential reads (bandwidth) | ns per access, GB/s, remote/local ratio | ≥ 2 NUMA nodes, otherwise skipped |
| pagecache-reclaim | Once page cache fills memory, how much worse does allocation latency get? | Inside a memcg with `memory.max=512M`, exp-alloclat repeatedly allocates and touches 64M; the control has no file reads, the test has a background reader streaming a large file through the cache | per-allocation p50 / p99 / max, pgscan_direct | cgroup v2 |
| cpufreq-tail | How much does the CPU frequency governor change tail latency? | lab-latprobe under governor=performance vs. powersave/schedutil (switched via sysfs); optionally limit C-state depth | p50 / p99 of work_us and total_us | writable cpufreq (VMs usually have none), otherwise skipped |
| malloc | How do glibc malloc (ptmalloc), tcmalloc and jemalloc compare in throughput, CPU and memory? | exp-allocbench, the same binary plain and under `LD_PRELOAD` of each allocator (it prints which library provides `malloc`); workloads: thread-local churn, cross-thread frees (producer/consumer), fragmentation (fill, free 90%, refill with larger blocks) | Mops/s, CPU ns per op, sys %, page faults, RSS after each phase | tcmalloc/jemalloc packages, otherwise skipped |
| cgroup-cpu | With one CPU's worth of cgroup limit, what do 1, 2 and 4 threads of a CPU-bound program get? | exp-cpuwork (fixed work units) with no limit, `cpu.max` 1 CPU per 100 ms and per 10 ms, and `cpuset` on one CPU | units/s, CPUs used, unit latency p50 / p99 / p99.9 / max, `cpu.stat` throttling | root, cgroup v2 |
| disk-fio | How do block size, random vs sequential, read vs write, and direct vs buffered I/O change disk performance? | fio, psync at queue depth 1, on a prefilled 1G file: {randread, randwrite, read, write} × {4k, 64k, 1M} × {O_DIRECT, buffered (with `end_fsync` for writes)} | IOPS, MB/s, mean and p99 latency, CPU usr / sys | fio, python3, free space |
| io-scheduler | What does the block I/O scheduler change, for throughput and for latency under contention? | fio under none, mq-deadline, bfq and kyber (modules loaded if needed, the original restored): 4k random reads at queue depth 32 alone; a 4k queue-depth-1 probe next to 1M sequential reads, then writes | IOPS; the probe's IOPS, p50, p99; bulk MB/s | root, fio, python3, a disk with a selectable scheduler |
| socket-buffer | How much do TCP and UDP socket buffer sizes limit throughput? | iperf3 over lo with `-w` 16K–4M and without (autotuning), at RTT 0 / 10 / 50 ms (netem); one row with `rmem_max` at its default, where a 4M request is silently cut; UDP at 2 Gbit/s | Mbit/s vs. the window limit (buffer / RTT), granted buffer sizes, retransmits, UDP loss | root, iperf3, python3, tc |
| latency-throughput | How does network latency (RTT) change TCP and UDP throughput? | lo at MTU 1500 with offloads off; netem RTT 0–100 ms: iperf3 TCP bulk, TCP bulk with 0.1% loss (vs. the Mathis estimate), new-connection fetches of 64K / 1M / 16M, UDP at 500 Mbit/s | Mbit/s, time to last byte, retransmits, UDP loss | root, iperf3, python3, tc |
| tcp-congestion | How do reno, cubic and bbr compare across latency, loss, jitter, socket buffer and bottleneck queue? | iperf3 `-C` per connection (system default unchanged) over 8 network profiles on lo: LAN, 50 ms WAN, + 0.1% / 1% loss, + jitter, + 200K buffer, and a 100 Mbit/s tbf bottleneck with a 100 KB or 5 MB queue | Mbit/s, ratio to cubic, retransmits, mean RTT (queueing) | root, iperf3, python3, tc, tcp_bbr module |

Conventions for experiment results:

- Each run writes one CSV to `experiments/<name>/results/<hostname>-<date>.csv` and prints a Markdown table in the terminal.
- Each data point is repeated 5 times; reports give the median, min and max, to avoid single-run noise.
- The CSV header records the environment: kernel version, CPU model, core count, virtualisation, THP / governor settings.
- Conclusions in a README must state the environment they were measured in. Numbers from VMs are labelled as such and not mixed with bare-metal numbers.
- An experiment that changes system settings (sysctls, lo's MTU and offloads, qdiscs, the disk scheduler, kernel modules) restores them on exit, also on failure. The settings that matter for the result go into the CSV header.
- Remove effects that are not the subject. Examples from the network experiments: lo's GSO made netem drop whole 64 KB packets; lo's 1000-packet backlog dropped slow-start bursts; the TCP metrics cache carried one run's `ssthresh` into the next; netem's own `limit` did not bound its queue. Each was found by a result that did not fit, and fixed before the data was kept.

## Tool choices

Rule: use a stock tool whenever there is one; write a small C demo only where there is none; bash is the single entry point. Stock tools give trustworthy results, readers can reproduce them, and there is nothing to maintain. Hand-written demos are used only where stock tools "cannot produce this behaviour" or "cannot produce the control group".

### Stock tools

| Tool | Used for | Used by |
| --- | --- | --- |
| stress-ng | CPU, scheduling and memory load: `--cpu` `--null` `--switch` `--hrtimers` `--exec` `--vm` `--stream`. Notes: `--vm-bytes` is the total across all vm workers, and `N%` means a percentage of *free* memory, not of available memory; stressors change between versions (0.13 on the arm64 VM, 0.20 on x86), so each is checked on both | most CPU and memory scenarios, membw-noisy-neighbor |
| fio | Disk load and IO latency percentiles: direct random writes, fdatasync, mmap random reads | io-latency, fsync-storm, page-cache-thrash, memory-pressure, thp-compaction; disk-fio, io-scheduler |
| dd | The simplest sequential buffered / direct writes | dirty-writeback-stall, cgroup-io-throttle |
| bash builtin `[ -e ]` | One stat() per call without forking, to create huge numbers of negative dentries | dentry-bloat |
| tc netem, tbf | Loss, delay, jitter; tbf for a rate-limited bottleneck with a queue bounded in bytes | net-loss, net-delay-jitter, tcp-small-buffers; socket-buffer, latency-throughput, tcp-congestion |
| iptables + conntrack | Filling the connection tracking table | conntrack-full |
| netperf | TCP_RR request/response latency (victim) | net-loss, net-delay-jitter |
| iperf3 | TCP throughput, high-pps UDP; `-w` buffer sizes, `-C` congestion control | tcp-small-buffers, udp-rcvbuf-overflow, softirq-hotspot; socket-buffer, latency-throughput, tcp-congestion |
| cyclictest (rt-tests) | Scheduling wakeup latency victim; reports avg / max and a histogram | CPU scenarios |
| perf | `bench sched pipe` and `bench syscall basic` as references; tracepoint counts in verify | context-switch-storm, syscall-vdso, dirty-writeback-stall |
| numactl | Binding to NUMA nodes | numa |
| tcmalloc, jemalloc (distribution packages) | Swapped in with `LD_PRELOAD`, so one benchmark binary runs under each allocator | malloc |
| cgroup v2 (writing /sys/fs/cgroup directly) | cpu.max, cpuset, memory.high / max, io.max | cgroup-throttle, memcg-reclaim, page-cache-thrash, cgroup-io-throttle, pagecache-reclaim, cgroup-cpu |

Observation and diagnosis tools (sysstat, perf, bpftrace, bcc) are not used for injection; they appear only as suggested commands in `#@ observe`.

### Hand-written C demos (only where stock tools fall short)

All demos share `workloads/common.h` (timing, sampled percentiles, size parsing, CPU work calibration). Each is a single file built with `cc -O2 -pthread`. Workloads become `bin/lab-<name>`, so their process names start with `lab-` for `pgrep -f`; experiment benchmarks become `bin/exp-<name>`.

| Demo | What it does | Why stock tools fall short | Used by |
| --- | --- | --- | --- |
| lab-latprobe | Wakes on a timer, does a fixed amount of CPU or memory work, prints wake / work / total p50, p99 and max every second. Calibrates the work at start and prints the loop count; `-l` reuses a count, so a run under load does the same work as the baseline | cyclictest measures only wakeup latency, not "the same work takes longer" (preemption, frequency scaling, cache misses) | membw-noisy-neighbor, cpufreq-tail |
| lab-falseshare | One counter per thread; `--pad` sets whether each counter gets its own cache line | Needs a control that is "the same program, only the memory layout differs" | false-sharing scenario and experiment |
| lab-lockconvoy | Threads contend for one mutex and sleep while holding it; reports lock wait time | stress-ng --mutex does not sleep with the lock held, so it shows high CPU rather than a lock convoy | lock-contention |
| lab-memleak | mallocs and touches memory at a fixed rate, never frees | stress-ng's memory stressors free memory, so they cannot produce slow linear RSS growth | memory-leak |
| lab-fdleak | Opens files at a fixed rate without closing them, then keeps reporting EMFILE | stress-ng --open closes everything at the limit and starts over, which is not a leak | fd-leak |
| lab-sockdemo | TCP server (tunable backlog and accept delay, optionally never closes) + client (short connections, errors counted by errno) | Stock servers cannot tune the backlog or accept rate; netperf exits on a connect error | listen-overflow, close-wait-leak, ephemeral-port-exhaustion, conntrack-full |
| lab-thpalloc | Repeatedly maps and touches memory with MADV_HUGEPAGE, timing each 2 MiB fault | stress-ng 0.13's `--vm-madvise hugepage` gets no huge pages in practice | thp-compaction |
| exp-syscall | ns/op of `clock_gettime` through the vDSO vs. really entering the kernel, and similar calls | perf bench syscall measures only getppid and cannot compare with the vDSO | syscall-vdso |
| exp-ptrchase | Random pointer chase and sequential reads, optional madvise hugepage, used with numactl node binding | lmbench lat_mem_rd is not widely packaged and has no madvise option; Intel MLC is x86-only | thp, numa |
| exp-alloclat | Repeatedly allocates and touches 64M, records percentiles of the time per round | No stock tool measures "one allocation plus its page faults" | pagecache-reclaim |
| exp-allocbench | malloc workloads (thread-local churn, cross-thread frees, fragmentation) with throughput, CPU time, page faults and RSS per phase; prints which library provides `malloc` | Allocator benchmarks either link one allocator or measure only throughput, not RSS after freeing | malloc |
| exp-cpuwork | T threads run fixed CPU work units; prints units/s, CPUs used and the latency of one unit up to p99.9 | stress-ng --cpu reports throughput only, and a quota stall shows only in the tail of per-unit latency | cgroup-cpu |

C rather than C++: the demos are small, and C has the fewest build dependencies. They can move to C++ if that ever helps.

## Safety and environment

Scenarios should run only in a disposable Linux VM or privileged container: they change sysctls, tc and cgroups and generate real load. `lab run` refuses to run on non-Linux or without root.

### Saving and restoring state

- The first time `set_sysctl` / `set_file` changes a value, the original is saved to `/var/tmp/linux-perf-lab/orig<path>`; `teardown()` restores it from there and deletes the record. The state lives on disk because setup and teardown run in different processes (perfdiag does the same).
- cgroups are always created as `/sys/fs/cgroup/lab-<scenario>`; teardown writes `cgroup.kill` (on old kernels, kills each process) and then rmdirs it.
- tc only touches lo's root qdisc, and teardown deletes it. If lo already has a non-default qdisc, the scenario refuses to run rather than overwrite someone else's setup.
- iptables rules carry a `lab-` comment, are inserted and deleted explicitly, and their delete loops are bounded.
- `lab run` traps EXIT / INT / TERM so teardown runs on every exit path; `lab stop` from another terminal is the fallback.
- After teardown, `lab` checks for leftovers: saved originals not restored, `lab-*` cgroups, netem on lo, iptables rules tagged `lab-`, scratch files, and stray processes: programs from `bin/`, `fio --name=lab-*`, and anything using the scratch directory. Any leftover fails the run, and stray processes are then killed so they cannot disturb the next run. (fio moves its job processes into a new session, so the process group kill misses them; one such fio once kept writing for 45 minutes and made a later scenario fail.)
- Resource limits: memory-pressure holds at most 85% of MemAvailable; memory-leak stops at 50% of MemTotal; dentry-bloat creates up to 2M names per CPU; thp-compaction writes a scratch file about the size of MemAvailable (capped at free disk space minus 1 GiB); other disk scenarios write at most a few GiB.

### Environments

| Environment | Scenarios available | Limits |
| --- | --- | --- |
| VirtualBox / KVM / cloud VM (recommended) | all | cpufreq-tail and numa are usually skipped (no cpufreq, single node) |
| Bare metal | all | only on a test machine that can be rebuilt at any time |

Containers, Docker Desktop included, are not supported: scenarios change kernel-wide settings (sysctls, cgroups, tc, iptables) that every container on the host shares, and an overlay root file system breaks the disk scenarios. Use a VM instead.

Before running, `lab check` lists: kernel version, whether cgroup v2 is mounted, whether PSI is enabled, whether the `sch_netem` and `nf_conntrack` modules load, THP mode, NUMA node count, whether cpufreq is writable, and which scenarios will be skipped as a result.

### Using it with perfdiag

```bash
export LAB_ROOT=$HOME/linux-performance-lab
sudo env LAB_ROOT=$LAB_ROOT perfdiag eval -scenarios $LAB_ROOT/scenarios -yes -o eval-lab
```

Scenarios that prepare data first declare `# ready: SECONDS` and call `lab_ready`, which creates the file named by `READY_FILE`; both `lab` and perfdiag eval pass that variable and wait for the file before the warmup.

perfdiag runs a scenario as `bash -c 'source <temp file>; setup'`, so the script cannot find its own directory. The shared library is therefore found through the `LAB_ROOT` environment variable, which must survive `sudo`: pass it with `sudo env LAB_ROOT=...` (`sudo -E` also works with classic sudo, but not with sudo-rs, the default since Ubuntu 25.10).

### First full perfdiag eval (2026-12-09)

arm64 VM, gpt-5, `-max-turns 8 -max-duration 5`: 27 of 30 passed, one errored; 2 h 37 min, 1.49 M tokens. Three of the four misses were the lab's or the setup's fault, and pass after fixing them (single reruns):

| Scenario | First run | What was wrong | Fix | Rerun |
| --- | --- | --- | --- | --- |
| thp-compaction | error: no process matched `pid` | perfdiag waited a fixed warmup; setup was still filling the page cache | `# ready:` header and `READY_FILE`, honoured by perfdiag eval and `lab` | pass |
| syscall-storm | judge 6/10 | the root cause named only write(); `strace -c` shows ~14 calls per loop, write 7% | root cause lists the mix and says that disk I/O claims are wrong (fdatasync fails at once) | 10/10 |
| healthy | judge 2/10 | the VM had run scenarios for days without a reboot; since-boot counters (688 M UDP receive-buffer errors, 4.3 M softnet drops) read as a risk | reboot before an eval | 10/10 |
| membw-noisy-neighbor | judge 2/10 | no PMU in the VM: no cache-miss or bandwidth counters; perfdiag blamed CPU pinning with high confidence | none in the lab; a perfdiag gap | — |

So 30 of 31. The two real lessons are for perfdiag: since-boot totals need to be treated as hints, not findings, more firmly than its prompt does now (the same counters scored 9/10 in a smoke run and 2/10 here); and without a PMU it should recognise memory-bandwidth contention by its shape (same work takes longer, the victim's CPU is not busy, neighbours stream memory) or lower its confidence.

**Rechecks (2026-12-10)**, after perfdiag's fixes (`cpu_counters`; the health-check verdict rests on present evidence; the slower-but-not-waiting pattern in the prompt), three runs each: healthy 3/3, syscall-storm 3/3, thp-compaction 3/3, membw-noisy-neighbor 2/3. membw's two passes used `cpu_counters`, saw that the VM has no hardware counters, kept memory-bandwidth contention as the cause and lowered confidence to medium; the miss blamed interrupts on the victim's CPU instead. The five scenarios moved from perfdiag passed 5/5 on their first eval in the lab.

The membw miss counted interrupts instead of timing them: about 600 SCHED softirqs per second on the victim's CPU, a fraction of 1% of its time, taken as the cause. A second round told perfdiag to judge interrupts by %irq + %soft, to name the busy neighbours and what they run, and to name the responsible process or socket in the summary. udp-burst had lost points for not naming the socket for a different reason: the lab's iperf3 server opened a new socket for every burst and closed it after, so `ss` had no socket to show; it now uses one long-lived python3 receiver. Three runs each afterwards: membw-noisy-neighbor 3/3 (all 10), udp-burst 3/3, softirq-hotspot 3/3 (the check that the interrupt rule does not hide a real softirq problem).

The run also found a stray fio from dirty-writeback-stall, left by perfdiag's teardown for two hours; `lab verify` caught it later as a leftover. It could not be reproduced, so teardowns now escalate to KILL (`stop_procs`).

## Milestones and open questions

The work proceeds in four stages. As of 2026-12-09, stages 1 and 2 are done, stage 3 is nearly done, and stage 4 has its first full perfdiag eval (30 of 31 after fixes; see above).

- **Stages 1 and 2**: the `lab` command, `lib/scenario.sh`, 10 C demos and all 31 scenarios are written. A full `lab verify` passes 31 of 31 with no leftovers on both test hosts: an arm64 VM (VirtualBox on Apple silicon, Ubuntu 22.04, kernel 6.8, 4 vCPU, 3.8 GB) and an x86-64 AWS EC2 c5a.xlarge (AMD EPYC 7R32, Ubuntu 26.04, kernel 7.0, 4 vCPU, 7.6 GB, EBS disk). Margins are thin on x86 for fork-storm, softirq-hotspot and membw-noisy-neighbor (within 20% of the threshold); README lists the measured values. Since then (2026-12-10) five scenarios moved over from perfdiag, making 36; they pass on the arm64 VM and on an x86 t2.medium (2 vCPU), where three checks had to change: arp-unreachable checks failed resolutions instead of queue drops, fork-storm's threshold scales with the CPU count (150/s per CPU, which also clears its thin x86 margin: 1.1 k/s against 600 on the c5a), and membw-noisy-neighbor skips with fewer than 2 CPUs outside the victim's core. A full 36-scenario run on one 4-vCPU x86 host is still to do. The other two thin margins were reworked on a c3.2xlarge (8 vCPU), where both old checks failed outright: softirq-hotspot is now judged by CPU0's softirq time instead of its share of the NET_RX count, and membw-noisy-neighbor sizes the service's working set to the L3; three runs each pass with wide margins there and on the arm64 VM.
- **Stage 3**: all 6 experiments are written. false-sharing, syscall-vdso, thp and pagecache-reclaim have data from three CPUs: Apple silicon (VM), Intel Skylake-SP (AWS Lightsail; syscall-vdso and false-sharing only) and AMD Zen 2 (AWS EC2), written up in their READMEs with the CSVs in `results/`. numa and cpufreq-tail need bare metal: every host so far had one NUMA node and no writable cpufreq. Seven more experiments were added on 2026-12-13 (malloc, cgroup-cpu, disk-fio, io-scheduler, socket-buffer, latency-throughput, tcp-congestion); so far they have data from the arm64 VM only. Their x86 runs are still to do, malloc first.

### What the second platform found

The first x86 run failed 6 of 31 scenarios that all passed on the arm64 VM, and found one bug that affected both. None of them showed up on a single machine, which is the main argument for verifying on at least two different hosts.

| Problem | Why the first host hid it | Fix |
| --- | --- | --- |
| lab-latprobe recalibrated its work at every start, so a run started under load did less work and hid the slowdown | on the VM, calibration happened to finish before the neighbour ramped up | calibrate once, reuse with `-l` (also needed by cpufreq-tail) |
| A fixed warmup is too short when setup writes gigabytes first | fast host-cached virtual disk | `lab_ready` / `lab_unready`, declared by `# ready:`; perfdiag eval honours it too (`READY_FILE`) |
| `stress-ng --vm-bytes` is the total across workers; the scenario halved it again | the small VM ran out of memory anyway | pass the total |
| Reclaim comes in bursts several seconds apart | constant reclaim on the small VM | 10 s window |
| fio drops the file's page cache before a job (`invalidate=1`) | fast disk refilled the cache within seconds | `--invalidate=0` |
| EBS has a write-through cache, so the kernel sends no flushes | local disk with a volatile cache | count small sync writes instead |
| stress-ng 0.20's `--get` includes blocking calls | stress-ng 0.13 on the VM | `--null` |
| fio jobs escape the process group kill; one kept writing after its scenario ended | its extra writes did not trip any check on the VM | kill it in teardown (`stop_procs`: TERM, then KILL after 5 s, since one job under perfdiag outlived a single TERM); `lab` looks for stray processes |
| `lab setup` did not install libc headers | already installed on the VM | `libc6-dev` / `glibc-devel` |
| `sudo -E` is refused by sudo-rs (Ubuntu 25.10 and later) | classic sudo on Ubuntu 22.04 | `sudo env LAB_ROOT=...` |

```
[1 Skeleton & migration] ──▶ [2 More scenarios] ──▶ [3 Experiments]      ──▶ [4 Evaluation & content]
 lab CLI and libraries        remaining 24 scenarios  13 experiments, run.sh  full perfdiag eval
 lab setup installs tools     remaining C demos       one data set each on     pass rate per scenario
 migrate inject.sh scenarios  lab check                arm64 and x86 hosts     blog series
                                                      results in READMEs
       ◇                          ◇                        ◇                       ◇
 verify passes on a VM        verify ≥ 90% on a VM    every experiment has     first blog post
                                                      numbers and a conclusion  published
```

Each stage has a gate (◇) based on `lab verify` or experiment data; the next stage starts only after the gate is passed.

### Open questions

- [x] Language: everything in the repository (README, DESIGN, scenario texts, code) is in English. Decided 2026-12-09.
- [x] Relationship with perfdiag: perfdiag ships no scenarios of its own any more; `perfdiag eval` reads this lab's (`$LAB_ROOT/scenarios`). Decided 2026-12-10. Of its 17, 12 already had a lab counterpart (their extra `expect`/`tools` lines were merged in) and 5 moved here: arp-unreachable, iptables-syn-drop, slow-peer, udp-burst, tcp-window-scaling-off (perfdiag's tcp-tuning; window scaling off is a different fault from tcp-small-buffers).
- [ ] thp-compaction: compact_stall varied from about 190 to 3,600 per 3s between runs on the VM. Keep it as a scenario, or move it into the thp experiment only?
- [x] `lab run -r`: record per-second metrics from a baseline before the fault to recovery after it, and chart them (`lab plot`). Added 2026-12-09, for blog charts.
- [ ] Test environments: is there a machine with several NUMA nodes or tunable cpufreq? Without one, the numa and cpufreq-tail experiments have a method but no data.
