# disk-fio

**Question:** how do block size, random vs sequential, read vs write, and direct vs buffered I/O change disk performance?

## Method

`run.sh` writes one test file (`SIZE`, default 1G) in `DIR` (default `/var/tmp/linux-perf-lab/data/exp-fio`), then runs fio over every combination of:

- `rw`: `randread`, `randwrite`, `read` (sequential), `write` (sequential)
- `bs`: 4k, 64k, 1M (`BS`)
- `io`: `direct` (O_DIRECT: from the disk into the program's buffer, no page cache) and `buffered` (through the page cache)

Every job is one thread doing synchronous I/O (`ioengine=psync`, queue depth 1). Buffered I/O is synchronous anyway, so direct and buffered are compared on equal terms.

Two consequences:
- One I/O is in flight at a time, so IOPS ≈ 1 / latency. A deeper queue would get more from a fast disk; that is a different question.
- fio drops the file's cache before each job (`invalidate=1`), so every job starts cold.

Buffered writes end with `fsync` (`end_fsync=1`, counted in the job's time). The result therefore includes getting the data to the disk, not only into the page cache.

`RUNTIME` (default 5) seconds per job after 1 s of ramp-up. `REPEAT` runs per job; the table shows the median IOPS, plus the other fields of the run with the median IOPS. The CSV header records the disk, its scheduler and the filesystem.

```bash
sudo ./lab exp run disk-fio
SIZE=4G BS="4k 1M" DIR=/mnt/data/fio ./lab exp run disk-fio
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-13.

The disk is VirtualBox's emulated SATA disk (`sda`, reports `rotational=1`, scheduler `none`), ext4. Behind it is a disk image on the Mac's SSD, and the host caches it:
- random and sequential cost about the same, as on an SSD (a real spinning disk would do ~100–200 random 4k IOPS);
- writes can be acknowledged from the host's cache before they reach the SSD.

Treat the absolute numbers as this VM's, and the comparisons as the point.

| rw | bs | io | IOPS | MB/s | avg latency µs | p99 µs | CPU sys % |
| --- | --- | --- | --- | --- | --- | --- | --- |
| randread | 4k | direct | 6265 | 25.7 | 159 | 358 | 6.1 |
| randread | 4k | buffered | 7366 | 30.2 | 135 | 293 | 7.9 |
| randread | 64k | direct | 5593 | 367 | 179 | 226 | 5.5 |
| randread | 64k | buffered | 116846 | 7658 ¹ | 8 | 196 | 50.7 |
| randread | 1M | direct | 1554 | 1630 | 643 | 963 | 6.6 |
| randread | 1M | buffered | 19977 | 20948 ¹ | 50 | 134 | 98.7 |
| randwrite | 4k | direct | 13560 | 55.5 | 73 | 216 | 16.8 |
| randwrite | 4k | buffered | 81391 | 333 | 7.5 | 21 | 27.8 |
| randwrite | 64k | direct | 10058 | 659 | 99 | 473 | 16.7 |
| randwrite | 64k | buffered | 31314 | 2052 | 28 | 202 | 82.5 |
| randwrite | 1M | direct | 764 | 801 | 1307 | 8847 | 4.6 |
| randwrite | 1M | buffered | 1365 | 1431 | 638 | 11338 | 17.5 |
| read | 4k | direct | 6988 | 28.6 | 142 | 449 | 9.3 |
| read | 4k | buffered | 218235 | 894 | 4.1 | 159 | 35.3 |
| read | 64k | direct | 6004 | 394 | 166 | 412 | 7.7 |
| read | 64k | buffered | 14745 | 966 | 65 | 489 | 33.3 |
| read | 1M | direct | 1494 | 1567 | 669 | 1122 | 7.0 |
| read | 1M | buffered | 1303 | 1367 | 718 | 4358 | 50.3 |
| write | 4k | direct | 11214 | 45.9 | 89 | 268 | 16.9 |
| write | 4k | buffered | 332056 | 1360 | 1.9 | 12 | 75.0 |
| write | 64k | direct | 9505 | 623 | 105 | 375 | 16.4 |
| write | 64k | buffered | 20728 | 1358 | 27 | 120 | 51.0 |
| write | 1M | direct | 705 | 740 | 1416 | 9372 | 4.5 |
| write | 1M | buffered | 480 | 503 | 701 | 11076 | 25.0 |

Median of 5 runs ([CSV](results/ubuntu2204-20261213-065109.csv), with min/max IOPS). The runs vary a lot, especially large writes (1M buffered sequential write: 111–1932 IOPS), because the host flushes its cache at times of its own choosing.

¹ These two rows are the page cache, not the disk. A random job never reaches the end of the file and starts over, so within a few seconds the whole 1 GB file is cached and the job reads memory. The sequential jobs wrap around the file, and from the numbers each pass was read cold. A buffered benchmark on a file that fits in RAM easily ends up measuring RAM.

### Reading the results

- **With one I/O in flight, latency sets the IOPS, and block size sets the bandwidth.**
  - Direct 4k random reads take 159 µs each, so about 6300 IOPS and only 26 MB/s.
  - A 64k read takes only a little longer (179 µs), so bandwidth grows 14×. A 1M read takes 643 µs, for 1.6 GB/s.
  - Per-I/O overhead dominates small blocks, transfer time large ones.
- **Random vs sequential barely differs here,** because the disk is SSD-backed: direct 4k is 6265 vs 6988 IOPS. On a spinning disk this would be the largest difference in the table.
- **Buffered I/O wins where the kernel can work ahead.**
  - **Sequential reads:** readahead fetches large chunks ahead of the program, so buffered 4k sequential reads run at 894 MB/s, 31× direct 4k. The program asks for 4k, but the disk sees large reads.
  - **Small writes:** they go into the page cache and reach the disk later in large batches, so buffered 4k writes are 6–30× direct, even with the final `fsync` counted.
- **Buffered I/O does not help, or costs, elsewhere.**
  - **Cold random reads:** readahead has nothing to predict, so buffered 4k random reads are about direct speed (7366 vs 6265 IOPS).
  - **Large blocks:** buffered 1M sequential reads (1367 MB/s) and writes (503 MB/s) are slower than direct (1567, 740 MB/s), with p99 latencies of 4–11 ms. Every byte is copied once more, and large buffered writes run into the dirty-page limit, where the writer is throttled to the disk's speed (`balance_dirty_pages`).
- **The copy costs CPU.**
  - Direct I/O kept system CPU at 4–17%.
  - Buffered I/O reached 25–99%, all of it copying between the page cache and the program's buffer.
  - At high bandwidth, buffered I/O turns a disk bottleneck into a CPU one.
- **Writes faster than reads (direct 4k: 13560 vs 6265 IOPS) is this VM, not storage in general:** the host acknowledges writes from its cache.

**In short:**
- At queue depth 1, small I/O is latency-bound; use larger blocks, or more I/O in flight, for bandwidth.
- Buffered I/O is the right default for sequential reading and small writes.
- Direct I/O suits large transfers and programs that cache data themselves (databases), and it saves the CPU spent copying.
- Benchmark with a file larger than RAM, or with direct I/O, or a buffered test measures memory.
- See also the scenarios [dirty-writeback-stall](../../scenarios/dirty-writeback-stall.sh) and [fsync-storm](../../scenarios/fsync-storm.sh).
