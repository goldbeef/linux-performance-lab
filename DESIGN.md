# Linux 性能实验室：设计文档

2026-12-09

## 目标与定位

linux-performance-lab 是一个可复现的 Linux 性能问题实验室：一条命令注入一个已知根因的性能问题，并能自检“问题确实发生了”。它对应 side-project-ideas 中的 PT2，在 perfdiag 的 `scenarios/inject.sh`（6 个场景）基础上扩展而来。

实验室分两部分，服务三类用途：

| 部分 | 内容 | 用途 |
| --- | --- | --- |
| 故障场景（scenarios） | 约 30 个可注入的性能问题，每个有已知根因、预期现象和自检 | 手工排障练习；perfdiag（PT1）的评测基准；博客中“现象→工具→根因”的素材 |
| 量化实验（experiments） | 6 个对照实验，每个回答一个问题并给出数字 | 系列博客；PT3 回归检测的基准负载 |
| 负载来源 | 优先用现成工具（stress-ng、fio、iperf3、netperf、tc 等）；现成工具做不到的，才用 C 手写小 demo（约 10 个） | 少写代码、结果可信、读者能在自己机器上用同样的工具复现 |

设计原则：

- **根因单一且已知**：每个场景只引入一个原因，并用文字写明，便于判分。
- **可自检**：每个场景带 `verify()`，用内核计数器证明故障生效，避免“注入了但没现象”。
- **用完即恢复**：所有 sysctl、tc、cgroup 改动都记录原值并在退出时还原，Ctrl-C 也一样。
- **现成工具优先**：能用已有工具注入的就用已有工具，只有做不到时才手写 C demo，并在文档中写明“为什么现成工具不行”。
- **bash 作为入口**：`lab` 命令和所有场景都是 bash，负责参数、依赖检查、系统设置的修改与还原；C demo 只负责产生负载。
- **与 perfdiag 兼容**：场景文件沿用 perfdiag eval 的头部格式，`perfdiag eval -scenarios <lab>/scenarios` 可直接使用。

## 总体架构

整个实验室是一个 bash 入口 `lab`，加一组场景脚本（调用现成工具），再加少量 C demo。目标机需要 bash、make、cc，以及各场景用到的工具（`lab setup` 一键安装），无需 Go 或 Python。

### 目录结构

```
linux-performance-lab/
  lab                    # CLI 入口（bash）
  Makefile               # 编译 workloads/*.c 与 experiments/*/*.c 到 bin/
  lib/scenario.sh        # 场景公共函数：sysctl 保存/还原、cgroup v2、计数器差值、PSI
  scenarios/<name>.sh    # 一个文件一个故障场景
  workloads/*.c          # 手写 C demo（仅现成工具做不到的），编译为 bin/lab-<name>
  experiments/<name>/    # README.md（问题/方法/结果）+ run.sh + bench.c
  runs/<时间>-<name>/    # 每次运行的记录：meta.json、setup.log、verify 结果
```

### lab 命令

| 命令 | 作用 |
| --- | --- |
| `lab list [-c cpu] [-t app-bug]` | 列出场景：名称、分类、标签、一句话描述、依赖是否满足 |
| `lab info <name>` | 显示症状、根因、建议观察命令、会改动的系统设置 |
| `sudo lab run <name> [-d 300] [-y]` | 注入故障，持续 d 秒或到 Ctrl-C，然后清理 |
| `sudo lab verify [name...] [-d 20]` | 自检：逐个短跑场景，用 `verify()` 确认故障生效，输出通过表 |
| `sudo lab stop` | 结束正在运行的场景并执行清理 |
| `sudo lab setup` | 用 apt / dnf 安装依赖工具并编译 C demo |
| `lab check` | 检查环境：cgroup v2、PSI、netem 模块、THP、NUMA、cpufreq、依赖命令 |
| `lab exp list` / `lab exp run <name>` | 运行量化实验，结果写入 `experiments/<name>/results/` |

### 场景文件格式

头部沿用 perfdiag eval 的 `# key: value`（description、symptom、root_cause、expect、tools、pid、requires、warmup），perfdiag 可原样读取。实验室自用的元数据写成 `#@ key: value`，perfdiag 的解析正则不匹配这种行，会直接忽略：

