# syscall-vdso

**Question:** what does one system call really cost, and how much does the vDSO save?

## Method

`exp-syscall` times calls that do almost no work, so the time is the transition itself. Each op runs millions of times; the best of 5 runs is one sample, and `run.sh` takes the median of 5 samples.

- `empty loop`: the loop overhead, for reference.
- `clock_gettime vDSO` and `gettimeofday vDSO`: answered in user space from the vDSO data page, with no kernel entry.
- `clock_gettime syscall`: the same call forced through `syscall(SYS_clock_gettime)`, so the difference to the vDSO row is the price of entering the kernel.
- `getppid syscall`: about the cheapest real system call.
- `read 1B /dev/zero` and `write 1B /dev/null`: a system call plus file-descriptor and VFS overhead.

The clocksource (`tsc`, `hpet`, `arch_sys_counter` …) and CPU vulnerability mitigations change these numbers a lot, so both are recorded in the CSV header. On x86 hosts, comparing `tsc` with `hpet` is a good follow-up: switch `/sys/devices/system/clocksource/clocksource0/current_clocksource` and run again.

```bash
./lab exp run syscall-vdso
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-09. A VM shares its host's cache and memory system, so treat these as one data point, not as properties of the CPU. Clocksource `arch_sys_counter`, default mitigations.

| op | ns per call |
| --- | --- |
| empty loop | 0.8 |
| clock_gettime vDSO | 15.2 |
| gettimeofday vDSO | 15.6 |
| clock_gettime syscall | 165.4 |
| getppid syscall | 135.4 |
| read 1B /dev/zero | 170.7 |
| write 1B /dev/null | 163.2 |

Median of 5 samples, each the best of 5 runs ([CSV](results/ubuntu2204-20261209-013145.csv)). `perf bench syscall basic` agrees: 133 ns/op.

- Entering the kernel at all costs about 130 ns here; `getppid` does almost nothing else.
- The vDSO makes `clock_gettime` about 11× cheaper (15 vs 165 ns). The vDSO time itself is mostly reading the virtual counter, which is slow under virtualization; on bare metal it is typically a few ns.
- A 1-byte `read`/`write` costs only ~30 ns more than `getppid`: for small I/O the transition, not the work, is the cost. That is the case for batching (`readv`, larger buffers, `io_uring`) and the reason syscall-storm in the scenarios shows up as %sys rather than as I/O.

