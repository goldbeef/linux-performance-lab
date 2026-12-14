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
  - **What the window is.** TCP may have at most one window of unacknowledged data on the way. The sender puts a window's worth on the path, then waits one RTT for its acknowledgements before it may send more. So at most one window goes out per RTT:
    - throughput = window / RTT;
    - window = throughput × RTT.
  - **The window, from the measurements.** From 5 ms up, throughput × RTT is nearly the same at every RTT, about 18 Mbit, which is 2.3 MB:

    | RTT | throughput | throughput × RTT | in bytes |
    | --- | --- | --- | --- |
    | 10 ms | 1812 Mbit/s | 18.1 Mbit | 2.27 MB |
    | 50 ms | 367 Mbit/s | 18.4 Mbit | 2.29 MB |
    | 100 ms | 184 Mbit/s | 18.4 Mbit | 2.30 MB |

    Whatever the RTT, about 2.3 MB is on the way at any time: the window, not the path, sets the speed. With the window fixed, doubling the RTT halves the throughput: every 50 ms 2.3 MB is 367 Mbit/s, every 100 ms it is 184.
  - That average window is only about 37% of `tcp_rmem` max (6 MB), so the `ceiling` column is an upper bound, not a forecast. Two effects add up. A snapshot with `ss -tmi`, 6 s into a 50 ms cubic run under the same settings, shows both:
    - **The receiver advertises at most ~60% of its buffer.** The buffer had grown to its maximum (`skmem` `rb6291456`, 6 MB), but the receiver's window limit, `rcv_ssthresh`, was 3758688 (3.6 MB).
      - The receive buffer counts memory, not payload: each 1448-byte segment is charged with its packet's whole buffer (`truesize`, with the `sk_buff` overhead).
      - The kernel (6.x: `scaling_ratio`) turns the buffer into a window by the payload share it observes.
      - With the full 3.6 MB window, 50 ms allows about 570 Mbit/s. The sender's `cwnd` was 2242 × 1448 ≈ 3.2 MB, at that limit.
      - Runs that kept a full window came close: bbr's 489 Mbit/s and the jitter rows' ~524 Mbit/s in [tcp-congestion](../tcp-congestion/).
    - **The window takes seconds to grow, and the table is an average.**
      - The receive buffer is autotuned up step by step, each RTT from what arrived in the last one. cubic's `cwnd` also grows slowly once HyStart ends slow start early.
      - Over 5 s, of which only the first is not counted, the early seconds run with a smaller window: on average about 2.3 MB, or 367 Mbit/s at 50 ms.
      - This is also why repeated runs jump between two levels (about 230 and 520 Mbit/s in tcp-congestion): it depends on whether the window filled up in time.
    - So the usable window is at most ~60% of `tcp_rmem` max (3.6 MB here). A short transfer averages less, and a longer run gets closer to 60%.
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
