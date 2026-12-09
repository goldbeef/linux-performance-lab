# false-sharing

**Question:** how much slower is it when threads write neighbouring variables that share a cache line?

## Method

`lab-falseshare` starts one thread per CPU (pinned, thread i on CPU i). Each thread increments only its own 64-bit counter in a loop. The only thing that changes between runs is how far apart the counters are:

| pad | layout |
| --- | --- |
| 0 | counters 8 bytes apart: all of them in one cache line |
| 64 | one 64-byte line per counter |
| 128 | two lines per counter, which also defeats adjacent-line (spatial) prefetch |

Thread counts: 1, 2, 4, … up to the CPU count. Each point runs 2 s, 5 times; the table shows the median and the ratio to pad=128.

```bash
sudo ./lab exp run false-sharing          # REPEAT=5 SECS=2 by default
perf c2c record -- bin/lab-falseshare -t 4 -p 0 -d 5 && perf c2c report --stdio   # see the HITM lines (needs a PMU)
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-09. A VM shares its host's cache and memory system, so treat these as one data point, not as properties of the CPU.

| threads | pad 0 (shared line) | pad 64 | pad 128 | pad 0 vs pad 128 |
| --- | --- | --- | --- | --- |
| 1 | 2267 | 1866 | 2198 | 1.03× |
| 2 | 1549 | 3869 | 3728 | 0.42× |
| 4 | 1417 | 4667 | 5597 | 0.25× |

Mops/s, median of 5 runs of 2 s ([CSV](results/ubuntu2204-20261209-013004.csv)).

- With one thread the layout does not matter (all within noise).
- With the counters in one line, adding threads makes the *total* slower: 2 threads do 32% fewer increments than 1, 4 threads 37% fewer. Each write has to take the line away from the other cores first.
- With separate lines, throughput scales: 4 threads at 128-byte spacing do 2.5× one thread, 4× the shared layout.
- 64 bytes per counter is not quite enough at 4 threads (0.83× of 128, and a wide min-max spread). Neighbouring lines still interfere, most likely through adjacent-line prefetch, which is why some libraries pad to 128 bytes rather than 64 (Folly's `hardware_destructive_interference_size` is 128 on x86-64).

### x86-64: AWS, Skylake-SP

AWS Lightsail instance, Intel Xeon Platinum 8175M (Skylake-SP) @ 2.5 GHz, 2 vCPU under KVM, 412 MB, Ubuntu 24.04, kernel 7.0.0-1018-aws, 2026-12-09. The machine was serving light network traffic during the runs.

| threads | pad 0 (shared line) | pad 64 | pad 128 | pad 0 vs pad 128 |
| --- | --- | --- | --- | --- |
| 1 | 554 | 560 | 562 | 0.99× |
| 2 | 165 | 1057 | 1046 | 0.16× |

Mops/s, median of 5 runs of 2 s ([CSV](results/ip-172-26-0-172-20261209-033750.csv)).

- With two threads on one cache line the slowdown is 6.3×, worse than on the Apple-silicon VM (2.4× at 2 threads): two threads together do 3.4× *less* work than one thread alone.
- Here 64-byte padding is enough: pad 64 and pad 128 are equal, unlike the 4-thread result above.
- Only 2 vCPUs, so the 4-thread case could not be measured. They are hyperthreads or separate cores depending on how the hypervisor schedules them, which is not visible from inside the guest.
