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

### The buffer settings

All values are in bytes, per socket.

| setting | value here | what it does |
| --- | --- | --- |
| `net.ipv4.tcp_rmem` | 4096 131072 6291456 | TCP receive buffer: minimum (kept even under memory pressure), initial size of a new connection (128 KB), and the most **autotuning** may grow it to (6 MB) |
| `net.ipv4.tcp_wmem` | 4096 16384 4194304 | TCP send buffer, the same three: 4 KB, 16 KB to start, autotuned up to 4 MB |
| `net.core.rmem_max` / `wmem_max` | 212992 | the most an application gets from `setsockopt(SO_RCVBUF / SO_SNDBUF)`, for any protocol |
| `net.core.rmem_default` | 212992 | the receive buffer of a new non-TCP socket (UDP); TCP starts from `tcp_rmem`'s middle value instead |

- **Autotuning:** when the application sets no buffer, the kernel grows a TCP connection's buffers from what actually arrives. The limits are only the third values of `tcp_rmem` and `tcp_wmem`.
  - The kernel computes these at boot from the memory size, at most 6 MB and 4 MB on recent kernels.
  - The receiver advertises only part of its buffer as window (about 60% here: see [latency-throughput](../latency-throughput/)).
  - The send buffer must hold everything sent but not yet acknowledged, plus what is not yet sent, so it limits a long, fast path too.
  - To go faster on such a path, raise both third values.
- **`rmem_max` / `wmem_max` limit only buffers an application sets itself.**
  - The kernel doubles the requested size, half of it for its own overhead, so the most an application gets is 2 × 212992 = 416 KB.
  - A larger request is cut down silently, without an error. Setting a buffer also turns autotuning off for that socket: the capped row below.
  - They do not limit autotuning.
- **`rmem_default`, 212992,** is sized for 256 small packets (832 bytes of memory each). The UDP "default" row below uses it.
- **iperf 3.9,** as shipped with Ubuntu 22.04:
  - `-w` sets both `SO_SNDBUF` and `SO_RCVBUF`.
  - This version exits with an error when `-w` is not granted in full, instead of running with less. The capped row is therefore measured with Python first, then run at the size the kernel gives.

In short: an ordinary TCP application relies on autotuning, so `tcp_rmem`/`tcp_wmem`'s third values matter. An application that sets its own buffers, and UDP, depend on `rmem_max`/`wmem_max`/`rmem_default`.

```bash
sysctl net.ipv4.tcp_rmem net.ipv4.tcp_wmem net.core.rmem_max net.core.wmem_max net.core.rmem_default
# e.g. a long fast path: raise autotuning's limits and the setsockopt limits to 16 MB
sysctl -w net.ipv4.tcp_rmem="4096 131072 16777216"
sysctl -w net.ipv4.tcp_wmem="4096 16384 16777216"
sysctl -w net.core.rmem_max=16777216 net.core.wmem_max=16777216
```

### TCP, Mbit/s

| buffer (`-w`) | RTT 0 | RTT 10 ms | window limit at 10 ms | RTT 50 ms | window limit at 50 ms |
| --- | --- | --- | --- | --- | --- |
| 16K | 1928 | 2 | 13 | 1 | 3 |
| 64K | 8114 | 50 | 52 | 4 | 10 |
| 256K | 36387 | 263 | 210 | 57 | 42 |
| 1M | 38500 | 986 | 839 | 207 | 168 |
| 4M | 113480 | 4282 | 3355 | 898 | 671 |
| default (autotuning) | 110490 | **2609** | — | **530** | — |
| 4M asked, `rmem_max` default → 416K | 96502 | **176** | 170 | **38** | 34 |

**Reading the table:**
- **Measured and limit:** "RTT 10 ms" and "window limit at 10 ms" are the same setting. The first is measured (iperf3, median of 5). The second is computed: at most one window per RTT, so buffer bytes × 8 / RTT. For example 64K: 65536 × 8 / 0.010 s = 52 Mbit/s; 1M: 839; 4M: 3355.
- **The capped row:** its limit is computed from what the kernel grants, `rmem_max`: 212992 × 8 / 0.010 s = 170. The measured 176 matches, so the application really ran with a ~208 KB window, not 4 MB.
- **Autotuning:** it has no fixed buffer (it grows up to `tcp_rmem` max), so there is no limit to compute: "—".
- **Comparing the two columns:**
  - **Measured ≈ limit** (64K: 50 vs 52; capped: 176 vs 170): the buffer alone sets the throughput; the path could carry more.
  - **Measured 1.2–1.3× above the limit** (256K to 4M): the limit uses the requested size, but the kernel doubles it (`sndbuf_kb` and `rcvbuf_kb` in the CSV are 2×), and the window is part of the doubled buffer, a little more than the request. The limit is an approximate bound.
  - **Measured far below the limit** (16K: 2 vs 13): a window of only one or two segments. Probably it stalls on delayed ACKs: the receiver waits for a second segment before it acknowledges, while the sender cannot send one with the window full. This was not checked separately.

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
  - How the measured values compare with the window limit is in the notes under the TCP table.
