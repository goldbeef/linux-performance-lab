/* allocbench: one malloc workload, measured for throughput, CPU and memory.
 * It links no allocator of its own: run it under
 * LD_PRELOAD=libtcmalloc_minimal.so.4 or libjemalloc.so.2 to compare, and it
 * prints the library that actually provides malloc.
 *
 *   -w local   each thread frees and allocates in its own set of 1024 live
 *              blocks (the thread-cache fast path)
 *   -w remote  thread pairs: one allocates, the other frees (cross-thread
 *              frees, as in a producer/consumer queue); -t counts threads
 *   -w frag    fill -m bytes, free 9 of every 10 blocks, refill the freed
 *              amount with larger blocks, then free everything; RSS after
 *              each phase shows how much memory the allocator holds on to
 *
 * Sizes are mostly small (75% 16-128 B, 19% up to 2 KiB, 6% up to 32 KiB)
 * for local/remote; frag uses 32 B-4 KiB, then 4-16 KiB to refill.
 * Prints one line of key=value pairs. */
#include "common.h"
#include <dlfcn.h>
#include <getopt.h>
#include <stdatomic.h>
#include <sys/resource.h>

#define SLOTS 1024
#define QCAP 4096
#define QBATCH 32

static atomic_int stop;
static pthread_barrier_t bar;
static uint64_t frag_bytes;

/* Wait in user space: sched_yield() would put the waiting side's time into
 * %sys and hide the allocator's own kernel time (mmap, madvise, faults). */
static inline void cpu_relax(void) {
#if defined(__x86_64__) || defined(__i386__)
  __builtin_ia32_pause();
#elif defined(__aarch64__)
  __asm__ __volatile__("yield");
#endif
}

static inline uint64_t rnd(uint64_t *s) {
  uint64_t x = *s;
  x ^= x << 13;
  x ^= x >> 7;
  x ^= x << 17;
  return *s = x;
}

static inline size_t mixed_size(uint64_t *s) {
  uint64_t r = rnd(s);
  unsigned b = r & 63;
  r >>= 6;
  if (b < 48) return 16 + r % 113;
  if (b < 60) return 129 + r % 1920;
  return 2049 + r % 30720;
}

static inline void *alloc_touch(size_t n) {
  char *p = malloc(n);
  if (!p) die("malloc(%zu) failed", n);
  p[0] = 1;
  p[n - 1] = 1;
  return p;
}

static uint64_t rss_bytes(void) {
  long pages = 0, res = 0;
  FILE *f = fopen("/proc/self/statm", "r");
  if (f) {
    if (fscanf(f, "%ld %ld", &pages, &res) != 2) res = 0;
    fclose(f);
  }
  return (uint64_t)res * (uint64_t)sysconf(_SC_PAGESIZE);
}

struct worker {
  pthread_t th;
  int id;
  uint64_t ops;
  /* remote: the queue a producer fills and its consumer drains */
  struct queue *q;
  /* frag */
  uint64_t live;
};

/* ---- local ---- */
static void *local_main(void *p) {
  struct worker *w = p;
  uint64_t s = 0x9E3779B97F4A7C15ull * (w->id + 1), n = 0;
  void **slot = malloc(SLOTS * sizeof *slot);
  for (int i = 0; i < SLOTS; i++) slot[i] = alloc_touch(mixed_size(&s));
  pthread_barrier_wait(&bar);
  while (!atomic_load_explicit(&stop, memory_order_relaxed)) {
    for (int k = 0; k < 1024; k++) {
      size_t i = rnd(&s) % SLOTS;
      free(slot[i]);
      slot[i] = alloc_touch(mixed_size(&s));
    }
    n += 1024;
  }
  for (int i = 0; i < SLOTS; i++) free(slot[i]);
  free(slot);
  w->ops = n;
  return NULL;
}

/* ---- remote: single-producer single-consumer ring, published in batches ---- */
struct queue {
  _Alignas(64) atomic_uint_fast64_t head;
  _Alignas(64) atomic_uint_fast64_t tail;
  _Alignas(64) atomic_int done;
  void *slot[QCAP];
};

