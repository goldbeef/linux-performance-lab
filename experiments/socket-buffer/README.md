# socket-buffer

**Question:** how much do TCP and UDP socket buffer sizes limit throughput, and what happens when an application sets them itself?

## Method

`run.sh` runs iperf3 over `lo`. It sets each buffer size in `BUFS` (default 16K, 64K, 256K, 1M, 4M) with `-w`, which sets `SO_SNDBUF` and `SO_RCVBUF` on both ends. It also runs once without `-w`, the default.

- **TCP:** run at each RTT in `RTTS` (default 0, 10 and 50 ms), added with netem on `lo`.
  - A TCP sender can have at most one receive window in flight, so throughput ≤ window / RTT. The `window_limit` column is that bound for the requested size.
  - Without `-w` the kernel autotunes the buffers, within `tcp_rmem` and `tcp_wmem`.
- **Capped row:** one more TCP row per RTT, with `net.core.rmem_max` and `wmem_max` left at their defaults (212992).
  - There, `setsockopt(SO_RCVBUF, 4M)` succeeds but is silently capped at 2 × `rmem_max` = 416K. The row measures that size.
  - iperf3 itself refuses to run when `-w` is not granted.
- **UDP:** iperf3 at `UDP_RATE` (default 2G), 1400-byte datagrams, on plain `lo`. UDP has no window: the receive buffer only absorbs bursts the receiver cannot drain at once, and what does not fit is dropped.
- **Restored at the end:** for the run `rmem_max` and `wmem_max` are raised to 16M, so `-w` gets what it asks for. They, and `lo`'s qdisc, are restored at the end.
- **Repeats:** `SECS` (default 5) per iperf3 run, `REPEAT` runs per point, median shown.

`lo` keeps its 64K MTU and offloads here: netem only adds delay, with no loss or rate limit, so the packet size does not matter. The run had no TCP retransmits.

```bash
sudo ./lab exp run socket-buffer
sudo RTTS="0 100" BUFS="1M 8M" ./lab exp run socket-buffer
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-13. Defaults: `tcp_rmem` 4096 131072 6291456, `tcp_wmem` 4096 16384 4194304, `rmem_max`/`wmem_max`/`rmem_default` 212992. iperf 3.9.

### TCP, Mbit/s

| buffer (`-w`) | RTT 0 | RTT 10 ms | limit at 10 ms | RTT 50 ms | limit at 50 ms |
| --- | --- | --- | --- | --- | --- |
| 16K | 1928 | 2 | 13 | 1 | 3 |
| 64K | 8114 | 50 | 52 | 4 | 10 |
| 256K | 36387 | 263 | 210 | 57 | 42 |
| 1M | 38500 | 986 | 839 | 207 | 168 |
| 4M | 113480 | 4282 | 3355 | 898 | 671 |
| default (autotuning) | 110490 | **2609** | — | **530** | — |
| 4M asked, `rmem_max` default → 416K | 96502 | **176** | 170 | **38** | 34 |

### UDP at 2 Gbit/s, RTT 0

| buffer | Mbit/s | lost |
| --- | --- | --- |
| 16K | 1946 | 2.7% |
| 64K | 2000 | 0% |
| 256K | 2000 | 0% |
| 1M | 2000 | 0% |
| 4M | 2000 | 0% |
| default (`rmem_default` 208K) | 1979 | 1.1% |

Median of 5 runs ([CSV](results/ubuntu2204-20261213-083201.csv), with min/max and the buffer sizes the kernel reported).

### Reading the results

- **With any RTT, the window sets the speed.**
  - Throughput tracks buffer / RTT: each 4× bigger buffer gives about 4× the throughput, and each 5× longer RTT about 1/5.
  - Measured values run up to 1.3× above the `limit` column. The kernel doubles the requested size (`sndbuf_kb` and `rcvbuf_kb` in the CSV are 2×) and advertises part of the doubled buffer as window.
  - The smallest buffers fall below the limit: a window of a few segments interacts with delayed ACKs.
- **At RTT 0 the buffer matters much less.** On `lo` the "network" is a memory copy, and from 256K up the limit is CPU and scheduling. The RTT 0 numbers also swing between runs (the CSV's min/max: 36–107 Gbit/s for 256K), depending on which CPUs sender and receiver land on.
- **Autotuning is good, up to `tcp_rmem` max.**
  - Without `-w`, TCP reached 2609 Mbit/s at 10 ms and 530 at 50 ms.
  - Both match `tcp_rmem` max (6 MB), of which about half is window: 3 MB / 10 ms ≈ 2.5 Gbit/s; 3 MB / 50 ms ≈ 500 Mbit/s.
  - A fixed 4M buffer beat it (4282 and 898), because the doubled 8 MB holds a larger window than autotuning may use.
  - For long fat paths, raise `tcp_rmem`'s third value (and `tcp_wmem`'s) instead of setting buffers in the application.
- **Setting `SO_RCVBUF` yourself turns autotuning off, and `rmem_max` caps it silently.**
  - An application that asks for 4M under the default `rmem_max` gets 416K, without an error.
  - It then ran at 176 Mbit/s at 10 ms and 38 at 50 ms: 1/15 of autotuning, which it would have had by not setting anything.
  - `getsockopt` shows the real size. When an application sets buffers, raise `net.core.rmem_max` and `wmem_max` too.
- **UDP needs the buffer only for bursts.** At 2 Gbit/s on `lo` every size kept up with the rate. The smallest buffer lost 2.7%, and the default 208K 1.1%, when the receiver thread was briefly descheduled.
  - Loss was not monotonic between 64K and the default; at these sizes it depends on scheduling more than on the buffer.
  - On a real host with a slower receiver (a busy application, softirq on another CPU), `rmem_default` is often too small. Drops show as `RcvbufErrors` in `/proc/net/snmp` (`nstat -az UdpRcvbufErrors`).

**In short:** TCP throughput ≤ window / RTT. Leave buffers to autotuning and size `tcp_rmem`/`tcp_wmem` max for the bandwidth × delay product. If an application must set `SO_RCVBUF`/`SO_SNDBUF`, raise `rmem_max`/`wmem_max`, or the request is silently cut. For UDP, size `SO_RCVBUF` for the longest burst the receiver may fall behind.

Related scenarios: [tcp-small-buffers](../../scenarios/tcp-small-buffers.sh), [tcp-window-scaling-off](../../scenarios/tcp-window-scaling-off.sh), [udp-rcvbuf-overflow](../../scenarios/udp-rcvbuf-overflow.sh). The effect of latency alone is in [latency-throughput](../latency-throughput/), and congestion control in [tcp-congestion](../tcp-congestion/).
