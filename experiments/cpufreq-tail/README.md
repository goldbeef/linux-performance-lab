# cpufreq-tail

**Question:** how much does the CPU frequency governor change tail latency?

## Method

`lab-latprobe`, pinned to CPU 1, wakes up every 1 ms and does a fixed amount of CPU work: 200 µs worth, calibrated once under the `performance` governor, then the same loop count under every governor (calibrating under each governor would hide the difference). `work_us` is how long that fixed work took (it grows when the clock is lower), and `total_us` is wakeup delay plus work, which is what a request sees. The probe runs 10 s under each available governor (`performance`, `powersave`, `schedutil`, `ondemand`). The table shows the median of the per-second percentiles. The original governor is restored at the end.

A periodic, lightly loaded workload like this is exactly where `powersave` and `schedutil` keep the clock low and where deep C-states add wakeup latency; the C-state side can be explored further with `cpupower idle-set -D 0`.

The experiment needs a writable `/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor`, which VMs rarely have; elsewhere it prints `skip:`.

```bash
sudo ./lab exp run cpufreq-tail
```

## Results

No data yet: the test VM has no cpufreq driver.