- **At RTT 0 the buffer matters much less.** On `lo` the "network" is a memory copy, and from 256K up the limit is CPU and scheduling. The RTT 0 numbers also swing between runs (the CSV's min/max: 36–107 Gbit/s for 256K), depending on which CPUs sender and receiver land on.
- **Autotuning is good, up to `tcp_rmem` max.**
  - Without `-w`, TCP reached 2609 Mbit/s at 10 ms and 530 at 50 ms.
  - Both match `tcp_rmem` max (6 MB), of which about half is window: 3 MB / 10 ms ≈ 2.5 Gbit/s; 3 MB / 50 ms ≈ 500 Mbit/s.
  - A fixed 4M buffer beat it (4282 and 898), because the doubled 8 MB holds a larger window than autotuning may use.
  - For long fat paths, raise `tcp_rmem`'s third value (and `tcp_wmem`'s) instead of setting buffers in the application.
- **Setting `SO_RCVBUF` yourself turns autotuning off, and `rmem_max` caps it silently.**
  - **Autotuning stops.**
    - Without a setting, the kernel grows each connection's receive buffer from what arrives per RTT, up to `tcp_rmem` max (6 MB).
    - `setsockopt(SO_RCVBUF)` marks the socket as locked by the user (`SOCK_RCVBUF_LOCK`). The autotuning code (`tcp_rcv_space_adjust`) skips such sockets, so the buffer stays at the set size whatever the RTT.
    - `SO_SNDBUF` does the same for the send buffer.
  - **The size is capped without an error.** The kernel takes min(request, `rmem_max`) × 2.
    - A request for 4 MB under the default `rmem_max` gives 2 × 212992 = 425984 bytes (416 KB).
    - `setsockopt` still returns success; only `getsockopt` shows the real size.
  - **Together they are worse than not setting anything.** The capped row ran at 176 Mbit/s at 10 ms and 38 at 50 ms. Autotuning gave 2609 and 530: about 15× more.
  - **Where this happens:** many programs have a buffer option, for example nginx's `rcvbuf=`, Java's `setReceiveBufferSize()`, iperf's `-w`, and the socket buffer settings of databases and message queues. Under the default `rmem_max`, the larger the setting, the more likely it slows the connection down.
  - **When to set it:** the TCP window scale is agreed in the handshake, from the buffer at that time. Set the buffer before `connect()` or `listen()`; a larger buffer set later cannot be advertised in full.
  - **How to check:**
    - In `ss -tm`, `skmem`'s `rb` is the receive buffer and `tb` the send buffer. A long-lived connection whose `rb` stays at a small fixed value, such as 425984, was most likely set by the application.
    - In the program, read the size back with `getsockopt` right after setting it.
  - **What to do:**
    - Best: do not set it, and leave it to autotuning. If more is needed, raise `tcp_rmem`/`tcp_wmem`'s third values.
    - If it must be set: raise `net.core.rmem_max`/`wmem_max` to at least the request, and set it before the connection is made.
    - A process with `CAP_NET_ADMIN` can bypass `rmem_max` with `SO_RCVBUFFORCE`/`SO_SNDBUFFORCE`, but this is rarely the right fix.
- **UDP needs the buffer only for bursts.** At 2 Gbit/s on `lo` every size kept up with the rate. The smallest buffer lost 2.7%, and the default 208K 1.1%, when the receiver thread was briefly descheduled.
  - Loss was not monotonic between 64K and the default; at these sizes it depends on scheduling more than on the buffer.
  - On a real host with a slower receiver (a busy application, softirq on another CPU), `rmem_default` is often too small. Drops show as `RcvbufErrors` in `/proc/net/snmp` (`nstat -az UdpRcvbufErrors`).

**In short:** TCP throughput ≤ window / RTT. Leave buffers to autotuning and size `tcp_rmem`/`tcp_wmem` max for the bandwidth × delay product. If an application must set `SO_RCVBUF`/`SO_SNDBUF`, raise `rmem_max`/`wmem_max`, or the request is silently cut. For UDP, size `SO_RCVBUF` for the longest burst the receiver may fall behind.

Related scenarios: [tcp-small-buffers](../../scenarios/tcp-small-buffers.sh), [tcp-window-scaling-off](../../scenarios/tcp-window-scaling-off.sh), [udp-rcvbuf-overflow](../../scenarios/udp-rcvbuf-overflow.sh). The effect of latency alone is in [latency-throughput](../latency-throughput/), and congestion control in [tcp-congestion](../tcp-congestion/).
