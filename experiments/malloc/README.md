# malloc

**Question:** how do glibc malloc (ptmalloc), tcmalloc and jemalloc compare in throughput, CPU and memory?

## Method

`exp-allocbench` links no allocator of its own. `run.sh` runs the same binary three times: plain (glibc's ptmalloc), under `LD_PRELOAD=libtcmalloc_minimal.so.4`, and under `LD_PRELOAD=libjemalloc.so.2`. Each run prints the library that actually provides `malloc`, and `run.sh` stops if it is not the expected one. The allocators are the distribution packages (`lab setup` installs them; `libtcmalloc-minimal4` is gperftools tcmalloc, not Google's newer per-CPU tcmalloc), used with their default settings. A missing one is skipped.

Three workloads:

- `local`: each thread keeps 1024 live blocks and repeatedly frees a random one and allocates a new one. Sizes are mostly small: 75% are 16–128 B, 19% up to 2 KiB, 6% up to 32 KiB. This is the fast path every allocator optimises with a per-thread cache. Threads 1, 2, 4 … up to the CPU count.
- `remote`: thread pairs: one thread allocates and passes the blocks through a queue, the other frees them, as in a producer/consumer pipeline. Every free is of memory another thread allocated. The waiting side spins in user space, so `sys_pct` is the allocator's own kernel time.
- `frag`: the threads fill `MEM` (default 256 MiB) with 32 B–4 KiB blocks and free 9 of every 10, so the survivors are scattered over all of the memory. They then allocate the freed amount again with larger blocks (4–16 KiB) and finally free everything. RSS is read after each phase.

Columns:

- `mops`: million operations per second; one op is a free plus a malloc in `local`, a free in `remote`, and a malloc or a free in `frag`.
- `cpu_ns_per_op`: user plus system CPU time per op.
- `sys_pct`: the share of that time spent in the kernel.
- `minflt`: page faults during the run; an allocator that hands memory back to the kernel and takes it again pays them.
- `rss_peak_mb`: the process's peak RSS.
- `frag` only:
  - `rss_full_mb`: after the fill;
  - `rss_holes_mb`: after freeing 90%;
  - `rss_refill_mb`: after the refill, when `live_mb` is actually in use;
  - `rss_empty_mb`: after freeing everything.

`REPEAT` runs per point: the table shows the median throughput and the other fields of the run with the median throughput. `SECS` (default 2) sets the length of a `local` or `remote` run.

```bash
sudo lab setup              # installs libtcmalloc-minimal4 and libjemalloc2
./lab exp run malloc
MEM=1G ./lab exp run malloc
```

## Results

Test VM: VirtualBox on Apple silicon, 4 vCPU, 3.7 GiB, Ubuntu 22.04, kernel 6.8.0-149 aarch64, 2026-12-13. A VM shares its host's cache and memory system, so treat these as one data point, not as properties of the CPU. glibc 2.35, gperftools tcmalloc 2.9.1, jemalloc 5.2.1.

### Throughput and CPU

| workload | threads | allocator | Mops/s | vs ptmalloc | CPU ns/op | sys % | page faults | peak RSS MB |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| local | 1 | ptmalloc | 34.2 | 1.00x | 29.2 | 0.7 | 8056 | 3.8 |
| local | 1 | tcmalloc | 133.4 | 3.90x | 7.5 | 0.1 | 485 | 9.0 |
| local | 1 | jemalloc | 98.5 | 2.88x | 10.1 | 0.1 | 791 | 7.0 |
| local | 4 | ptmalloc | 94.7 | 1.00x | 38.7 | 0.7 | 16675 | 12.2 |
| local | 4 | tcmalloc | 272.6 | 2.88x | 13.3 | 0.3 | 2084 | 17.8 |
| local | 4 | jemalloc | 265.7 | 2.81x | 13.8 | 0.1 | 3200 | 19.0 |
| remote | 2 | ptmalloc | 6.9 | 1.00x | 189.2 | 39.3 | 121945 | 7.1 |
| remote | 2 | tcmalloc | 13.3 | 1.93x | 131.1 | 11.5 | 7561 | 13.8 |
| remote | 2 | jemalloc | 28.4 | 4.12x | 66.8 | 3.3 | 4458 | 20.0 |
| remote | 4 | ptmalloc | 11.6 | 1.00x | 238.0 | 23.7 | 124599 | 13.1 |
| remote | 4 | tcmalloc | 8.6 | 0.74x | 363.2 | 14.3 | 6941 | 19.9 |
| remote | 4 | jemalloc | 37.6 | 3.24x | 93.8 | 2.7 | 9174 | 41.4 |