static void *producer_main(void *p) {
  struct worker *w = p;
  struct queue *q = w->q;
  uint64_t s = 0x9E3779B97F4A7C15ull * (w->id + 1), tail = 0;
  pthread_barrier_wait(&bar);
  while (!atomic_load_explicit(&stop, memory_order_relaxed)) {
    if (tail - atomic_load_explicit(&q->head, memory_order_acquire) > QCAP - QBATCH) {
      cpu_relax();
      continue;
    }
    for (int k = 0; k < QBATCH; k++) q->slot[(tail + k) % QCAP] = alloc_touch(mixed_size(&s));
    tail += QBATCH;
    atomic_store_explicit(&q->tail, tail, memory_order_release);
  }
  atomic_store_explicit(&q->done, 1, memory_order_release);
  return NULL;
}

static void *consumer_main(void *p) {
  struct worker *w = p;
  struct queue *q = w->q;
  uint64_t head = 0, n = 0;
  pthread_barrier_wait(&bar);
  for (;;) {
    int done = atomic_load_explicit(&q->done, memory_order_acquire);
    uint64_t tail = atomic_load_explicit(&q->tail, memory_order_acquire);
    if (head == tail) {
      if (done) break;
      cpu_relax();
      continue;
    }
    n += tail - head;
    for (; head < tail; head++) free(q->slot[head % QCAP]);
    atomic_store_explicit(&q->head, head, memory_order_release);
  }
  w->ops = n;
  return NULL;
}

/* ---- frag ---- */
static void *frag_main(void *p) {
  struct worker *w = p;
  uint64_t s = 0x9E3779B97F4A7C15ull * (w->id + 1), n = 0, used = 0, live = 0;
  size_t cap = 1 << 16, cnt = 0;
  struct blk { char *p; size_t n; } *b = malloc(cap * sizeof *b);
  if (!b) die("out of memory");
  pthread_barrier_wait(&bar);
  /* fill: 32 B - 4 KiB, every byte written */
  while (used < frag_bytes) {
    size_t sz = 32 + rnd(&s) % 4065;
    if (cnt == cap) {
      cap *= 2;
      if (!(b = realloc(b, cap * sizeof *b))) die("out of memory");
    }
    b[cnt].p = malloc(sz);
    if (!b[cnt].p) die("malloc failed");
    memset(b[cnt].p, 0x5a, sz);
    b[cnt++].n = sz;
    used += sz;
    n++;
  }
  live = used;
  pthread_barrier_wait(&bar);
  pthread_barrier_wait(&bar); /* main has read RSS */
  /* free 9 of every 10: the survivors are scattered over all the memory */
  uint64_t freed = 0;
  for (size_t i = 0; i < cnt; i++)
    if (i % 10) {
      freed += b[i].n;
      free(b[i].p);
      b[i].p = NULL;
      n++;
    }
  live -= freed;
  pthread_barrier_wait(&bar);
  pthread_barrier_wait(&bar);
  /* refill the freed amount with larger blocks (4-16 KiB) */
  for (uint64_t got = 0; got < freed;) {
    size_t sz = 4097 + rnd(&s) % 12288;
    if (cnt == cap) {
      cap *= 2;
      if (!(b = realloc(b, cap * sizeof *b))) die("out of memory");
    }
    b[cnt].p = malloc(sz);
    if (!b[cnt].p) die("malloc failed");
    memset(b[cnt].p, 0x5a, sz);
    b[cnt++].n = sz;
    got += sz;
    live += sz;
    n++;
  }
  w->live = live;
  pthread_barrier_wait(&bar);
  pthread_barrier_wait(&bar);
  for (size_t i = 0; i < cnt; i++)
    if (b[i].p) {
      free(b[i].p);
      n++;
    }
  free(b);
  w->ops = n;
  pthread_barrier_wait(&bar);
  return NULL;
}

static double tv_sec(struct timeval t) { return t.tv_sec + t.tv_usec / 1e6; }

