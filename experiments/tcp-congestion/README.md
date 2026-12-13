# tcp-congestion

**Question:** how do the TCP congestion control algorithms reno, cubic and bbr compare across latency, packet loss, jitter, socket buffer size and bottleneck queue depth?

## Method

`run.sh` runs one iperf3 stream over `lo` per algorithm and network profile. The algorithm is chosen per connection (`iperf3 -C`, the `TCP_CONGESTION` socket option), so the system default is not changed. `tcp_bbr` is loaded if it is missing and unloaded at the end.

| profile | how |
| --- | --- |
| LAN 1ms | netem delay 0.5 ms each way |
| WAN 50ms | delay 25 ms each way |
| WAN 50ms + 0.1% loss / 1% loss | the same plus random loss, both directions |
| WAN 50ms + jitter 5ms | `delay 25ms 5ms` each way (netem reorders packets) |
| WAN 50ms + 200K buffer | `iperf3 -w 200K`: a fixed socket buffer |
| 100Mbit + shallow queue | data goes through a 100 Mbit/s bottleneck (`tbf`) that queues at most 100 KB, about 8 ms |
| 100Mbit + deep queue | the same with a 5 MB queue (about 400 ms: bufferbloat) |

- **Bottleneck setup:** the `tbf` comes after the 25 ms delay and holds only data (to the iperf3 port). ACKs take a delay-only path, so they do not wait behind data. netem's own `rate` and `limit` were tried first; netem did not bound the queue, and both queue depths gave the same result.
- **Columns:** throughput, retransmits, and the sender's mean smoothed RTT. A queue the algorithm fills shows as RTT above the 50 ms base.
- **Run length:** `SECS` (default 8) per run, after 2 s that are not counted (`-O 2`), so slow start is mostly excluded. `REPEAT` runs per point; median shown, with the retransmits and RTT of the median run.
- **Changed for the run and restored at the end:**
  - `lo`'s MTU 65536 → 1500.
  - `lo`'s segmentation offloads turned off. Otherwise netem would drop and rate-limit whole 64 KB GSO packets.
  - `net.core.netdev_max_backlog` 1000 → 30000. Without it, slow-start bursts that netem releases at once overflowed `lo`'s per-CPU backlog queue and were dropped. reno and cubic then lost packets the profile did not ask for, and BBR, which paces, did not.
  - `net.ipv4.tcp_no_metrics_save` = 1. Otherwise one run's `ssthresh` is cached for 127.0.0.1 and caps the next run's slow start.

