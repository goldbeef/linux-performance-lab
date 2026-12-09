/* lab-sockdemo: a tiny TCP service and load generator for the socket-level
 * faults that stock tools cannot produce.
 *
 * Protocol: the client sends a line ("GET\n"); the server answers RESP bytes.
 *
 *   lab-sockdemo server [-p port=19500] [-b backlog=128] [-a accept_delay_ms=0] [-n] [-r resp=64]
 *       -n  never close a connection after the peer closes it (CLOSE_WAIT leak)
 *   lab-sockdemo client [-p port=19500] [-c conns=8] [-m crr|rr] [-r resp=64] [-i interval_ms=0]
 *       crr: connect, one request, close (short connections); rr: one connection per thread
 *
 * The client prints, every second: ok/s, latency p50/p99/max in ms, and the
 * errors seen, by errno name.
 */
#include "common.h"

#include <arpa/inet.h>
#include <getopt.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/epoll.h>
#include <sys/socket.h>

static int port = 19500, resp = 64;

/* ---------------- server ---------------- */

static int backlog = 128, accept_delay_ms, no_close;
static int ep;
static char *resp_buf;

static void *acceptor(void *arg) {
  int lfd = *(int *)arg;
  unsigned long accepted = 0, failed = 0;
  uint64_t last = now_ns();
  for (;;) {
    int fd = accept(lfd, NULL, NULL);
    if (fd < 0) {
      failed++;
      if (errno == EMFILE || errno == ENFILE) usleep(100000);
    } else {
      accepted++;
      struct epoll_event ev = {.events = EPOLLIN, .data.fd = fd};
      epoll_ctl(ep, EPOLL_CTL_ADD, fd, &ev);
    }
    if (accept_delay_ms) usleep(accept_delay_ms * 1000);
    if (now_ns() - last > 5000000000ull) {
      print_ts();
      printf("server: accepted %lu, accept errors %lu%s\n", accepted, failed,
             failed ? " (last: Too many open files?)" : "");
      last = now_ns();
    }
  }
  return NULL;
}

static int run_server(void) {
  int lfd = socket(AF_INET, SOCK_STREAM, 0), one = 1;
  setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
  struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  if (bind(lfd, (struct sockaddr *)&a, sizeof a) || listen(lfd, backlog)) die("bind/listen :%d: %s", port, strerror(errno));
  resp_buf = malloc(resp);
  memset(resp_buf, 'x', resp);
  ep = epoll_create1(0);
  printf("sockdemo server: pid %d, 127.0.0.1:%d backlog=%d accept_delay=%dms%s\n", getpid(), port, backlog,
         accept_delay_ms, no_close ? " NEVER CLOSES" : "");
  pthread_t t;
  pthread_create(&t, NULL, acceptor, &lfd);
  struct epoll_event evs[256];
  char buf[4096];
  for (;;) {
    int n = epoll_wait(ep, evs, 256, -1);
    for (int i = 0; i < n; i++) {
      int fd = evs[i].data.fd;
      ssize_t r = read(fd, buf, sizeof buf);
      if (r > 0) {
        for (ssize_t k = 0; k < r; k++)
          if (buf[k] == '\n' && write(fd, resp_buf, resp) < 0) break;
      } else if (r == 0 || errno != EAGAIN) {
        epoll_ctl(ep, EPOLL_CTL_DEL, fd, NULL);
        if (!no_close) close(fd); /* the bug: with -n the socket stays in CLOSE_WAIT */
      }
    }
  }
}

/* ---------------- client ---------------- */

static int conns = 8, interval_ms, mode_rr;
static samples_t lat;
static pthread_mutex_t err_mu = PTHREAD_MUTEX_INITIALIZER;
static unsigned long errs[256];

static void count_err(int e) {
  pthread_mutex_lock(&err_mu);
  errs[e < 256 ? e : 0]++;
  pthread_mutex_unlock(&err_mu);
}

static int dial(void) {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0) return -errno;
  struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  struct timeval tv = {.tv_sec = 10};
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  if (connect(fd, (struct sockaddr *)&a, sizeof a)) {
    int e = errno;
    close(fd);
    return -e;
  }
  return fd;
}

static int request(int fd, char *buf) {
  if (write(fd, "GET\n", 4) != 4) return errno ? errno : EPIPE;
  for (int got = 0; got < resp;) {
    ssize_t r = read(fd, buf, resp - got);
    if (r <= 0) return r == 0 ? ECONNRESET : errno;
    got += r;
  }
  return 0;
}

static void *client_worker(void *arg) {
  (void)arg;
  char *buf = malloc(resp);
  int fd = -1;
  for (;;) {
    uint64_t t0 = now_ns();
    int e;
    if (fd < 0) {
      fd = dial();
      if (fd < 0) {
        count_err(-fd);
        fd = -1;
        usleep(10000); /* back off a little on errors such as EADDRNOTAVAIL */
        continue;
      }
    }
    e = request(fd, buf);
    if (e) {
      count_err(e);
      close(fd);
      fd = -1;
      continue;
    }
    samples_add(&lat, (now_ns() - t0) / 1000);
    if (!mode_rr) {
      close(fd);
      fd = -1;
    }
    if (interval_ms) usleep(interval_ms * 1000);
  }
  return NULL;
}

static int run_client(void) {
  samples_init(&lat, 1 << 22);
  printf("sockdemo client: pid %d, %d %s connections to 127.0.0.1:%d\n", getpid(), conns,
         mode_rr ? "persistent" : "short", port);
  for (int i = 0; i < conns; i++) {
    pthread_t t;
    pthread_create(&t, NULL, client_worker, NULL);
  }
  for (;;) {
    sleep(1);
    pct_t p = samples_take(&lat);
    char eb[512] = "";
    pthread_mutex_lock(&err_mu);
    for (int e = 0; e < 256; e++)
      if (errs[e]) {
        size_t l = strlen(eb);
        snprintf(eb + l, sizeof eb - l, " %s=%lu", e ? strerrorname_np(e) ? strerrorname_np(e) : "?" : "other", errs[e]);
        errs[e] = 0;
      }
    pthread_mutex_unlock(&err_mu);
    print_ts();
    printf("ok/s=%-6zu latency_ms p50=%.2f p99=%.2f max=%.2f errors:%s\n", p.n, p.p50 / 1e3, p.p99 / 1e3,
           p.max / 1e3, *eb ? eb : " none");
  }
  return 0;
}

int main(int argc, char **argv) {
  if (argc < 2 || (strcmp(argv[1], "server") && strcmp(argv[1], "client"))) {
    fprintf(stderr,
            "usage: %s server [-p port] [-b backlog] [-a accept_delay_ms] [-n] [-r resp]\n"
            "       %s client [-p port] [-c conns] [-m crr|rr] [-r resp] [-i interval_ms]\n",
            argv[0], argv[0]);
    return 2;
  }
  int server = !strcmp(argv[1], "server"), c;
  setvbuf(stdout, NULL, _IOLBF, 0);
  optind = 2;
  while ((c = getopt(argc, argv, "p:b:a:nr:c:m:i:")) != -1) {
    switch (c) {
    case 'p': port = atoi(optarg); break;
    case 'b': backlog = atoi(optarg); break;
    case 'a': accept_delay_ms = atoi(optarg); break;
    case 'n': no_close = 1; break;
    case 'r': resp = atoi(optarg); break;
    case 'c': conns = atoi(optarg); break;
    case 'm': mode_rr = !strcmp(optarg, "rr"); break;
    case 'i': interval_ms = atoi(optarg); break;
    default: return 2;
    }
  }
  return server ? run_server() : run_client();
}
