# latency-throughput

**Question:** how does network latency (RTT) change TCP and UDP throughput, for a long transfer, for a short request, and with a little packet loss?

## Method

`run.sh` adds each RTT in `RTTS` (default 0, 1, 5, 10, 25, 50 and 100 ms) with netem on `lo`, as half the RTT each way (`lo` carries both directions). Socket buffers stay at their defaults, so the kernel autotunes them. Default congestion control (cubic here). At each RTT:

| test | what runs | expected limit |
| --- | --- | --- |
| tcp bulk | one iperf3 stream for `SECS` (default 5) | the receive window: about `tcp_rmem` max / RTT (`ceiling` column) |
| tcp bulk, 0.1% loss | the same with random loss (`LOSS`, both directions) | the Mathis estimate 1.22 · MSS / (RTT · √p) (`ceiling` column) |
| tcp fetch SIZE | a new connection that asks for SIZE bytes (64K, 1M, 16M; `FETCH`); time from `connect()` to the last byte | the handshake plus slow start: a number of round trips |
| udp 500M | iperf3 UDP at `UDP_RATE` (default 500M) | nothing: UDP has no window |

`REPEAT` runs per point, median shown. Changed for the run and restored at the end:

- `lo`'s MTU 65536 → 1500, so segments and slow start look like a real network: at 65536 the initial window alone would be 640 KB.
- `lo`'s segmentation offloads (TSO, GSO, GRO) are turned off. Otherwise netem sees 64 KB GSO packets, and `loss 0.1%` drops one 64 KB packet in a thousand, not one segment: far too little loss.
- netem's queue is made large enough (`limit 1000000`) that it only delays and never drops.
- `net.core.netdev_max_backlog` 1000 → 30000. `lo` hands every packet netem releases to the per-CPU backlog queue. At 1000 packets an unpaced slow-start burst overflowed it and was dropped (counted in `/proc/net/softnet_stat`), which TCP takes as network loss. A first run without this change measured the drops, not the RTT.
- `net.ipv4.tcp_no_metrics_save` = 1. Otherwise the kernel caches one connection's `ssthresh` for 127.0.0.1 and caps the next connection's slow start.

```bash
sudo ./lab exp run latency-throughput
sudo RTTS="20 200" LOSS=1 ./lab exp run latency-throughput
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-13. `tcp_rmem` 4096 131072 6291456, cubic, initial window 10 segments, iperf 3.9.

### Long transfer (tcp bulk) and UDP, Mbit/s

| RTT ms | tcp bulk | ceiling `tcp_rmem` max / RTT | tcp bulk, 0.1% loss | Mathis estimate | udp 500M (loss) |
| --- | --- | --- | --- | --- | --- |
| 0 | 20669 | — | 17322 | — | 500 (0%) |
| 1 | 16296 | 50332 | 2247 | 447 | 500 (0%) |
| 5 | 4053 | 10066 | 551 | 89 | 500 (0%) |
| 10 | 1812 | 5033 | 703 | 45 | 500 (0%) |
| 25 | 692 | 2013 | 384 | 18 | 500 (0%) |
| 50 | 367 | 1007 | 212 | 9 | 500 (0%) |
| 100 | 184 | 503 | 87 | 4 | 500 (0%) |

### Short request on a new connection (tcp fetch), time to the last byte

| RTT ms | 64K | 1M | 16M |
| --- | --- | --- | --- |
| 0 | 0.1 ms | 0.4 ms | 5.6 ms |
| 1 | 4.6 ms | 10.3 ms | 19.1 ms |
| 5 | 21 ms | 47 ms | 81 ms |
| 10 | 44 ms | 99 ms | 165 ms |
| 25 | 112 ms | 251 ms | 399 ms |
| 50 | 214 ms (4.3 RTT) | 423 ms (8.5 RTT) | 795 ms (16 RTT) |
| 100 | 408 ms (4.1 RTT) | 814 ms (8.1 RTT) | 1446 ms (14.5 RTT) |

Median of 5 runs ([CSV](results/ubuntu2204-20261213-092146.csv), with min/max, retransmits and the fetch rates in Mbit/s).

### Reading the results

- **A long TCP transfer is window / RTT.**
  - From 5 ms up, RTT × throughput is nearly constant, 17–20 Gbit/s·ms: a window of about 2.3 MB. Doubling the RTT halves the throughput: 1812 Mbit/s at 10 ms, 367 at 50, 184 at 100.
  - The window is only about 37% of `tcp_rmem` max (6 MB), so the `ceiling` column is an upper bound, not a forecast.
  - The receive buffer counts memory (each packet's buffer overhead), not payload. With 1500-byte packets a segment costs several KB of buffer, and the kernel advertises only the payload share as window.
  - To go faster on a long path, raise `tcp_rmem`'s third value (see [socket-buffer](../socket-buffer/)).
- **A short request is a number of round trips, whatever the bandwidth.**
  - A new connection pays one RTT for the handshake. Slow start then sends 10 segments (14.5 KB), then 20, 40 and so on, one flight per RTT.
  - 64K takes 4 round trips and 1M about 8, as the table shows at 50 and 100 ms. At 50 ms, 64K arrives at 2.4 Mbit/s on a path that carries 367.
  - 16M needs 14–16 round trips, because after slow start the 2.3 MB window paces it.
  - Latency, not bandwidth, sets the speed of small transfers. Keep connections open (reuse, pooling, HTTP/2), and fetch less in more parallel or pipelined requests.
- **Loss hurts more the longer the RTT.**
  - With 0.1% loss, throughput went from 16296 to 2247 Mbit/s at 1 ms, and from 367 to 212 at 50 ms.
  - At RTT 0, the same loss costs little (17322 vs 20669): a lost segment is repaired at once.
  - The Mathis estimate models Reno, and cubic (the default here) stayed 5–24× above it. In [tcp-congestion](../tcp-congestion/), at 50 ms and 1% loss, reno and cubic both matched it (3.3 and 3.1 vs 2.8 Mbit/s); at 0.1% reno varied from 13 to 283 Mbit/s between runs.
  - Treat the estimate as the order of magnitude for loss-based TCP, and the RTT dependence as the lesson: the same loss rate costs 10× more at 10× the RTT.
- **UDP does not care about RTT.** 500 Mbit/s at every RTT, without loss: there is no window and no acknowledgement. Whatever reliability or congestion control the application adds (QUIC, for one) brings the RTT dependence back.
- **At RTT 0 and 1 ms the limit is CPU,** not the window: 16–21 Gbit/s of 1500-byte segments, offloads off, all on one 4-vCPU VM. The 1 ms ceiling of 50 Gbit/s is never reached.

**In short:** for TCP, throughput ≤ window / RTT, and a new connection needs several round trips before it moves much data. Higher RTT needs a larger `tcp_rmem` max for bulk transfers, connection reuse for small requests, and is far more sensitive to loss.

Related scenarios: [net-delay-jitter](../../scenarios/net-delay-jitter.sh), [net-loss](../../scenarios/net-loss.sh), [slow-peer](../../scenarios/slow-peer.sh).
