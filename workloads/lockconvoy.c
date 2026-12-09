/* lab-lockconvoy: a service whose worker threads share one mutex and do slow
 * work (sleep, i.e. an IO call) while holding it. Throughput is capped at
 * 1/hold, every other thread queues on the futex, and the CPU stays idle.
 *
 *   lab-lockconvoy [-t threads=16] [-H hold_us=5000] [-s] [-k think_us=200]
 *     -s  spin while holding instead of sleeping (CPU-bound variant)
 *
 * Prints, every second: requests/s and lock wait p50/p99/max in ms.
 */
#include "common.h"

#include <getopt.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static uint64_t hold_us = 5000, think_us = 200;
static int spin_hold;
static samples_t waits;

/* Named like application code so stacks read naturally. */
__attribute__((noinline)) static void update_shared_cache(void) {
  if (spin_hold) spin_ns(hold_us * 1000);
  else usleep(hold_us); /* e.g. a blocking write while holding the lock */
}

static void *worker(void *arg) {
  (void)arg;
  for (;;) {
    uint64_t t0 = now_ns();
    pthread_mutex_lock(&lock);
    samples_add(&waits, (now_ns() - t0) / 1000);
    update_shared_cache();
    pthread_mutex_unlock(&lock);
    spin_ns(think_us * 1000);
  }
  return NULL;
}

int main(int argc, char **argv) {
  int threads = 16, c;
  while ((c = getopt(argc, argv, "t:H:k:sh")) != -1) {
    switch (c) {
    case 't': threads = atoi(optarg); break;
    case 'H': hold_us = strtoull(optarg, 0, 10); break;
    case 'k': think_us = strtoull(optarg, 0, 10); break;
    case 's': spin_hold = 1; break;
    default:
      fprintf(stderr, "usage: %s [-t threads=16] [-H hold_us=5000] [-k think_us=200] [-s]\n", argv[0]);
      return 2;
    }
  }
  setvbuf(stdout, NULL, _IOLBF, 0);
  samples_init(&waits, 1 << 20);
  printf("lockconvoy: pid %d, %d threads, lock held %luus per request (%s)\n", getpid(), threads,
         (unsigned long)hold_us, spin_hold ? "spinning" : "sleeping");
  for (int i = 0; i < threads; i++) {
    pthread_t t;
    pthread_create(&t, NULL, worker, NULL);
  }
  for (;;) {
    sleep(1);
    pct_t p = samples_take(&waits);
    print_ts();
    printf("requests/s=%-6zu lock_wait_ms p50=%.1f p99=%.1f max=%.1f\n", p.n, p.p50 / 1e3, p.p99 / 1e3,
           p.max / 1e3);
  }
}
