# question: How do block size, random vs sequential, read vs write, and direct vs buffered I/O change disk performance?
# fio on one file (SIZE, default 1G) in DIR (default $LAB_TMP/exp-fio), one
# job, synchronous I/O (psync, queue depth 1), so direct and buffered I/O are
# compared on equal terms: buffered I/O is synchronous anyway.
#   rw:  randread randwrite read write
#   bs:  BS (default "4k 64k 1M")
#   io:  direct (O_DIRECT, bypasses the page cache) and buffered
# The file is written once first, so reads read real blocks and writes
# overwrite them. fio drops the file's cache before each job (invalidate=1).
# Buffered writes end with fsync (end_fsync=1): the result includes getting
# the data to the disk, not only into the page cache.
# RUNTIME (default 5) seconds per job after 1 s of ramp-up.
. "${LAB_ROOT:?}/lib/exp.sh"
. "$LAB_ROOT/lib/scenario.sh"
command -v fio >/dev/null || exp_die "needs fio"
command -v python3 >/dev/null || exp_die "needs python3 (to read fio's JSON)"
DIR=${DIR:-$LAB_TMP/exp-fio}
SIZE=${SIZE:-1G}
RUNTIME=${RUNTIME:-5}
BS=${BS:-"4k 64k 1M"}
mkdir -p "$DIR" || exp_die "cannot create $DIR"
F=$DIR/fio.dat
OUT=$DIR/fio.json
cleanup() { rm -f "$F" "$OUT"; rmdir "$DIR" 2>/dev/null || true; }
trap cleanup EXIT

need=$(( $(numfmt --from=iec "$SIZE") * 12 / 10 ))
avail=$(df --output=avail -B1 "$DIR" | tail -1)
[ "$avail" -gt "$need" ] || exp_die "$DIR has $(numfmt --to=iec "$avail") free, needs $(numfmt --to=iec "$need")"

# The device under DIR, for the header.
src=$(findmnt -no SOURCE -T "$DIR"); fstype=$(findmnt -no FSTYPE -T "$DIR")
disk=$(lsblk -no PKNAME "$src" 2>/dev/null | head -1); [ -n "$disk" ] || disk=$(basename "$src")
model=$(lsblk -dno MODEL "/dev/$disk" 2>/dev/null | xargs)
rota=$(cat "/sys/block/$disk/queue/rotational" 2>/dev/null)
sched=$(grep -o '\[[^]]*\]' "/sys/block/$disk/queue/scheduler" 2>/dev/null | tr -d '[]')

exp_init disk-fio "rw,bs,io,iops_median,iops_min,iops_max,mb_s,lat_avg_us,lat_p99_us,cpu_usr_pct,cpu_sys_pct"
sed -i "1a # disk: $disk ${model:-?} (rotational=${rota:-?}, scheduler=${sched:-?}), $fstype on $src; file $SIZE; runtime ${RUNTIME}s; fio $(fio --version)" "$RESULTS"
echo "  disk: $disk ${model:-?}, rotational=${rota:-?}, scheduler=${sched:-?}, $fstype on $src"
echo "  file: $F ($SIZE)"

echo "  writing the test file ..."
fio --name=prefill --filename="$F" --size="$SIZE" --rw=write --bs=1M --direct=1 --end_fsync=1 >/dev/null ||
  exp_die "fio could not write $F"

# job RW BS DIRECT: one fio run; prints "iops=… mb_s=… lat_avg_us=… lat_p99_us=… usr=… sys=…".
job() {
  local fsync=0
  [ "$3" = 0 ] && [[ $1 == *write ]] && fsync=1
  fio --name=exp --filename="$F" --size="$SIZE" --rw="$1" --bs="$2" --direct="$3" \
    --ioengine=psync --iodepth=1 --numjobs=1 --time_based --runtime="$RUNTIME" --ramp_time=1 \
    --end_fsync=$fsync --norandommap --randrepeat=0 --output-format=json --output="$OUT" >/dev/null ||
    exp_die "fio failed: $1 bs=$2 direct=$3"
  python3 -I -c '
import json, sys
j = json.load(open(sys.argv[1]))["jobs"][0]
s = j["read"] if j["read"]["io_bytes"] > 0 else j["write"]
pct = s["clat_ns"].get("percentile", {})
print("iops=%.0f mb_s=%.1f lat_avg_us=%.1f lat_p99_us=%.0f usr=%.1f sys=%.1f" % (
    s["iops"], s["bw_bytes"] / 1e6, s["lat_ns"]["mean"] / 1e3,
    pct.get("99.000000", 0) / 1e3, j["usr_cpu"], j["sys_cpu"]))' "$OUT"
}

for rw in randread randwrite read write; do
  for bs in $BS; do
    for d in 1 0; do
      io=direct; [ "$d" = 1 ] || io=buffered
      lines=()
      for i in $(seq "$REPEAT"); do lines+=("$(job "$rw" "$bs" "$d")"); done
      m=$(stats $(for l in "${lines[@]}"; do kv iops <<< "$l"; done))
      med=$(for l in "${lines[@]}"; do printf '%s\t%s\n' "$(kv iops <<< "$l")" "$l"; done | sort -g |
        sed -n "$(( (${#lines[@]} + 1) / 2 ))p" | cut -f2-)
      c=(); for f in mb_s lat_avg_us lat_p99_us usr sys; do c+=("$(kv $f <<< "$med")"); done
      echo "  $rw bs=$bs $io -> IOPS $m, ${c[0]} MB/s, avg ${c[1]} us, p99 ${c[2]} us, sys ${c[4]}%" >&2
      row "$rw,$bs,$io,$m,$(IFS=,; echo "${c[*]}")"
    done
  done
done
exp_table
