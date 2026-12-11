/* lab-latprobe: a stand-in "latency-sensitive service".
 *
 * Every interval it wakes up on an absolute timer and does a fixed amount of
 * CPU work. Each second it prints:
 *   wake  - how late the wakeup was (scheduler / run-queue / throttling delay)
 *   work  - how long the fixed work took (preemption, frequency, cache misses)
 *   total - wake + work: what a request would see
 *
 *   lab-latprobe [-i interval_us] [-w work_us | -l loops] [-t threads] [-d seconds] [-m size]
 *
 * The work is calibrated at start so that it takes work_us on this machine as
 * it is now, and the header line prints the resulting loop count. To compare
 * two conditions, calibrate once (the baseline run) and pass that count with
 * -l to later runs: calibrating again under load would absorb the slowdown.
 *
 * -m SIZE makes the work memory-bound: it reads cache lines scattered over a
 * SIZE buffer instead of spinning in registers, so it slows down when someone
 * else evicts it from the shared cache or saturates memory bandwidth. A buffer
 * about the size of the L3 slows down the most (membw-noisy-neighbor measures
 * this): alone it mostly stays in cache, next to a streaming neighbour it
 * goes to memory.
 */
#include "common.h"

#include <getopt.h>

static uint64_t interval_us = 1000, work_us = 100, loops;
static samples_t wake_s, work_s, total_s;
static volatile char *membuf;
static size_t mem_lines;

static void mem_work(uint64_t n) {
  static __thread uint64_t pos;
  uint64_t sum = 0;
  for (uint64_t i = 0; i < n; i++) {
    pos = (pos + 4099) % mem_lines; /* prime stride: defeats the prefetcher */
    sum += membuf[pos * 64];
  }
  if (sum == 42) putchar(0);
}

static void do_work(uint64_t n) {
  if (membuf) mem_work(n);
  else burn_loops(n);
}

static uint64_t calibrate_work(uint64_t target_ns) {
  uint64_t n = 1000, best = UINT64_MAX;
  for (;;) {
    uint64_t t0 = now_ns();
    do_work(n);
    if (now_ns() - t0 > 2000000) break;
    n *= 2;
  }
  for (int i = 0; i < 5; i++) {
    uint64_t t0 = now_ns();
    do_work(n);
    uint64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
  }
  return best ? n * target_ns / best : n;
}

static void *worker(void *arg) {
  (void)arg;
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  uint64_t next = (uint64_t)ts.tv_sec * 1000000000ull + ts.tv_nsec;
  for (;;) {
    next += interval_us * 1000;
    ts.tv_sec = next / 1000000000ull;
    ts.tv_nsec = next % 1000000000ull;
    while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL) == EINTR) {
    }
    uint64_t woke = now_ns();
    do_work(loops);
    uint64_t done = now_ns();
    uint64_t late = woke > next ? woke - next : 0;
    samples_add(&wake_s, late / 1000);
    samples_add(&work_s, (done - woke) / 1000);
    samples_add(&total_s, (done - next) / 1000);
    /* If we fell far behind, skip missed periods instead of bursting. */
    if (done > next + 100 * interval_us * 1000) next = done;
  }
  return NULL;
}

int main(int argc, char **argv) {
  int threads = 1, duration = 0, c;
  uint64_t memsize = 0;
  while ((c = getopt(argc, argv, "i:w:l:t:d:m:h")) != -1) {
    switch (c) {
    case 'i': interval_us = strtoull(optarg, 0, 10); break;
    case 'w': work_us = strtoull(optarg, 0, 10); break;
    case 'l': loops = strtoull(optarg, 0, 10); break;
    case 't': threads = atoi(optarg); break;
    case 'd': duration = atoi(optarg); break;
    case 'm': memsize = parse_size(optarg); break;
    default:
      fprintf(stderr, "usage: %s [-i interval_us=1000] [-w work_us=100 | -l loops] [-t threads=1] [-d seconds] [-m size]\n", argv[0]);
      return 2;
    }
  }
  setvbuf(stdout, NULL, _IOLBF, 0);
  if (memsize) {
    mem_lines = memsize / 64;
    membuf = malloc(memsize);
    if (!membuf) die("out of memory");
    memset((char *)membuf, 1, memsize);
  }
  if (!loops) loops = calibrate_work(work_us * 1000);
  size_t cap = (size_t)threads * (1000000 / (interval_us ? interval_us : 1) + 16) * 2;
  samples_init(&wake_s, cap);
  samples_init(&work_s, cap);
  samples_init(&total_s, cap);
  printf("latprobe: pid %d, %d thread(s), every %luus do %s work: loops=%lu (-w %lu calibrates it, -l fixes it)\n",
         getpid(), threads, (unsigned long)interval_us, membuf ? "memory-bound" : "CPU", (unsigned long)loops,
         (unsigned long)work_us);
  for (int i = 0; i < threads; i++) {
    pthread_t t;
    pthread_create(&t, NULL, worker, NULL);
  }
  for (int sec = 1; !duration || sec <= duration; sec++) {
    sleep(1);
    pct_t w = samples_take(&wake_s), k = samples_take(&work_s), t = samples_take(&total_s);
    print_ts();
    printf("n=%-6zu wake_us p50=%-6lu p99=%-7lu max=%-7lu | work_us p50=%-6lu p99=%-7lu | total_us p99=%-7lu max=%lu\n",
           t.n, (unsigned long)w.p50, (unsigned long)w.p99, (unsigned long)w.max, (unsigned long)k.p50,
           (unsigned long)k.p99, (unsigned long)t.p99, (unsigned long)t.max);
  }
  return 0;
}
