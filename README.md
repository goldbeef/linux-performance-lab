# linux-performance-lab

Reproducible Linux performance problems, one command each. `lab run <scenario>` injects a fault with a known root cause, proves with kernel counters that the fault is really happening, and undoes every system change afterwards. `lab exp run <experiment>` measures what a kernel mechanism costs, with a control group.

The lab has two halves:

- **Fault scenarios** (`scenarios/`, 31): a symptom, a known root cause, a self-check. Use them to practise diagnosis, as an eval set for diagnosis tools (they are drop-in compatible with `perfdiag eval`), or as material for "symptom → tool → root cause" write-ups.
- **Experiments** (`experiments/`, 6): one question each ("how much does false sharing cost?"), answered with numbers.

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
sudo ./lab verify          # self-test every scenario (~12 minutes)
```

Requirements: Linux with cgroup v2, bash, make, a C compiler, and per scenario the tools in its `requires` line. Tested on Ubuntu 22.04, kernel 6.8, arm64 (VirtualBox, 4 vCPU, 3.8 GiB).

## Commands

| Command | What it does |
| --- | --- |
| `lab list [-c CATEGORY] [-t TAG]` | List scenarios by category (`cpu`, `memory`, `disk`, `network`, `baseline`); `-t app-bug` lists those whose root cause is application code |
| `lab info NAME` | Symptom, root cause, the keywords a diagnosis must contain, commands to watch it, system changes |
| `sudo lab run NAME [-d SEC] [-y] [-q]` | Inject the fault for SEC seconds (default 300) or until Ctrl-C. `-y` skips the confirmation, `-q` hides the live log |
| `sudo lab verify [NAME...] [-v]` | Run each scenario briefly and check with `verify()` that the fault happens and teardown leaves nothing behind |
| `sudo lab stop` | Stop the running scenario (from another terminal) and clean up |
| `lab check` | Kernel features, tools, and which scenarios can run here |
| `sudo lab setup` | Install the tools and build the C demos |
| `lab exp list` / `sudo lab exp run NAME` | Run an experiment; results go to `experiments/NAME/results/` |

## Scenarios

Grouped by the subsystem where the symptom shows (the USE-method order of investigation). `app-bug` marks scenarios whose root cause is in application code. "Injected with" names the tool; `lab-*` are the small C demos in `workloads/`, written only where no stock tool can produce the behaviour.

"Verified by" is the signal `lab verify` checks. The numbers are from one `lab verify` run on the test VM.

### CPU and scheduling (9)

| Scenario | Injected with | Verified by (measured) |
| --- | --- | --- |
| cpu-saturation | `stress-ng --cpu 2×nproc` | runnable tasks 9 on 4 CPUs, CPU 100% busy |
| cgroup-throttle | cgroup `cpu.max 20000 100000` + `stress-ng --cpu 2` | nr_throttled +30 in 3s while the host is 94% idle |
| cpu-pinned-contention | `stress-ng --cpu 8 --taskset 0` | CPU0 100% busy, other CPUs 100% idle |
| syscall-storm | `stress-ng --get` | 87% of CPU time in system mode |
| context-switch-storm | `stress-ng --switch` | 3.6 M context switches/s |
| wakeup-storm | `stress-ng --hrtimers` | 92 k interrupts/s (idle: ~120/s) |
| fork-storm | `stress-ng --exec` (as nobody: it refuses root) | 9.7 k new processes/s |
| false-sharing | `lab-falseshare` | padded counters 3.9× faster than packed, CPU 100% |
| lock-contention `app-bug` | `lab-lockconvoy` (sleeps while holding a mutex) | 15 of 17 threads in futex wait, process 96% idle |

### Memory (7)

| Scenario | Injected with | Verified by (measured) |
| --- | --- | --- |
| memory-pressure | `stress-ng --vm` holding 85% of MemAvailable + a buffered `fio` reader | 87 k pages reclaimed in 3s |
| memcg-reclaim | cgroup `memory.high=150M` + `stress-ng --vm 400M` | memory.events `high` +137 in 3s, host has 3.1 GB available |
| memory-leak `app-bug` | `lab-memleak` (20 MB/s, never freed) | RSS +98 MB in 5s |
| page-cache-thrash | cgroup `memory.max=128M` + `fio --ioengine=mmap` random reads of 512M | 22 k major faults in 3s in the cgroup |
| thp-compaction | THP `defrag=always`, page cache filling RAM, `lab-thpalloc` | compact_stall +3.6 k in 3s |
| dentry-bloat | shell loops testing for missing files (`[ -e ]`, no fork) | 3.4 M negative dentries |
| membw-noisy-neighbor | `stress-ng --stream` beside `lab-latprobe -m 64M` | the same work takes 1.9× longer |

### Disk and file system (5)

| Scenario | Injected with | Verified by (measured) |
| --- | --- | --- |
| io-latency | `fio` 4k random direct writes, iodepth 64 × 4 | disk 97% utilised |
| fsync-storm | `fio --fdatasync=1` × 16 jobs | 866 flushes/s |
| dirty-writeback-stall | `vm.dirty_bytes=8M` + `dd` buffered writes | 3.6 k `balance_dirty_pages` throttling events in 3s |
| cgroup-io-throttle | cgroup `io.max wbps=1048576` + `dd oflag=direct` | cgroup writes 1024 KB/s, disk 100% idle |
| fd-leak `app-bug` | `ulimit -n 1024` + `lab-fdleak` | 1024 open fds, EMFILE in the log |

### Network, all on loopback (9)

| Scenario | Injected with | Verified by (measured) |
| --- | --- | --- |
| net-loss | netem `loss 5% delay 20ms` + `netperf` | 22 retransmitted segments in 3s |
| net-delay-jitter | netem `delay 50ms 30ms` + `netperf TCP_RR` | ping RTT 99 ms |
| listen-overflow | `lab-sockdemo server -b 4 -a 100` + 32 short-connection clients | ListenOverflows +54 in 3s |
| close-wait-leak `app-bug` | `lab-sockdemo server -n` (never closes) | 2155 CLOSE-WAIT sockets |
| ephemeral-port-exhaustion | `ip_local_port_range` 200 ports, `tcp_tw_reuse=0`, `lab-sockdemo client` | 200 TIME-WAIT sockets (every port), EADDRNOTAVAIL in the log |
| conntrack-full | `nf_conntrack_max=256`, conntrack on lo only | table 256/256, conntrack drops |
| tcp-small-buffers | `tcp_rmem` max 16K + netem 20ms + `iperf3` | 198 KB/s over loopback |
| udp-rcvbuf-overflow | `iperf3 -u -b 1G -w 4K` | 47 k Udp RcvbufErrors in 3s |
| softirq-hotspot | lo `rps_cpus=1` + 3 small-packet `iperf3 -u` streams | 83% of NET_RX softirqs on CPU0 |

### Baseline (1)

| Scenario | Injected with | Verified by |
| --- | --- | --- |
| healthy | nothing | CPU idle; a diagnosis should find no problem (false-positive check) |

## Experiments

| Experiment | Question | Needs |
| --- | --- | --- |
| [false-sharing](experiments/false-sharing/) | How much slower is it when threads write neighbouring variables in one cache line? | 2+ CPUs |
| [syscall-vdso](experiments/syscall-vdso/) | What does one system call cost, and how much does the vDSO save? | anything |
| [thp](experiments/thp/) | What do transparent huge pages change for random access and for page faults? | THP not `never` |
| [numa](experiments/numa/) | How much slower is memory on the other NUMA node? | 2+ NUMA nodes |
| [pagecache-reclaim](experiments/pagecache-reclaim/) | Once page cache fills memory, how much slower does getting new memory become? | root, cgroup v2 |
| [cpufreq-tail](experiments/cpufreq-tail/) | How much does the CPU frequency governor change tail latency? | writable cpufreq (usually bare metal) |

Each experiment's README has the method and the results measured so far, with the environment they were measured in. `REPEAT=N` (default 5) sets the repetitions per data point; tables report median, min and max. An experiment whose requirements are not met prints `skip:` and why.

## How a run works

1. Check: Linux, root, the `requires` commands, and the scenario's own `check()` (e.g. "needs a real block device").
2. Show the system changes it will make (`#@ changes`) and ask, unless `-y`. Build the C demos if needed.
3. Write `runs/<time>-<name>/meta.json`: symptom, root cause, start time, host. This is the answer key.
4. Start `setup()` in its own session and process group; its output goes to `setup.log` and is shown live.
5. After the warmup, run `verify()` and print its evidence; print suggested commands to watch the fault.
6. Wait for the duration, Ctrl-C or `lab stop`; kill the process group; run `teardown()`.
7. Check for leftovers (unrestored sysctls, `lab-*` cgroups, netem on lo, iptables rules tagged `lab-`, stray demo processes, scratch files). Any leftover marks the run as failed.