int main(int argc, char **argv) {
  const char *wl = "local";
  int threads = 1, secs = 2, c;
  frag_bytes = 256ull << 20;
  while ((c = getopt(argc, argv, "w:t:d:m:")) != -1) switch (c) {
    case 'w': wl = optarg; break;
    case 't': threads = atoi(optarg); break;
    case 'd': secs = atoi(optarg); break;
    case 'm': frag_bytes = parse_size(optarg); break;
    default: die("usage: %s [-w local|remote|frag] [-t threads] [-d secs] [-m frag-bytes]", argv[0]);
    }
  if (threads < 1) die("bad -t");
  int mode = !strcmp(wl, "local") ? 0 : !strcmp(wl, "remote") ? 1 : !strcmp(wl, "frag") ? 2 : -1;
  if (mode < 0) die("unknown workload: %s", wl);
  if (mode == 1 && threads < 2) threads = 2;
  if (mode == 1) threads &= ~1;
  if (mode == 2) frag_bytes /= threads;

  Dl_info di;
  void *(*volatile mp)(size_t) = malloc;
  const char *lib = dladdr((void *)mp, &di) && di.dli_fname ? di.dli_fname : "?";

  struct worker *w = calloc(threads, sizeof *w);
  struct queue *qs = NULL;
  pthread_barrier_init(&bar, NULL, threads + 1);
  if (mode == 1) {
    qs = aligned_alloc(64, (threads / 2) * sizeof *qs);
    memset(qs, 0, (threads / 2) * sizeof *qs);
  }
  for (int i = 0; i < threads; i++) {
    w[i].id = i;
    void *(*fn)(void *) = mode == 0 ? local_main : mode == 2 ? frag_main : (i % 2 ? consumer_main : producer_main);
    if (mode == 1) w[i].q = &qs[i / 2];
    if (pthread_create(&w[i].th, NULL, fn, &w[i])) die("pthread_create failed");
  }

  struct rusage r0, r1;
  uint64_t rss_full = 0, rss_holes = 0, rss_refill = 0, rss_empty = 0;
  pthread_barrier_wait(&bar);
  getrusage(RUSAGE_SELF, &r0);
  uint64_t t0 = now_ns();
  if (mode == 2) {
    pthread_barrier_wait(&bar);
    rss_full = rss_bytes();
    pthread_barrier_wait(&bar);
    pthread_barrier_wait(&bar);
    rss_holes = rss_bytes();
    pthread_barrier_wait(&bar);
    pthread_barrier_wait(&bar);
    rss_refill = rss_bytes();
    pthread_barrier_wait(&bar);
    pthread_barrier_wait(&bar);
    rss_empty = rss_bytes();
  } else {
    sleep(secs);
    atomic_store(&stop, 1);
  }
  uint64_t ops = 0, live = 0;
  for (int i = 0; i < threads; i++) {
    pthread_join(w[i].th, NULL);
    ops += w[i].ops;
    live += w[i].live;
  }
  double el = (now_ns() - t0) / 1e9;
  getrusage(RUSAGE_SELF, &r1);
  double user = tv_sec(r1.ru_utime) - tv_sec(r0.ru_utime), sys = tv_sec(r1.ru_stime) - tv_sec(r0.ru_stime);

  printf("allocator=%s workload=%s threads=%d ops=%lu secs=%.2f mops=%.2f cpu_ns_per_op=%.1f sys_pct=%.1f "
         "minflt=%ld rss_peak_mb=%.1f",
         lib, wl, threads, (unsigned long)ops, el, ops / el / 1e6, ops ? (user + sys) * 1e9 / ops : 0,
         user + sys > 0 ? 100 * sys / (user + sys) : 0, r1.ru_minflt - r0.ru_minflt, r1.ru_maxrss / 1024.0);
  if (mode == 2)
    printf(" rss_full_mb=%.1f rss_holes_mb=%.1f rss_refill_mb=%.1f live_mb=%.1f rss_empty_mb=%.1f",
           rss_full / 1048576.0, rss_holes / 1048576.0, rss_refill / 1048576.0, live / 1048576.0,
           rss_empty / 1048576.0);
  putchar('\n');
  return 0;
}
