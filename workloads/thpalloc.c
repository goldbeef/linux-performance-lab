/* lab-thpalloc: allocate memory with MADV_HUGEPAGE over and over and time
 * every 2 MiB page fault. When free memory is short or fragmented and THP
 * defrag is "always", each fault may stall in direct reclaim + compaction to
 * assemble a huge page, which shows up as fault latency spikes.
 *
 *   lab-thpalloc [-s size=512M] [-n]   (-n: MADV_NOHUGEPAGE, for comparison)
 *
 * (stress-ng --vm-madvise hugepage did not get huge pages on stress-ng 0.13,
 * hence this demo.)
 */
#include "common.h"

#include <getopt.h>
#include <sys/mman.h>

#define HPAGE (2UL << 20)

static uint64_t anon_huge_kb(void) {
  FILE *f = fopen("/proc/self/smaps_rollup", "r");
  char line[256];
  unsigned long kb = 0;
  if (!f) return 0;
  while (fgets(line, sizeof line, f))
    if (sscanf(line, "AnonHugePages: %lu kB", &kb) == 1) break;
  fclose(f);
  return kb;
}

int main(int argc, char **argv) {
  uint64_t size = 512UL << 20;
  int advice = MADV_HUGEPAGE, c;
  while ((c = getopt(argc, argv, "s:nh")) != -1) {
    switch (c) {
    case 's': size = parse_size(optarg); break;
    case 'n': advice = MADV_NOHUGEPAGE; break;
    default: fprintf(stderr, "usage: %s [-s size=512M] [-n]\n", argv[0]); return 2;
    }
  }
  size = (size + HPAGE - 1) & ~(HPAGE - 1);
  setvbuf(stdout, NULL, _IOLBF, 0);
  samples_t lat;
  samples_init(&lat, 1 << 20);
  printf("thpalloc: pid %d, mapping %lu MB with %s, timing each 2 MiB fault\n", getpid(),
         (unsigned long)(size >> 20), advice == MADV_HUGEPAGE ? "MADV_HUGEPAGE" : "MADV_NOHUGEPAGE");
  uint64_t last = now_ns(), huge = 0;
  for (;;) {
    /* Over-allocate so the region can be aligned to 2 MiB. */
    char *raw = mmap(NULL, size + HPAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (raw == MAP_FAILED) die("mmap: %s", strerror(errno));
    char *p = (char *)(((uintptr_t)raw + HPAGE - 1) & ~(HPAGE - 1));
    madvise(p, size, advice);
    for (uint64_t off = 0; off < size; off += HPAGE) {
      uint64_t t0 = now_ns();
      for (uint64_t k = 0; k < HPAGE; k += 4096) p[off + k] = 1; /* fault the whole 2 MiB */
      samples_add(&lat, (now_ns() - t0) / 1000);
    }
    huge = anon_huge_kb();
    munmap(raw, size + HPAGE);
    if (now_ns() - last >= 1000000000ull) {
      pct_t s = samples_take(&lat);
      print_ts();
      printf("2MiB faults=%-5zu latency_us p50=%-6lu p99=%-7lu max=%-7lu huge=%lu%%\n", s.n, (unsigned long)s.p50,
             (unsigned long)s.p99, (unsigned long)s.max, (unsigned long)(huge * 1024 * 100 / size));
      last = now_ns();
    }
  }
}