```bash
# description: cgroup CPU 限流：cpu.max=20ms/100ms，进程想用 2 核
# symptom: 服务（PID {pid}）响应变慢，但主机 CPU 并不忙
# root_cause: 进程所在 cgroup 的 cpu.max 配额过低，nr_throttled 持续增长 ...
# expect: throttl|cpu.max|quota
# pid: stress-ng-cpu
# requires: stress-ng
# warmup: 3
#@ category: cpu
#@ tags: cgroup
#@ observe: cat /sys/fs/cgroup/lab-throttle/cpu.stat
#@ observe: cyclictest 或 bin/lab-latprobe 的唤醒延迟 p99 跳到 ~80ms
#@ changes: 创建 cgroup /sys/fs/cgroup/lab-throttle
. "${LAB_ROOT:?export LAB_ROOT=<lab 目录>}/lib/scenario.sh"
setup()    { ... }   # 启动故障并保持运行，结束时整个进程组被杀
teardown() { ... }   # 还原系统改动，成功、失败、Ctrl-C 都会执行
verify()   { ... }   # 可选：用计数器证明故障生效，打印证据，返回 0/1
check()    { ... }   # 可选：前置条件（如需要块设备、多 NUMA 节点），不满足则跳过
```

### 一次 `lab run` 的流程

1. 解析头部，检查 Linux、root、`requires` 命令和 `check()`；不满足则说明原因并退出。
2. 列出 `#@ changes` 并要求确认（`-y` 跳过），按需执行 `make`。
3. 创建 `runs/<时间>-<name>/`，写入 meta.json（症状、根因、开始时间、主机信息），作为评测的标准答案。
4. 在独立进程组中启动 `setup()`，输出写到 setup.log。
5. 等待 warmup 秒，解析 `pid`，运行 `verify()` 并记录结果，打印 `#@ observe` 提示。
6. 等到时长结束、setup 提前退出或 Ctrl-C；杀掉进程组，执行 `teardown()`，记录结束时间。

正在运行的场景记录在 `/run/linux-perf-lab/current`，`lab stop` 和第二次 `lab run` 都会读它，防止两个场景叠加。

## 故障场景清单

首批 31 个场景，按症状所在的子系统分为 CPU 与调度、内存、磁盘与文件系统、网络四类，外加一个无故障基线（这也是 USE 方法的排查顺序：先看哪个资源异常）。根因在应用代码的场景（lock-contention、memory-leak、fd-leak、close-wait-leak）另加 `#@ tags: app-bug` 标签，`lab list -t app-bug` 可按根因筛选，不影响主分类。标 ★ 的是 inject.sh 已有的 6 个，迁移过来并补上 verify。注入方式一栏中，`lab-*` 是手写 C demo，其余都是现成工具。所有网络场景只作用于 lo，不影响机器对外连接。

每个场景配一个“受害者”，让现象有可量化的 p99，而不只是“机器很忙”：调度延迟用 cyclictest，网络延迟用 netperf TCP_RR / sockperf，IO 延迟用 fio 自带的 clat 分位数；只有需要“固定工作量耗时”（被抢占、降频、cache miss 拉长）时才用手写的 `lab-latprobe`。

### CPU 与调度（9）

