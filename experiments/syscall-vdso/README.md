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

### x86-64: AWS, Skylake-SP

AWS Lightsail instance, Intel Xeon Platinum 8175M (Skylake-SP) @ 2.5 GHz, 2 vCPU under KVM, 412 MB, Ubuntu 24.04, kernel 7.0.0-1018-aws, 2026-12-09. The machine was serving light network traffic during the runs. Clocksource `tsc`. Meltdown mitigation is PTI (page-table isolation), Spectre v2 uses retpolines.

| op | ns per call | VM on Apple silicon (above) |
| --- | --- | --- |
| empty loop | 1.5 | 0.8 |
| clock_gettime vDSO | 23.2 | 15.2 |
| gettimeofday vDSO | 24.4 | 15.6 |
| clock_gettime syscall | 507.5 | 165.4 |
| getppid syscall | 431.7 | 135.4 |
| read 1B /dev/zero | 525.9 | 170.7 |
| write 1B /dev/null | 499.7 | 163.2 |

Median of 5 samples ([CSV](results/ip-172-26-0-172-20261209-033441.csv)). `perf bench syscall basic`: 428 ns/op.

- Entering the kernel costs about 430 ns here, more than 3× the Apple-silicon VM. Most of it is the mitigations for this CPU generation: with PTI every kernel entry and exit switches page tables (CR3), and retpolines slow every indirect call inside the kernel. The 2.5 GHz clock accounts for only a small part.
- The vDSO avoids all of that: `clock_gettime` is 22× cheaper through the vDSO (23 vs 508 ns). On older CPUs that need PTI, cutting system calls pays off even more than on new ones.

### x86-64: AWS, AMD Zen 2

AWS EC2 c5a.xlarge: AMD EPYC 7R32 (Zen 2), 4 vCPU = 2 cores × 2 SMT threads, 7.6 GB, Ubuntu 26.04, kernel 7.0.0-1021-aws, 2026-12-09. Idle apart from the experiment. Clocksource `tsc`. No PTI (Zen 2 is not affected by Meltdown); retbleed is mitigated with return thunks.

| op | ns per call | Intel Skylake-SP (above) | Apple-silicon VM (above) |
| --- | --- | --- | --- |
| empty loop | 1.4 | 1.5 | 0.8 |
| clock_gettime vDSO | 27.1 | 23.2 | 15.2 |
| gettimeofday vDSO | 26.9 | 24.4 | 15.6 |
| clock_gettime syscall | 276.3 | 507.5 | 165.4 |
| getppid syscall | 158.2 | 431.7 | 135.4 |
| read 1B /dev/zero | 333.8 | 525.9 | 170.7 |
| write 1B /dev/null | 306.8 | 499.7 | 163.2 |

Median of 5 samples ([CSV](results/ip-172-31-47-82-20261209-050405.csv)).

- An empty system call costs 158 ns, a third of the Skylake host's 432 ns. The difference is mostly PTI: Zen 2 does not need page-table isolation, Skylake does.
- `clock_gettime` through the kernel costs more than `getppid` here (276 vs 158 ns), unlike on the other hosts: the clock read itself is expensive inside the kernel on this VM. The vDSO saves 10×.
