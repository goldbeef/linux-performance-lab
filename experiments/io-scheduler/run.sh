# question: What does the block I/O scheduler (none, mq-deadline, bfq, kyber) change for throughput and for latency under contention?
# Each scheduler the disk under DIR offers (bfq and kyber are loaded with
# modprobe if needed) runs three fio tests, all O_DIRECT with libaio:
#   alone        4k random reads, queue depth 32: the scheduler's overhead
#   vs seq read  a latency probe (4k random reads, queue depth 1) next to a
#                bulk reader (1M sequential reads, queue depth 16)
#   vs seq write the same probe next to a bulk writer (1M sequential writes,
#                queue depth 16)
# The original scheduler is restored at the end, and modules this run loaded
# are unloaded. SIZE (default 1G) per test file, RUNTIME (default 5) seconds
# per test after 1 s of ramp-up.
. "${LAB_ROOT:?}/lib/exp.sh"
. "$LAB_ROOT/lib/scenario.sh"
command -v fio >/dev/null || exp_die "needs fio"
command -v python3 >/dev/null || exp_die "needs python3 (to read fio's JSON)"
[ "$(id -u)" = 0 ] || exp_die "needs root (switches the disk's scheduler)"
DIR=${DIR:-$LAB_TMP/exp-iosched}
SIZE=${SIZE:-1G}
RUNTIME=${RUNTIME:-5}
mkdir -p "$DIR" || exp_die "cannot create $DIR"
FB=$DIR/bulk.dat FP=$DIR/probe.dat OUT=$DIR/fio.json

# The disk under DIR: from a partition to its disk; from a device-mapper
# device (LVM, dm-crypt) to the first disk under it.
src=$(findmnt -no SOURCE -T "$DIR")
dev=$(basename "$(readlink -f "$src")")
for _ in 1 2 3 4; do
  [ -e "/sys/block/$dev" ] && [ ! -d "/sys/block/$dev/dm" ] && break
  if [ -d "/sys/block/$dev/dm" ]; then dev=$(ls "/sys/block/$dev/slaves" | head -1); continue; fi
  dev=$(basename "$(dirname "$(readlink -f "/sys/class/block/$dev")")")
done
SCHED=/sys/block/$dev/queue/scheduler
[ -w "$SCHED" ] || exp_skip "no I/O scheduler file for $dev (under $src)"
ORIG=$(grep -o '\[[^]]*\]' "$SCHED" | tr -d '[]')
loaded=()
for m in bfq kyber-iosched; do
  n=${m%-iosched}
  grep -qw "$n" "$SCHED" && continue
  modprobe "$m" 2>/dev/null && grep -qw "$n" "$SCHED" && loaded+=("$m")
done
cleanup() {
  echo "$ORIG" > "$SCHED" 2>/dev/null
  for m in "${loaded[@]}"; do modprobe -r "$m" 2>/dev/null; done
  rm -f "$FB" "$FP" "$OUT"; rmdir "$DIR" 2>/dev/null || true
}
trap cleanup EXIT
read -ra scheds <<< "$(tr -d '[]' < "$SCHED")"
[ "${#scheds[@]}" -ge 2 ] || exp_skip "$dev offers only one scheduler: ${scheds[*]}"

need=$(( $(numfmt --from=iec "$SIZE") * 25 / 10 ))
avail=$(df --output=avail -B1 "$DIR" | tail -1)
[ "$avail" -gt "$need" ] || exp_die "$DIR has $(numfmt --to=iec "$avail") free, needs $(numfmt --to=iec "$need")"

model=$(lsblk -dno MODEL "/dev/$dev" 2>/dev/null | xargs)
exp_init io-scheduler "test,scheduler,key,key_median,key_min,key_max,probe_iops,probe_p50_us,probe_p99_us,bulk_mb_s"
sed -i "1a # disk: $dev ${model:-?} (rotational=$(cat /sys/block/$dev/queue/rotational), nr_requests=$(cat /sys/block/$dev/queue/nr_requests), original scheduler $ORIG); file $SIZE; runtime ${RUNTIME}s; fio $(fio --version)" "$RESULTS"
echo "  disk: $dev ${model:-?}, schedulers: ${scheds[*]} (original: $ORIG${loaded[*]:+; loaded for this run: ${loaded[*]}})"

echo "  writing the test files ..."
for f in "$FB" "$FP"; do
  fio --name=prefill --filename="$f" --size="$SIZE" --rw=write --bs=1M --direct=1 --end_fsync=1 >/dev/null ||
    exp_die "fio could not write $f"
done

common=(--direct=1 --ioengine=libaio --time_based --runtime="$RUNTIME" --ramp_time=1 --norandommap --randrepeat=0
  --output-format=json --output="$OUT")
probe=(--name=probe --filename="$FP" --size="$SIZE" --rw=randread --bs=4k)
# run TEST: one fio run; prints "probe_iops=… probe_p50_us=… probe_p99_us=… bulk_mb_s=…".
run() {
  case $1 in
    alone) fio "${common[@]}" "${probe[@]}" --iodepth=32 ;;
    "vs seq read") fio "${common[@]}" --name=bulk --filename="$FB" --size="$SIZE" --rw=read --bs=1M --iodepth=16 \
      "${probe[@]}" --iodepth=1 ;;
    "vs seq write") fio "${common[@]}" --name=bulk --filename="$FB" --size="$SIZE" --rw=write --bs=1M --iodepth=16 \
      "${probe[@]}" --iodepth=1 ;;
  esac >/dev/null || exp_die "fio failed: $1"
  python3 -I -c '
import json, sys
jobs = {j["jobname"]: j for j in json.load(open(sys.argv[1]))["jobs"]}
p = jobs["probe"]["read"]
pct = p["clat_ns"].get("percentile", {})
bulk = "-"
if "bulk" in jobs:
    b = jobs["bulk"]
    bulk = "%.1f" % ((b["read"]["bw_bytes"] + b["write"]["bw_bytes"]) / 1e6)
print("probe_iops=%.0f probe_p50_us=%.0f probe_p99_us=%.0f bulk_mb_s=%s" % (
    p["iops"], pct.get("50.000000", 0) / 1e3, pct.get("99.000000", 0) / 1e3, bulk))' "$OUT"
}

for test in alone "vs seq read" "vs seq write"; do
  key=probe_p99_us; [ "$test" = alone ] && key=probe_iops
  for s in "${scheds[@]}"; do
    echo "$s" > "$SCHED" || exp_die "cannot select scheduler $s"
    lines=()
    for i in $(seq "$REPEAT"); do lines+=("$(run "$test")"); done
    m=$(stats $(for l in "${lines[@]}"; do kv $key <<< "$l"; done))
    med=$(for l in "${lines[@]}"; do printf '%s\t%s\n' "$(kv $key <<< "$l")" "$l"; done | sort -g |
      sed -n "$(( (${#lines[@]} + 1) / 2 ))p" | cut -f2-)
    c=(); for f in probe_iops probe_p50_us probe_p99_us bulk_mb_s; do c+=("$(kv $f <<< "$med")"); done
    echo "  $test $s -> $key $m; probe ${c[0]} IOPS, p50 ${c[1]} us, p99 ${c[2]} us; bulk ${c[3]} MB/s" >&2
    row "$test,$s,$key,$m,$(IFS=,; echo "${c[*]}")"
  done
done
exp_table