| 场景 | 注入方式 | 预期现象 / 应得出的根因 | verify 依据 |
| --- | --- | --- | --- |
| cpu-saturation ★ | `stress-ng --cpu 2×nproc` + cyclictest | 运行队列 > CPU 数，runqlat 长尾，cyclictest 延迟上升 | /proc/stat procs_running > nproc |
| cgroup-throttle ★ | cgroup v2 `cpu.max=20000 100000`，内放 `stress-ng --cpu 2` + cyclictest | 主机 CPU 空闲，但进程被限流，cyclictest max ≈ 80ms | cpu.stat nr_throttled 增长 |
| cpu-pinned-contention | `stress-ng --cpu 8 --taskset 0`，cyclictest 也绑 CPU0 | 单核 100%，其余核空闲；整体利用率低但延迟高 | CPU0 busy > 90%，其余 < 30% |
| syscall-storm ★ | `stress-ng --get nproc`（循环调用 get* 系统调用） | %sys 很高，syscount 显示单进程海量 get* 调用 | /proc/stat system 占比 > 50% |
| context-switch-storm | `stress-ng --switch nproc`（管道乒乓），或 `perf bench sched pipe` | cs/s 达数十万，pidstat -w 自愿切换高 | /proc/stat ctxt 增速 > 10 万/s |
| wakeup-storm | `stress-ng --hrtimers 2×nproc`（大量高精度定时器到期唤醒） | 中断和唤醒风暴，调度开销和 %sys 上升 | 中断速率 > 2 万/s（hrtimer 在硬中断里到期，HRTIMER 软中断计数不涨） |
| fork-storm | `stress-ng --exec nproc`（fork+exec 风暴；exec 压力源拒绝以 root 运行，用 setpriv 降为 nobody） | %sys 高，execsnoop 刷屏，进程数抖动 | /proc/stat processes 增速 > 1000/s |
| false-sharing | `lab-falseshare`：多线程写同一 cache line 的不同计数器（现成工具没有“同一程序、只差填充”的对照） | CPU 100% 但吞吐远低于预期，IPC 低，perf c2c 显示 HITM | 同时跑 --pad 对照，吞吐差 > 3 倍 |
| lock-contention | `lab-lockconvoy -t 16`：持锁时睡眠（stress-ng --mutex 不会持锁睡眠，现象是 CPU 高而不是锁车队） | CPU 低但吞吐低、延迟高，线程阻塞在 futex | lockconvoy 自报锁等待 p99 > 10ms |

### 内存（7）

| 场景 | 注入方式 | 预期现象 / 应得出的根因 | verify 依据 |
| --- | --- | --- | --- |
| memory-pressure ★ | `stress-ng --vm` 占住 MemAvailable 的 85%（按字节数传入），再加一个 fio 缓冲读 1G 文件 | kswapd 忙、page cache 不断被回收，读请求反复回盘 | 3 秒内 pgscan > 1 万 |
| memcg-reclaim | cgroup `memory.high=150M`，内放 `stress-ng --vm 1 --vm-bytes 400M --vm-keep` | 主机内存充足，但进程频繁被回收和节流 | memory.events high 增长 |
| memory-leak | `lab-memleak --rate 20M`：按速率 malloc 不 free（stress-ng 会释放内存，做不出缓慢增长） | RSS 线性增长，memleak 指向固定分配栈 | 进程 RSS 10 秒内增长 > 100M |
| page-cache-thrash | cgroup `memory.max=128M`，内放 `fio --ioengine=mmap --rw=randread --size=512M` | major fault 高、读延迟高，cache 反复被逐出 | cgroup memory.stat pgmajfault 增长（MGLRU 下 workingset_refault_file 可能一直为 0） |
| thp-compaction | `defrag=always`，fio 写约 55% 内存大小的文件并反复读，让 page cache 占满；`lab-thpalloc` 反复以 MADV_HUGEPAGE 申请内存（stress-ng 0.13 的 `--vm-madvise hugepage` 实测拿不到大页） | 缺页延迟 p99 升高约 5 倍，compact_stall 增长 | 3 秒内 compact_stall > 100 |
| dentry-bloat | 每个 CPU 一个 bash 循环 `[ -e 不存在的文件 ]`（内建命令，不 fork；stress-ng --dentry 会自己清理，留不下负 dentry） | 无进程占内存但 used 上涨，slab dentry 暴涨 | dentry-state 中负 dentry > 100 万 |
| membw-noisy-neighbor | `stress-ng --stream` 占满其余 CPU 的内存带宽，`lab-latprobe -m 64M`（内存型工作）绑在剩下的 CPU 上作受害者 | 受害者 work 时间变长（不是 wake 变长），LLC miss 高 | latprobe work p50 / 单独运行时 > 1.3 |

### 磁盘与文件系统（5）