```bash
sudo ./lab exp run tcp-congestion
sudo CCS="cubic bbr" SECS=20 ./lab exp run tcp-congestion
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64 (BBR is BBRv1), 2026-12-13. `tcp_rmem` 4096 131072 6291456, iperf 3.9.

| profile | reno Mbit/s | cubic Mbit/s | bbr Mbit/s | retransmits r / c / b | mean RTT ms r / c / b |
| --- | --- | --- | --- | --- | --- |
| LAN 1ms | 16084 | 16533 | 11482 | 383 / 0 / 181 | 1.4 / 1.5 / 1.5 |
| WAN 50ms | 389 | 371 | **489** | 0 / 0 / 0 | 53 / 53 / 50 |
| WAN 50ms + 0.1% loss | 86 | 288 | **456** | 43 / 136 / 180 | 53 / 53 / 63 |
| WAN 50ms + 1% loss | 3.3 | 3.1 | **336** | 29 / 31 / 2064 | 53 / 54 / 51 |
| WAN 50ms + jitter 5ms | 523 | 524 | 526 | 0 / 0 / 0 | 49 / 49 / 49 |
| WAN 50ms + 200K buffer | 29 | 29 | 38 | 0 / 0 / 0 | 53 / 53 / 50 |
| 100Mbit + shallow queue | 16 | 19 | **95** | 6 / 4 / 1887 | 54 / 55 / 54 |
| 100Mbit + deep queue | 95 | 43 | 93 | 0 / 0 / 0 | **287** / **241** / 76 |

Median of 5 runs ([CSV](results/ubuntu2204-20261213-093747.csv), with min/max and bbr's and reno's ratio to cubic).

### Reading the results

- **On a clean path the algorithm hardly matters, the window does.**
  - WAN 50ms: all three are capped by the receive window (`tcp_rmem` max). reno and cubic run at 370–390 Mbit/s and add 3 ms of queue; bbr reaches 489 Mbit/s at the base RTT.
  - With a 200K buffer all three run at 29–38 Mbit/s, the window / RTT limit. No algorithm sends more than the receiver allows: fix the buffer, not the algorithm.
  - On the LAN, reno and cubic are faster than bbr (16 vs 11.5 Gbit/s): on this CPU-bound VM, bbr's pacing costs more than it gains.
- **Random loss is where they differ most.**
  - reno and cubic take each loss as congestion and halve or cut their window. At 1% loss on a 50 ms path they collapse to ~3 Mbit/s, the Mathis estimate (1.22 · MSS / (RTT · √p) = 2.8 Mbit/s).
  - At 0.1%, cubic held up better than reno: 288 vs 86 Mbit/s. reno varied most, from 13 to 283 Mbit/s between runs.
  - bbr (v1) models the path from its measured bandwidth and minimum RTT and does not slow down for loss below ~20%. It kept 456 Mbit/s at 0.1% loss and 336 at 1%, 108× cubic, at the cost of many more retransmits (2064).
  - For paths with random loss (wireless, long-haul, lossy links), bbr is the clear choice.
- **Jitter alone did not hurt** any of them here: ~524 Mbit/s each, without retransmits.
  - netem's jitter reorders packets. Linux detects reordering (RACK) and does not take it for loss.
  - reno and cubic were even faster than on the jitter-free 50 ms path. We have not found why. All three jitter rows also had runs near 233 Mbit/s (see min in the CSV), so read the row as "no harm", not as a gain.
- **A shallow bottleneck queue punishes loss-based algorithms.**
  - With a 100 KB queue (less than one sixth of the 625 KB bandwidth × delay product), reno and cubic overflow it, lose packets, cut back, and use 16–19% of the link.
  - bbr paces at the measured bandwidth and fills the link (95 Mbit/s), but with 1887 retransmits: it keeps sending into a full queue. Sharing such a link, it would push loss-based flows aside.
- **A deep queue shows bufferbloat.**
  - With 5 MB of queue, reno fills the link but also fills the queue up to the receive window: the RTT goes from 50 to 287 ms, so every other flow on that link waits ~240 ms.
  - bbr fills the link with the RTT at 76 ms: it probes the minimum RTT and keeps the queue short.
  - cubic stayed at 43 Mbit/s with the RTT at 241 ms and no loss. HyStart likely ended slow start early when the RTT rose, and cubic's window then grows slowly. 8 s is too short for it to reach the link rate here.

**In short:**
- Throughput first depends on the window: size `tcp_rmem`/`tcp_wmem` for the bandwidth × delay product before blaming the algorithm.
- cubic, the Linux default, is fine on clean paths.
- bbr wins clearly with random loss, and keeps queues short on a deep bottleneck. On a shallow one it causes loss, and it can be unfair to cubic flows sharing a link.
- Switch it per host with `sysctl -w net.ipv4.tcp_congestion_control=bbr` (with `net.core.default_qdisc=fq` on older kernels), or per socket with `TCP_CONGESTION`.
- This was BBRv1 on one VM over `lo`. Real paths, BBRv2/v3 (which react to loss) and several competing flows behave differently.

Related: [latency-throughput](../latency-throughput/) (RTT and loss with the default cubic), [socket-buffer](../socket-buffer/) (buffer sizes); scenarios [net-loss](../../scenarios/net-loss.sh), [net-delay-jitter](../../scenarios/net-delay-jitter.sh).
