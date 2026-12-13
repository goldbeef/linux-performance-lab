/* cpuwork: T threads each run fixed CPU work units back to back for D
 * seconds. Prints the throughput (units/s), the CPUs actually used, and the
 * wall time of one unit (p50/p99/p99.9/max): under a cgroup CPU quota a unit that
 * hits the end of the quota waits for the next period, which shows up in
 * the tail, not in the median.
 *
 *   cpuwork [-t threads] [-d secs] [-n iterations per unit]
 *
 * One unit is -n rounds of a dependent xorshift chain (about 100 us at the
 * default 100000 on a ~3 GHz core); it touches no memory, so threads do not
 * compete for anything but CPU time. */
#include "common.h"
#include <getopt.h>
#include <stdatomic.h>
#include <sys/resource.h>

static atomic_int stop;
static pthread_barrier_t bar;
static long iters = 100000;

struct worker {
  pthread_t th;
  int id;
  uint64_t units, sink;
  uint32_t *lat_us;
  size_t n, cap;
};

static uint64_t work(uint64_t x, long n) {
  for (long i = 0; i < n; i++) {
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
  }
  return x;
}

static void *worker_main(void *p) {
  struct worker *w = p;
  uint64_t x = 0x9E3779B97F4A7C15ull * (w->id + 1);
  pthread_barrier_wait(&bar);
  while (!atomic_load_explicit(&stop, memory_order_relaxed)) {
    uint64_t t0 = now_ns();
    x = work(x, iters);
    uint64_t us = (now_ns() - t0) / 1000;
    if (w->n == w->cap) {
      w->cap = w->cap ? w->cap * 2 : 1 << 16;
      if (!(w->lat_us = realloc(w->lat_us, w->cap * sizeof *w->lat_us))) die("out of memory");
    }
    w->lat_us[w->n++] = us > UINT32_MAX ? UINT32_MAX : (uint32_t)us;
    w->units++;
  }
  w->sink = x;
  return NULL;
}

static int cmp_u32(const void *a, const void *b) {
  uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b;
  return (x > y) - (x < y);
}

static double tv_sec(struct timeval t) { return t.tv_sec + t.tv_usec / 1e6; }

int main(int argc, char **argv) {
  int threads = 1, secs = 3, c;
  while ((c = getopt(argc, argv, "t:d:n:")) != -1) switch (c) {
    case 't': threads = atoi(optarg); break;
    case 'd': secs = atoi(optarg); break;
    case 'n': iters = atol(optarg); break;
    default: die("usage: %s [-t threads] [-d secs] [-n iterations per unit]", argv[0]);
    }
  if (threads < 1 || secs < 1 || iters < 1) die("bad arguments");

  struct worker *w = calloc(threads, sizeof *w);
  pthread_barrier_init(&bar, NULL, threads + 1);
  for (int i = 0; i < threads; i++) {
    w[i].id = i;
    if (pthread_create(&w[i].th, NULL, worker_main, &w[i])) die("pthread_create failed");
  }
  struct rusage r0, r1;
  pthread_barrier_wait(&bar);
  getrusage(RUSAGE_SELF, &r0);
  uint64_t t0 = now_ns();
  sleep(secs);
  atomic_store(&stop, 1);
  uint64_t units = 0, sink = 0;
  size_t n = 0;
  for (int i = 0; i < threads; i++) {
    pthread_join(w[i].th, NULL);
    units += w[i].units;
    sink ^= w[i].sink;
    n += w[i].n;
  }
  double el = (now_ns() - t0) / 1e9;
  getrusage(RUSAGE_SELF, &r1);
  double cpu = tv_sec(r1.ru_utime) - tv_sec(r0.ru_utime) + tv_sec(r1.ru_stime) - tv_sec(r0.ru_stime);

  uint32_t *all = malloc((n ? n : 1) * sizeof *all);
  size_t k = 0;
  for (int i = 0; i < threads; i++) {
    memcpy(all + k, w[i].lat_us, w[i].n * sizeof *all);
    k += w[i].n;
  }
  qsort(all, n, sizeof *all, cmp_u32);
#define PCT(p) (n ? all[(size_t)((p) * (n - 1))] / 1000.0 : 0)
  printf("threads=%d units=%lu secs=%.2f units_per_s=%.0f cpus_used=%.2f p50_ms=%.3f p99_ms=%.3f p999_ms=%.3f max_ms=%.3f "
         "sink=%lu\n",
         threads, (unsigned long)units, el, units / el, cpu / el, PCT(0.5), PCT(0.99), PCT(0.999), n ? all[n - 1] / 1000.0 : 0,
         (unsigned long)(sink & 1));
  return 0;
}