| 场景 | 注入方式 | 预期现象 / 应得出的根因 | verify 依据 |
| --- | --- | --- | --- |
| io-latency ★ | fio 4k 随机写 direct iodepth 64 × 4 | iostat await / aqu-sz 高，biolatency 长尾 | 磁盘 %util > 80（libaio 的等待不计入 PSI io） |
| fsync-storm | `fio --rw=randwrite --bs=4k --fdatasync=1 --numjobs=16` | 写延迟高、日志提交频繁，吞吐低但 IOPS 高 | 整盘 flush 请求 > 100/s（/proc/diskstats） |
| dirty-writeback-stall | `vm.dirty_bytes=8M`，dd 大量缓冲写；单 job fio fdatasync 作受害者 | 写进程阻塞在 balance_dirty_pages，受害者 fsync 毛刺 | 3 秒内 writeback:balance_dirty_pages 跟踪点 > 100 次（快盘上每次暂停很短，抽样栈很难抓到） |
| cgroup-io-throttle | cgroup `io.max wbps=1M`，内放 dd 顺序写 | 进程写很慢，但磁盘本身空闲 | io.stat 写速率被钳在 ~1MB/s（需真实块设备，Docker overlay 下跳过） |
| fd-leak | `ulimit -n 1024`，`lab-fdleak` 只开不关（stress-ng --open 会循环关闭，不是泄漏） | 应用报 EMFILE / Too many open files | /proc/<pid>/fd 数量达上限 |

### 网络（9，全部在 lo）

| 场景 | 注入方式 | 预期现象 / 应得出的根因 | verify 依据 |
| --- | --- | --- | --- |
| net-loss ★ | netem loss 5% delay 20ms + `netperf -t TCP_RR` 流量 | 重传增多，延迟双峰（200ms RTO） | /proc/net/snmp RetransSegs 增长 |
| net-delay-jitter | netem delay 50ms 30ms | 平均和尾延迟都升高，无丢包 | ping 平均 RTT > 50ms |
| listen-overflow | `lab-sockdemo server --backlog 4 --accept-delay-ms 100` + 并发短连接客户端（现成 server 不能调 backlog 和 accept 速度） | 建连 1s/3s 超时，ListenOverflows 增长 | netstat TcpExt ListenOverflows 增长 |
| close-wait-leak | `lab-sockdemo server --no-close`：收到 FIN 后不 close | CLOSE_WAIT 连接堆积，最终 fd 耗尽 | ss 中 CLOSE-WAIT > 500 |
| ephemeral-port-exhaustion | `ip_local_port_range` 收窄到 200 个端口、`tcp_tw_reuse=0`（默认 2 会在 lo 上复用 TIME_WAIT 端口），`lab-sockdemo client` 短连接 | connect 报 EADDRNOTAVAIL，TIME_WAIT 堆积 | TIME-WAIT 数 > 150 |
| conntrack-full | `nf_conntrack_max=256` + iptables 只跟踪 lo（其他流量 NOTRACK，表满时不影响 SSH），`lab-sockdemo client` 短连接 | 新连接 SYN 被丢，dmesg “table full” | conntrack 计数达上限 / drop 增长 |
| tcp-small-buffers | `tcp_rmem` max 设为 16K + netem delay 20ms，`iperf3` 测吞吐 | 吞吐被 BDP 卡住（≈ 16K/40ms），CPU 和网卡都闲 | lo 流量在 20 KB/s 到 2 MB/s 之间 |
| udp-rcvbuf-overflow | `iperf3 -u -b 2G -w 4K`：接收缓冲 4K，发送端猛发 | 静默丢包，应用不报错 | /proc/net/snmp Udp RcvbufErrors 增长 |
| softirq-hotspot | lo `rps_cpus=1` + 多路 `iperf3 -u` 小包高 pps | NET_RX softirq 集中在 CPU0，其他核不忙 | /proc/softirqs CPU0 NET_RX 占比 > 80% |

### 基线（1）

| 场景 | 注入方式 | 预期现象 / 应得出的根因 | verify 依据 |
| --- | --- | --- | --- |
| healthy | 不注入，仅空跑 | 应判定无显著问题，用于检查误报 | 无 |

所有场景的 `verify()` 都基于“采样窗口内的增量”，不看开机以来的累计值，以免上一个场景的残留造成误判（perfdiag 首轮评测失败的主因）。

## 量化实验清单

6 个实验对应 PT2 构想中列出的主题，每个实验回答一个问题，用对照组给出数字，可直接写成一篇博客。

