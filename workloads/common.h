/* Shared helpers for the lab workloads. Header-only on purpose: every
 * workload is a single .c file that builds with `cc -O2 -pthread`. */
#ifndef LAB_COMMON_H
#define LAB_COMMON_H

#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static inline uint64_t now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

__attribute__((noreturn, format(printf, 1, 2))) static void die(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vfprintf(stderr, fmt, ap);
  va_end(ap);
  fputc('\n', stderr);
  exit(1);
}

/* "64k", "256M", "1G" -> bytes. */
static inline uint64_t parse_size(const char *s) {
  char *end;
  double v = strtod(s, &end);
  switch (*end) {
  case 'k': case 'K': v *= 1024; break;
  case 'm': case 'M': v *= 1024 * 1024; break;
  case 'g': case 'G': v *= 1024.0 * 1024 * 1024; break;
  case '\0': break;
  default: die("bad size: %s", s);
  }
  return (uint64_t)v;
}

static inline uint64_t mem_total_bytes(void) {
  FILE *f = fopen("/proc/meminfo", "r");
  char line[256];
  uint64_t kb = 0;
  if (!f) return 0;
  while (fgets(line, sizeof line, f))
    if (sscanf(line, "MemTotal: %lu kB", (unsigned long *)&kb) == 1) break;
  fclose(f);
  return kb * 1024;
}

/* Busy-wait for ns nanoseconds of wall time. */
static inline void spin_ns(uint64_t ns) {
  uint64_t end = now_ns() + ns;
  while (now_ns() < end) {
  }
}

/* A fixed amount of CPU work, so that preemption shows up as a longer
 * duration. Calibrate with calibrate_loops(). */
static inline void burn_loops(uint64_t n) {
  volatile uint64_t x = 0;
  for (uint64_t i = 0; i < n; i++) x += i;
}

static inline uint64_t calibrate_loops(uint64_t target_ns) {
  uint64_t n = 1000, best = UINT64_MAX;
  for (;;) {
    uint64_t t0 = now_ns();
    burn_loops(n);
    uint64_t dt = now_ns() - t0;
    if (dt > 2000000) break;
    n *= 2;
  }
  for (int i = 0; i < 5; i++) { /* min of 5 runs ~= uncontended speed */
    uint64_t t0 = now_ns();
    burn_loops(n);
    uint64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
  }
  return best ? n * target_ns / best : n;
}

/* ---- latency samples: collect per report interval, then sort ---- */

typedef struct {
  pthread_mutex_t mu;
  uint64_t *v;
  size_t n, cap;
  uint64_t dropped;
} samples_t;

static inline void samples_init(samples_t *s, size_t cap) {
  pthread_mutex_init(&s->mu, NULL);
  s->v = (uint64_t *)malloc(cap * sizeof *s->v);
  s->n = 0;
  s->cap = cap;
  s->dropped = 0;
  if (!s->v) die("out of memory");
}

static inline void samples_add(samples_t *s, uint64_t x) {
  pthread_mutex_lock(&s->mu);
  if (s->n < s->cap) s->v[s->n++] = x;
  else s->dropped++;
  pthread_mutex_unlock(&s->mu);
}

static int cmp_u64(const void *a, const void *b) {
  uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
  return x < y ? -1 : x > y;
}

typedef struct {
  size_t n;
  uint64_t p50, p90, p99, p999, max;
} pct_t;

/* Sorts and resets the sample set; returns percentiles. */
static inline pct_t samples_take(samples_t *s) {
  pct_t r = {0};
  pthread_mutex_lock(&s->mu);
  size_t n = s->n;
  uint64_t *v = (uint64_t *)malloc((n ? n : 1) * sizeof *v);
  if (n) memcpy(v, s->v, n * sizeof *v);
  s->n = 0;
  pthread_mutex_unlock(&s->mu);
  if (n) {
    qsort(v, n, sizeof *v, cmp_u64);
    r.n = n;
    r.p50 = v[n * 50 / 100];
    r.p90 = v[n * 90 / 100];
    r.p99 = v[n * 99 / 100];
    r.p999 = v[n * 999 / 1000];
    r.max = v[n - 1];
  }
  free(v);
  return r;
}

static inline void print_ts(void) {
  time_t t = time(NULL);
  struct tm tm;
  localtime_r(&t, &tm);
  printf("%02d:%02d:%02d ", tm.tm_hour, tm.tm_min, tm.tm_sec);
}

#endif
