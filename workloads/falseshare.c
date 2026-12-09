/* lab-falseshare: each thread increments its own counter. With --pad 0 the
 * counters are packed into one cache line (false sharing); with --pad 64 or
 * 128 each counter has a line (or two, to defeat adjacent-line prefetch) to
 * itself. Same code, only the memory layout differs.
 *
 *   lab-falseshare [-t threads] [-p pad_bytes] [-d seconds]
 *
 * Without -d it runs forever and prints Mops/s every second. With -d it runs
 * that long and prints one result line: threads=N pad=P mops=X
 */
#include "common.h"

#include <getopt.h>
#include <sched.h>

static volatile int stop;
static char *area;
static size_t stride;

typedef struct {
  int id;
  pthread_t th;
} worker_t;

static void *worker(void *arg) {
  worker_t *w = arg;
  cpu_set_t set;
  CPU_ZERO(&set);
  CPU_SET(w->id % sysconf(_SC_NPROCESSORS_ONLN), &set);
  sched_setaffinity(0, sizeof set, &set);
  volatile uint64_t *c = (volatile uint64_t *)(area + w->id * stride);
  while (!stop)
    for (int i = 0; i < 100000; i++) (*c)++; /* load + store: the line bounces between cores */
  return NULL;
}

static uint64_t total(int n) {
  uint64_t s = 0;
  for (int i = 0; i < n; i++) s += *(volatile uint64_t *)(area + i * stride);
  return s;
}

int main(int argc, char **argv) {
  int threads = (int)sysconf(_SC_NPROCESSORS_ONLN), pad = 0, duration = 0, c;
  while ((c = getopt(argc, argv, "t:p:d:h")) != -1) {
    switch (c) {
    case 't': threads = atoi(optarg); break;
    case 'p': pad = atoi(optarg); break;
    case 'd': duration = atoi(optarg); break;
    default:
      fprintf(stderr, "usage: %s [-t threads] [-p pad_bytes: 0|64|128] [-d seconds]\n", argv[0]);
      return 2;
    }
  }
  setvbuf(stdout, NULL, _IOLBF, 0);
  stride = pad >= (int)sizeof(uint64_t) ? (size_t)pad : sizeof(uint64_t);
  if (posix_memalign((void **)&area, 4096, stride * threads + 4096)) die("out of memory");
  memset(area, 0, stride * threads + 4096);

  worker_t *ws = calloc(threads, sizeof *ws);
  for (int i = 0; i < threads; i++) {
    ws[i].id = i;
    pthread_create(&ws[i].th, NULL, worker, &ws[i]);
  }
  if (duration) {
    uint64_t a = total(threads), t0 = now_ns();
    sleep(duration);
    uint64_t b = total(threads), t1 = now_ns();
    stop = 1;
    for (int i = 0; i < threads; i++) pthread_join(ws[i].th, NULL);
    printf("threads=%d pad=%d mops=%.1f\n", threads, pad, (b - a) * 1e3 / (t1 - t0));
    return 0;
  }
  printf("falseshare: pid %d, %d threads, counters %zu bytes apart\n", getpid(), threads, stride);
  uint64_t prev = total(threads), tp = now_ns();
  for (;;) {
    sleep(1);
    uint64_t cur = total(threads), tn = now_ns();
    print_ts();
    printf("total %.1f Mops/s\n", (cur - prev) * 1e3 / (tn - tp));
    prev = cur;
    tp = tn;
  }
}