| 实验 | 要回答的问题 | 方法（对照组） | 主要指标 | 环境要求 |
| --- | --- | --- | --- | --- |
| false-sharing | 两个线程写相邻变量会慢多少？ | lab-falseshare：计数器挤在同一 cache line vs 每个 64B 对齐（另测 128B，覆盖相邻行预取）；线程数 1–N；perf c2c 佐证 | ops/s、加速比、perf c2c HITM | 任意多核 |
| syscall-vdso | 一次系统调用的真实开销是多少，vDSO 省了多少？ | exp-syscall（perf bench syscall basic 作参考）：空循环、`clock_gettime` vDSO、同函数走 `syscall()`、`getppid`、1 字节 `read(/dev/zero)`；可选切换 clocksource（tsc / hpet） | ns/op | 任意；clocksource 对比仅 x86 |
| thp | THP 对随机访问和缺页各有什么影响？ | exp-ptrchase：同一 buffer 用 `MADV_HUGEPAGE` vs `MADV_NOHUGEPAGE`；指针追逐随机访问 + 首次触碰耗时 | ns/访问、首次触碰 GB/s、dTLB miss、AnonHugePages | THP 为 madvise 或 always |
| numa | 跨 NUMA 访问比本地慢多少？ | exp-ptrchase + `stress-ng --stream`，用 `numactl --cpunodebind=0` + `--membind=0/1` 的指针追逐（延迟）与顺序拷贝（带宽） | ns/访问、GB/s、远/近比 | ≥ 2 个 NUMA 节点，否则跳过 |
| pagecache-reclaim | page cache 被填满后，新分配内存的延迟会恶化多少？ | memcg `memory.max=512M` 内用 exp-alloclat 反复分配并触碰 64M；对照组无文件读，实验组后台用 fio 顺序读大文件填满 cache | 每次分配耗时 p50 / p99 / max、pgscan_direct | cgroup v2 |
| cpufreq-tail | CPU 频率策略对尾延迟有多大影响？ | lab-latprobe 在 governor（cpupower 切换）=performance vs powersave/schedutil 下运行；可选关闭 C-state 深度 | work_us 与 total_us 的 p50 / p99 | 可写的 cpufreq，虚拟机通常没有，否则跳过 |

实验结果的格式约定：

- 每次运行写一个 CSV 到 `experiments/<name>/results/<主机名>-<日期>.csv`，并在终端打印 Markdown 表格。
- 同一组参数重复 5 次，报告中位数和最小值、最大值，避免单次噪声。
- CSV 头部记录环境：内核版本、CPU 型号、核数、是否虚拟化、THP / governor 设置。
- README 中的结论必须注明测量环境；在 Docker Desktop（linuxkit 内核、Apple 芯片）上测到的数字单独标注，不与物理机混写。

## 工具选型

原则：能用现成工具就用现成工具，没有的才用 C 手写小 demo，bash 作为统一入口。现成工具的好处是结果可信、读者能照着复现、不用维护；手写 demo 只用在现成工具“做不出这个现象”或“做不出对照组”的地方。

### 现成工具

| 工具 | 用途 | 用于场景 / 实验 |
| --- | --- | --- |
| stress-ng | CPU、调度、内存类负载：`--cpu` `--get` `--switch` `--hrtimers` `--exec` `--vm` `--stream`。注意：`--vm-bytes N%` 是按空闲内存而不是可用内存算的 | 大部分 CPU 与内存场景、membw-noisy-neighbor |
| fio | 磁盘负载与 IO 延迟分位数：direct 随机写、fdatasync、mmap 随机读 | io-latency、fsync-storm、dirty-writeback-stall、page-cache-thrash |
| dd | 最简单的顺序缓冲写 / 直接写 |
| bash 内建 `[ -e ]` | 每次一个 stat()、不 fork，用来制造海量负 dentry | dirty-writeback-stall、cgroup-io-throttle |
| tc netem | 丢包、延迟、抖动 | net-loss、net-delay-jitter、tcp-small-buffers |
| iptables + conntrack | 连接跟踪表打满 | conntrack-full |
| netperf | TCP_RR 请求响应延迟（受害者） | net-loss、net-delay-jitter |
| iperf3 | TCP 吞吐、UDP 高 pps | tcp-small-buffers、udp-rcvbuf-overflow、softirq-hotspot |
| cyclictest（rt-tests） | 调度唤醒延迟受害者，输出 avg / max 与直方图 | CPU 类场景 |
| perf bench | `sched pipe`、`syscall basic`、`mem memcpy` 作为对照参考 | context-switch-storm、syscall-vdso |
| numactl / cpupower | 绑 NUMA 节点、切换 governor | numa、cpufreq-tail |
| cgroup v2（直接写 /sys/fs/cgroup） | cpu.max、memory.high / max、io.max | cgroup-throttle、memcg-reclaim、page-cache-thrash、cgroup-io-throttle |

