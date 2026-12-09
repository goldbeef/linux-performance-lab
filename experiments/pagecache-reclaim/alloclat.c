/* exp-alloclat: how long it takes to get fresh memory. Each round maps SIZE
 * of anonymous memory, touches every page (so every page is really
 * allocated, reclaiming something first if memory is short) and unmaps it.
 *
 *   exp-alloclat [-s size=64M] [-n rounds=200]
 *
 * Prints: rounds=N mean_ms=.. p50_ms=.. p99_ms=.. max_ms=..
 */
#include "common.h"

#include <getopt.h>
#include <sys/mman.h>

int main(int argc, char **argv) {
  uint64_t size = 64UL << 20;
  int rounds = 200, c;
  while ((c = getopt(argc, argv, "s:n:h")) != -1) {
    switch (c) {
    case 's': size = parse_size(optarg); break;
    case 'n': rounds = atoi(optarg); break;
    default: fprintf(stderr, "usage: %s [-s size=64M] [-n rounds=200]\n", argv[0]); return 2;
    }
  }
  samples_t s;
  samples_init(&s, rounds);
  uint64_t sum = 0;
  for (int r = 0; r < rounds; r++) {
    uint64_t t0 = now_ns();
    char *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) die("mmap: %s", strerror(errno));
    for (uint64_t off = 0; off < size; off += 4096) p[off] = 1;
    munmap(p, size);
    uint64_t us = (now_ns() - t0) / 1000;
    sum += us;
    samples_add(&s, us);
  }
  pct_t q = samples_take(&s);
  printf("rounds=%d mean_ms=%.2f p50_ms=%.2f p99_ms=%.2f max_ms=%.2f\n", rounds, sum / 1e3 / rounds, q.p50 / 1e3,
         q.p99 / 1e3, q.max / 1e3);
  return 0;
}
