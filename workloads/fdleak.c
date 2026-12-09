/* lab-fdleak: a service that opens a log file per session and never closes
 * it. Once the descriptor limit (ulimit -n) is reached, every new open fails
 * with EMFILE, which is what the application would report.
 *
 *   lab-fdleak [-r opens_per_sec=200] [-f path]
 */
#include "common.h"

#include <fcntl.h>
#include <getopt.h>
#include <sys/resource.h>

__attribute__((noinline)) static int open_session_log(const char *path) {
  return open(path, O_WRONLY | O_CREAT | O_APPEND, 0644); /* never closed */
}

int main(int argc, char **argv) {
  int rate = 200, c;
  const char *path = "/var/tmp/linux-perf-lab/data/fdleak-session.log";
  while ((c = getopt(argc, argv, "r:f:h")) != -1) {
    switch (c) {
    case 'r': rate = atoi(optarg); break;
    case 'f': path = optarg; break;
    default: fprintf(stderr, "usage: %s [-r opens_per_sec=200] [-f path]\n", argv[0]); return 2;
    }
  }
  setvbuf(stdout, NULL, _IOLBF, 0);
  struct rlimit rl;
  getrlimit(RLIMIT_NOFILE, &rl);
  printf("fdleak: pid %d, %d opens/s of %s, RLIMIT_NOFILE=%lu\n", getpid(), rate, path, (unsigned long)rl.rlim_cur);
  unsigned long opened = 0, emfile = 0, other = 0;
  for (int tick = 1;; tick++) {
    for (int i = 0; i < rate / 10; i++) {
      int fd = open_session_log(path);
      if (fd >= 0) opened++;
      else if (errno == EMFILE) emfile++;
      else other++;
    }
    usleep(100000);
    if (tick % 50 == 0) {
      print_ts();
      printf("open fds=%lu EMFILE errors=%lu other errors=%lu%s\n", opened + 3, emfile, other,
             emfile ? "  <- open: Too many open files" : "");
    }
  }
}