观察与诊断工具（sysstat、perf、bpftrace、bcc）不属于注入，只在 `#@ observe` 中给出建议命令。

### 手写 C demo（只在现成工具做不到时）

所有 demo 共用 `workloads/common.h`（计时、采样分位数、大小解析、CPU 工作量校准），单文件、`cc -O2 -pthread` 编译为 `bin/lab-<name>`，进程名以 `lab-` 开头，方便 `pgrep -f`。

| demo | 职责 | 为什么现成工具不行 | 用于 |
| --- | --- | --- | --- |
| lab-latprobe | 定时唤醒后做固定量 CPU 工作，每秒输出 wake / work / total 的 p50、p99、max | cyclictest 只测唤醒延迟，测不到“同样工作量耗时变长”（抢占、降频、cache miss） | membw-noisy-neighbor、cpufreq-tail |
| lab-falseshare | 多线程各写一个计数器，`--pad` 切换是否独占 cache line | 需要“同一程序、只差内存布局”的对照组 | false-sharing 场景与实验 |
| lab-lockconvoy | 多线程争一把 mutex，持锁时睡眠，统计等锁时间 | stress-ng --mutex 不会持锁睡眠，现象是 CPU 高而不是锁车队 | lock-contention |
| lab-memleak | 按速率 malloc 并触碰、从不 free | stress-ng 的内存负载会释放，做不出 RSS 缓慢线性增长 | memory-leak |
| lab-fdleak | 按速率打开文件不关闭，到上限后持续报告 EMFILE | stress-ng --open 到上限后会全部关闭再循环，不是泄漏 | fd-leak |
| lab-sockdemo | TCP server（可调 backlog、accept 延迟、不 close）+ client（crr 短连接，按 errno 统计错误） | 现成 server 不能调 backlog 和 accept 速度；netperf 遇到 connect 错误会直接退出 | listen-overflow、close-wait-leak、ephemeral-port-exhaustion |
| lab-thpalloc | 反复以 MADV_HUGEPAGE 映射并触碰内存，统计每次 2 MiB 缺页的耗时 | stress-ng 0.13 的 `--vm-madvise hugepage` 实测拿不到大页 | thp-compaction |
| exp-syscall | vDSO 与真正陷入内核的 `clock_gettime` 等调用的 ns/op 对比 | perf bench syscall 只测 getppid，不能对比 vDSO | syscall-vdso |
| exp-ptrchase | 随机指针追逐，可 madvise hugepage，配合 numactl 绑节点 | lmbench lat_mem_rd 打包不普遍、不支持 madvise；Intel MLC 只支持 x86 | thp、numa |
| exp-alloclat | 反复分配并触碰 64M，记录每次耗时分位数 | 没有现成工具测“单次分配 + 缺页”延迟 | pagecache-reclaim |

用 C 而非 C++：demo 都很小，C 编译依赖最少；需要时可以改用 C++。

## 安全与环境

场景只应在一次性的 Linux 虚拟机或特权容器中运行：它们会改 sysctl、tc、cgroup，并制造真实负载，`lab run` 在非 Linux 或非 root 时直接拒绝。

### 状态保存与恢复

- `set_sysctl` / `set_file` 第一次修改某个值时，把原值存到 `/var/tmp/linux-perf-lab/orig.<key>`；`teardown()` 从这里还原并删除记录。状态放在磁盘上，因为 setup 与 teardown 在不同进程中执行（perfdiag 也是如此）。
- cgroup 统一建在 `/sys/fs/cgroup/lab-<场景>`，teardown 先写 `cgroup.kill`（老内核逐个 kill），再 rmdir。
- tc 只加在 lo 的 root qdisc 上，teardown 删除；运行前若 lo 已有非默认 qdisc 则拒绝，避免覆盖别人的配置。
- `lab run` 自己用 trap 处理 EXIT / INT / TERM，确保任何退出路径都执行 teardown；`lab stop` 可在另一个终端兜底。
- 资源上限：memhog 默认不超过 MemTotal 的 90%，dentry 默认不超过 500 万个名字，磁盘场景的文件默认 1G，均可用参数调整。