## Using it with perfdiag

Scenario headers use the same `# key: value` format as [perfdiag](../ai-performance-assistant) `eval`; lab-only metadata uses `#@ key: value`, which perfdiag ignores. perfdiag sources scenarios from a temp file, so the shared library is found through `LAB_ROOT`:

```bash
export LAB_ROOT=$HOME/linux-performance-lab
sudo env LAB_ROOT=$LAB_ROOT perfdiag eval -scenarios $LAB_ROOT/scenarios -yes -o eval-lab
```

Every scenario has `symptom`, `root_cause`, `expect` keywords and, where it makes sense, a `pid` pattern for `{pid}`.

## Safety

- Run only on a machine you can rebuild. `lab run` refuses to run on non-Linux or without root.
- Saved originals live in `/var/tmp/linux-perf-lab/orig*` until restored, so `teardown()` works even when it runs in another process (as under perfdiag).
- Network scenarios only touch `lo`. A netem qdisc is never put over an existing non-default qdisc. `conntrack-full` tracks loopback traffic only, so a full table cannot cut off SSH. `ephemeral-port-exhaustion` narrows the port range for the whole host while it runs.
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
teardown() { ...; }   # undo system changes; idempotent
verify()   { ...; }   # optional: print evidence, return 0 if the fault is happening
check()    { ...; }   # optional: print why it cannot run here and return 1
```

Prefer stock tools; write a C demo in `workloads/` only when no tool produces the behaviour, and say why in its header. `lib/scenario.sh` has helpers for saving/restoring sysctls and sysfs files, cgroup v2, netem on lo, counter deltas, PSI, and latency victims (cyclictest, netperf TCP_RR). Verify against rates in a sampling window, never since-boot totals, so leftovers from an earlier run cannot pass the check.

## Layout

```
lab                   entry point (bash)
lib/scenario.sh       helpers for scenarios
lib/exp.sh            helpers for experiments
scenarios/*.sh        fault scenarios
workloads/*.c         C demos -> bin/lab-*
experiments/*/        run.sh, README.md, bench sources -> bin/exp-*, results/*.csv
runs/                 one directory per scenario run: meta.json, setup.log, verify.txt
```
