/* lab-memleak: a service that leaks a request buffer on every request. It
 * allocates (and touches) memory at a steady rate and never frees it, so RSS
 * grows linearly. Growth stops at --max (default 50% of MemTotal) so the lab
 * VM survives; the process then just holds the memory.
 *
 *   lab-memleak [-r MB_per_sec=20] [-m max_size] [-b buffer_size=64k]
 */
#include "common.h"

#include <getopt.h>

static uint64_t rss_kb(void) {
  FILE *f = fopen("/proc/self/status", "r");
  char line[256];
  unsigned long kb = 0;
  if (!f) return 0;
  while (fgets(line, sizeof line, f))
    if (sscanf(line, "VmRSS: %lu kB", &kb) == 1) break;
  fclose(f);
  return kb;
}

/* The leak: the buffer is handed to a "cache" that never evicts. */
__attribute__((noinline)) static void *handle_request(size_t size) {
  char *buf = malloc(size);
  if (buf) memset(buf, 0x5a, size);
  return buf; /* caller forgets it */
}

int main(int argc, char **argv) {
  double rate_mb = 20;
  uint64_t max = mem_total_bytes() / 2, bufsz = 64 * 1024;
  int c;
  while ((c = getopt(argc, argv, "r:m:b:h")) != -1) {
    switch (c) {
    case 'r': rate_mb = atof(optarg); break;
    case 'm': max = parse_size(optarg); break;
    case 'b': bufsz = parse_size(optarg); break;
    default:
      fprintf(stderr, "usage: %s [-r MB_per_sec=20] [-m max_size] [-b buffer_size=64k]\n", argv[0]);
      return 2;
    }
  }
  setvbuf(stdout, NULL, _IOLBF, 0);
  printf("memleak: pid %d, leaking %.0f MB/s in %lu-byte buffers, up to %lu MB\n", getpid(), rate_mb,
         (unsigned long)bufsz, (unsigned long)(max >> 20));
  uint64_t leaked = 0, per_tick = (uint64_t)(rate_mb * 1048576 / 10); /* 10 ticks per second */
  int tick = 0;
  for (;;) {
    for (uint64_t done = 0; done < per_tick && leaked < max; done += bufsz, leaked += bufsz)
      if (!handle_request(bufsz)) break;
    usleep(100000);
    if (++tick % 50 == 0) {
      print_ts();
      printf("leaked %lu MB, RSS %lu MB%s\n", (unsigned long)(leaked >> 20), (unsigned long)(rss_kb() >> 10),
             leaked >= max ? " (cap reached, holding)" : "");
    }
  }
}