### Memory: fragmentation and giving memory back

`frag`, 4 threads, 256 MiB:

| allocator | after fill | after freeing 90% | after refill (256 MiB live) | after freeing all |
| --- | --- | --- | --- | --- |
| ptmalloc | 261 MB | 261 MB | 273 MB | 38 MB |
| tcmalloc | 292 MB | 292 MB | 436 MB | 436 MB |
| jemalloc | 285 MB | 285 MB | 526 MB | 526 MB |

Median of 5 runs ([CSV](results/ubuntu2204-20261213-062940.csv), which also has 2 threads and the min/max).

### Reading the results

- **Thread-local small allocations (`local`):** tcmalloc and jemalloc are 3–4× faster than ptmalloc with one thread and about 2.8× with four.
  - A malloc plus free costs 7–14 ns of CPU with them, 29–39 ns with ptmalloc.
  - ptmalloc also faults 5–10× more: `strace -c` shows 5.5K `madvise` calls in 2 s. It keeps shrinking its per-thread heaps (and trimming the main heap) and then touches the pages again.
- **Cross-thread frees (`remote`):** jemalloc is clearly ahead, at 3–4× ptmalloc, with almost no kernel time.
  - **ptmalloc:** a block goes back to the arena of the thread that allocated it, under that arena's lock. `strace -c` shows 16K `futex` calls in 2 s, threads sleeping on a held arena lock and waking each other, and `perf` shows 11% of the time in `try_to_wake_up`. The heaps also grow and shrink (`mprotect`, `madvise`), which is where the 120K page faults come from.
  - **tcmalloc 2.9:** it returns remote frees through a central free list per size class, which has one lock. With two pairs fighting over it, it falls to 0.74× ptmalloc: four threads are slower than two (`perf`: `CentralFreeList::FetchFromOneSpans`, `try_to_wake_up`).
- **Fragmentation (`frag`):** here ptmalloc wins.
  - Freeing 90% gives nothing back with any allocator: the 10% survivors pin every page.
  - When the freed space is needed for larger blocks, ptmalloc merges the free neighbours of each survivor and reuses them: 273 MB for 256 MB live.
  - tcmalloc and jemalloc keep each page for one size class, so the half-empty pages of small blocks cannot hold the new 4–16 KiB blocks. They take new memory and end at 1.7× and 2.1× of what is live.
- **Giving memory back:** after everything is freed, ptmalloc is down to 38 MB at once (it trims its heaps).
  - tcmalloc and jemalloc keep all of it at that moment. jemalloc returns dirty pages after `dirty_decay_ms` (10 s by default), but only when the allocator next runs, or from a background thread with `MALLOC_CONF=background_thread:true`. tcmalloc returns memory gradually as it allocates (`TCMALLOC_RELEASE_RATE`), or at once with `MallocExtension::ReleaseFreeMemory()`.
  - A process that frees a lot and then sits idle keeps that RSS.
- **Memory overhead for the same live data:** ptmalloc has the smallest peak RSS in every workload (3.8 vs 7–9 MB for one thread, 13 vs 20–41 MB for `remote` with four). Per-thread caches and per-size-class pages buy speed with memory; jemalloc, with its thread caches and several arenas per CPU, uses the most here.

**In short:**
- For allocation-heavy multithreaded services, tcmalloc or jemalloc cut malloc CPU by about 3×.
- jemalloc is also the one that copes with producer/consumer frees.
- ptmalloc uses the least memory, copes best with mixed-size fragmentation, and gives memory back promptly.
- Measure with your own allocation pattern before switching.
- Two settings change the comparison:
  - `MALLOC_ARENA_MAX` (ptmalloc's per-thread arenas);
  - jemalloc's `background_thread` and decay settings.
