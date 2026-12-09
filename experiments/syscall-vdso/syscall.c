/* exp-syscall: what one call costs, in ns, for calls that do (almost) no
 * work: the cost is the user/kernel transition itself, or its absence for
 * the vDSO. Prints CSV "op,ns_per_op" (best of 5 runs per op).
 *
 *   exp-syscall [-o op]   (one op only)
 */
#include "common.h"

#include <fcntl.h>
#include <getopt.h>
#include <sys/syscall.h>
#include <sys/time.h>

static int zero_fd, null_fd;
static char byte;

static void op_loop(void) { __asm__ volatile("" ::: "memory"); }
static void op_vdso_clock(void) { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); }
static void op_sys_clock(void) { struct timespec ts; syscall(SYS_clock_gettime, CLOCK_MONOTONIC, &ts); }
static void op_vdso_tod(void) { struct timeval tv; gettimeofday(&tv, NULL); }
static void op_getppid(void) { syscall(SYS_getppid); }
static void op_read(void) { if (read(zero_fd, &byte, 1) != 1) die("read"); }
static void op_write(void) { if (write(null_fd, &byte, 1) != 1) die("write"); }

static const struct {
  const char *name;
  void (*fn)(void);
  uint64_t iters;
} ops[] = {
    {"empty loop", op_loop, 50000000},
    {"clock_gettime vDSO", op_vdso_clock, 20000000},
    {"gettimeofday vDSO", op_vdso_tod, 20000000},
    {"clock_gettime syscall", op_sys_clock, 3000000},
    {"getppid syscall", op_getppid, 3000000},
    {"read 1B /dev/zero", op_read, 2000000},
    {"write 1B /dev/null", op_write, 2000000},
};

int main(int argc, char **argv) {
  const char *only = NULL;
  int c;
  while ((c = getopt(argc, argv, "o:h")) != -1) {
    if (c == 'o') only = optarg;
    else { fprintf(stderr, "usage: %s [-o op]\n", argv[0]); return 2; }
  }
  zero_fd = open("/dev/zero", O_RDONLY);
  null_fd = open("/dev/null", O_WRONLY);
  printf("op,ns_per_op\n");
  for (size_t i = 0; i < sizeof ops / sizeof ops[0]; i++) {
    if (only && strcmp(only, ops[i].name)) continue;
    double best = 1e18;
    for (int r = 0; r < 5; r++) {
      uint64_t t0 = now_ns();
      for (uint64_t k = 0; k < ops[i].iters; k++) ops[i].fn();
      double ns = (double)(now_ns() - t0) / ops[i].iters;
      if (ns < best) best = ns;
    }
    printf("%s,%.1f\n", ops[i].name, best);
  }
  return 0;
}
