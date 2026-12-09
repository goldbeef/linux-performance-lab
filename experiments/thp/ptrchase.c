/* exp-ptrchase: memory access latency (random pointer chase) or bandwidth
 * (sequential read) over a buffer, with or without transparent huge pages.
 *
 *   exp-ptrchase -s SIZE [-H | -N] [-b] [-a accesses]
 *     -H  madvise(MADV_HUGEPAGE)    -N  madvise(MADV_NOHUGEPAGE)
 *     -b  bandwidth mode (sequential reads) instead of latency
 *
 * Prints one line of key=value:
 *   touch_ms   first touch of the whole buffer (page faults; huge pages fault 2 MiB at a time)
 *   ns         average latency of one dependent random load (latency mode)
 *   read_gbps  sequential read bandwidth (bandwidth mode)
 *   huge_pct   share of the buffer backed by huge pages
 */
#include "common.h"

#include <getopt.h>
#include <sys/mman.h>

#define LINE 64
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

static uint64_t rng = 88172645463325252ull;
static uint64_t xorshift(void) {
  rng ^= rng << 13;
  rng ^= rng >> 7;
  rng ^= rng << 17;
  return rng;
}

int main(int argc, char **argv) {
  uint64_t size = 256UL << 20, accesses = 20000000;
  int advice = -1, bw = 0, c;
  while ((c = getopt(argc, argv, "s:HNba:h")) != -1) {
    switch (c) {
    case 's': size = parse_size(optarg); break;
    case 'H': advice = MADV_HUGEPAGE; break;
    case 'N': advice = MADV_NOHUGEPAGE; break;
    case 'b': bw = 1; break;
    case 'a': accesses = strtoull(optarg, 0, 10); break;
    default: fprintf(stderr, "usage: %s -s SIZE [-H|-N] [-b] [-a accesses]\n", argv[0]); return 2;
    }
  }
  size = (size + HPAGE - 1) & ~(HPAGE - 1);
  char *raw = mmap(NULL, size + HPAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (raw == MAP_FAILED) die("mmap: %s", strerror(errno));
  char *buf = (char *)(((uintptr_t)raw + HPAGE - 1) & ~(HPAGE - 1));
  if (advice >= 0) madvise(buf, size, advice);

  uint64_t t0 = now_ns();
  for (uint64_t off = 0; off < size; off += 4096) buf[off] = 1;
  double touch_ms = (now_ns() - t0) / 1e6;
  double huge_pct = anon_huge_kb() * 1024.0 * 100 / size;

  if (bw) {
    memset(buf, 1, size);
    volatile uint64_t sink = 0;
    double best = 0;
    for (int pass = 0; pass < 5; pass++) {
      uint64_t s = 0, t = now_ns();
      for (uint64_t *p = (uint64_t *)buf, *e = (uint64_t *)(buf + size); p < e; p += 8)
        s += p[0] + p[1] + p[2] + p[3] + p[4] + p[5] + p[6] + p[7];
      double gbps = size / ((now_ns() - t) / 1e9) / 1e9;
      sink += s;
      if (gbps > best) best = gbps;
    }
    printf("size_mb=%lu touch_ms=%.1f read_gbps=%.2f huge_pct=%.0f\n", (unsigned long)(size >> 20), touch_ms, best,
           huge_pct);
    return 0;
  }

  /* One node per cache line, linked in a random cyclic order (Sattolo). */
  uint64_t n = size / LINE;
  uint32_t *order = malloc(n * sizeof *order);
  if (!order) die("out of memory");
  for (uint64_t i = 0; i < n; i++) order[i] = (uint32_t)i;
  for (uint64_t i = n - 1; i > 0; i--) {
    uint64_t j = xorshift() % i;
    uint32_t t = order[i];
    order[i] = order[j];
    order[j] = t;
  }
  for (uint64_t i = 0; i < n; i++)
    *(char **)(buf + (uint64_t)order[i] * LINE) = buf + (uint64_t)order[(i + 1) % n] * LINE;
  free(order);

  char *p = buf;
  for (uint64_t i = 0; i < accesses / 10; i++) p = *(char **)p; /* warm up */
  t0 = now_ns();
  for (uint64_t i = 0; i < accesses; i++) p = *(char **)p;
  double ns = (double)(now_ns() - t0) / accesses;
  if (p == NULL) putchar(0);
  printf("size_mb=%lu touch_ms=%.1f ns=%.1f huge_pct=%.0f\n", (unsigned long)(size >> 20), touch_ms, ns, huge_pct);
  return 0;
}