### 运行环境

| 环境 | 可用场景 | 限制 |
| --- | --- | --- |
| VirtualBox / KVM / 云主机虚拟机（推荐） | 全部 | cpufreq-tail 与 numa 通常因无 cpufreq、单节点而跳过 |
| 物理机 | 全部 | 只在可随时重建的测试机上用 |
| Docker Desktop（Mac） | CPU、内存、网络大部分 | 需 `--privileged --pid=host --cgroupns=host`；overlay 文件系统下 cgroup-io-throttle 跳过，io-latency 测的是虚拟磁盘；无 bcc（缺内核头），bpftrace 可用 |

`lab check` 在运行前列出：内核版本、cgroup v2 是否挂载、PSI 是否开启、`sch_netem` 与 `nf_conntrack` 模块能否加载、THP 模式、NUMA 节点数、cpufreq 是否可写，以及哪些场景因此会被跳过。

### 与 perfdiag 一起使用

```bash
export LAB_ROOT=$HOME/linux-performance-lab
sudo -E perfdiag eval -scenarios $LAB_ROOT/scenarios -yes -o eval-lab
```

perfdiag 以 `bash -c 'source <临时文件>; setup'` 执行场景，脚本无法定位自身目录，所以公共库靠 `LAB_ROOT` 环境变量找到，必须用 `sudo -E` 传入。

## 里程碑与待决问题

工作分四个阶段推进。截至 2026-12-09：第 1、2 阶段完成，第 3 阶段进行中。

- **第 1、2 阶段**：`lab` 命令、`lib/scenario.sh`、10 个 C demo、31 个场景全部写完，并在测试虚拟机（Ubuntu 22.04、6.8 内核、arm64、4 核、3.8 GB）上用 `lab verify` 逐个验证。`lab` 在每次 teardown 后检查残留，有残留就判为失败。
- **第 3 阶段**：6 个实验写完；false-sharing、syscall-vdso、thp、pagecache-reclaim 已在虚拟机上测出数据，结果写进各自的 README，CSV 在 results/。numa 和 cpufreq-tail 在虚拟机上跳过（单 NUMA 节点、没有可写的 cpufreq），需要物理机。
- **门槛调整**：第 1 阶段原定“Docker 中 verify 全过”，实际改在虚拟机上验证，Docker 尚未测试。

```
[1 骨架与迁移]  ──▶  [2 场景扩展]  ──▶  [3 量化实验]  ──▶  [4 评测与内容]
 lab CLI 与公共库     补齐其余 24 个场景   6 个实验与 run.sh    perfdiag eval 全量
 lab setup 装依赖     其余 C demo          VM 与 Docker 各测一组 对比各场景通过率
 迁移 inject.sh 场景  lab check 环境检查   结果写入 README      系列博客
       ◇                    ◇                    ◇                    ◇
 Docker 中 verify 全过  VM 上 verify ≥ 90%  每个实验有结论和数字   首篇博客发布
```

每个阶段以 `lab verify` 或实验数据作为门槛（◇），未过门槛不进入下一阶段。

### 待决问题

- [ ] 仓库与博客的语言：目前 README 和场景文本用英文（与 perfdiag 一致，场景头部也要给 perfdiag 的判分模型读），DESIGN.md 用中文。博客用什么语言？
- [ ] 与 perfdiag 的关系：perfdiag 内置的 17 个场景是否改为引用本实验室，避免两处维护？
- [ ] thp-compaction 难以稳定复现，是保留为“尽力而为”场景，还是只放在 thp 实验中？
- [ ] 是否需要 `lab run --record`：运行期间自动采集 mpstat / vmstat / iostat / sar 时间序列，作为博客图表素材？
- [ ] 目标测试环境：是否有可用的多 NUMA 节点或可调 cpufreq 的机器？没有则 numa 与 cpufreq-tail 两个实验只能写方法、暂缺数据。
