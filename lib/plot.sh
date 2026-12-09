#!/usr/bin/env bash
# plot.sh RUN_DIR: draw RUN_DIR/metrics.csv (from `lab run -r`) as
# RUN_DIR/metrics.png with gnuplot: seven panels over time, each phase
# (baseline, prepare, fault, teardown, after) on its own background colour.
set -euo pipefail
DIR=${1:?usage: plot.sh RUN_DIR}
CSV=$DIR/metrics.csv
[ -s "$CSV" ] || { echo "no $CSV: record a run with: sudo lab run NAME -r" >&2; exit 1; }
command -v gnuplot >/dev/null || { echo "gnuplot is not installed (apt install gnuplot-nox / dnf install gnuplot)" >&2; exit 1; }

name=$(basename "$DIR" | sed 's/^[0-9]*-[0-9]*-//')
end=$(tail -1 "$CSV" | cut -d, -f2)

# One background rectangle per phase.
rects=$(awk -F, -v end="$end" 'NR > 1 { n++; ph[n] = $1; st[n] = $2 }
  END {
    col["baseline"] = "#eeeeee"; col["prepare"] = "#fff3cd"; col["fault"] = "#f8d7da"
    col["teardown"] = "#d1ecf1"; col["after"] = "#e2f0d9"
    for (i = 1; i <= n; i++) {
      e = (i < n) ? st[i + 1] : end
      c = (ph[i] in col) ? col[ph[i]] : "#ffffff"
      printf "set object %d rect from %s, graph 0 to %s, graph 1 behind fillcolor rgb \"%s\" fillstyle solid 1.0 noborder\n", i, st[i], e, c
    }
  }' "$DIR/phases.csv")
labels=$(awk -F, -v end="$end" 'NR > 1 { n++; ph[n] = $1; st[n] = $2 }
  END { for (i = 1; i <= n; i++) printf "%s%s %d–%ds", (i > 1 ? ", " : ""), ph[i], st[i], (i < n ? st[i + 1] : end) }' "$DIR/phases.csv")

gnuplot <<EOF
set datafile separator ","
set terminal pngcairo size 1400,1850 font "sans,10"
set output "$DIR/metrics.png"
set multiplot layout 7,1 title "$name — $labels\nbackground: grey baseline, yellow prepare, red fault, blue teardown, green after" font "sans,12"
set key outside right top
set grid
# Same margins and x range on every panel, so the phases line up.
set lmargin 12
set rmargin 34
set xrange [0:$end]
set xlabel ""
$rects
set ylabel "CPU %"
set yrange [0:100]
plot "$CSV" using 2:4 every ::1 with lines lw 2 title "usr", \
     "" using 2:5 every ::1 with lines lw 2 title "sys", \
     "" using 2:6 every ::1 with lines lw 2 title "iowait", \
     "" using 2:7 every ::1 with lines lw 2 title "irq+soft", \
     "" using 2:8 every ::1 with lines lw 2 title "steal"
set yrange [*:*]
set ylabel "per second"
set logscale y
plot "$CSV" using 2:(\$11 + 1) every ::1 with lines lw 2 title "ctx switches", \
     "" using 2:(\$12 + 1) every ::1 with lines lw 2 title "interrupts", \
     "" using 2:(\$13 + 1) every ::1 with lines lw 2 title "forks", \
     "" using 2:(\$10 + 1) every ::1 with lines lw 2 title "runnable"
unset logscale y
set ylabel "MB"
plot "$CSV" using 2:14 every ::1 with lines lw 2 title "MemAvailable", \
     "" using 2:15 every ::1 with lines lw 2 title "page cache", \
     "" using 2:17 every ::1 with lines lw 2 title "anon", \
     "" using 2:16 every ::1 with lines lw 2 title "dirty"
set ylabel "pages/s, events/s"
set logscale y
plot "$CSV" using 2:(\$18 + 1) every ::1 with lines lw 2 title "pgscan", \
     "" using 2:(\$19 + 1) every ::1 with lines lw 2 title "major faults", \
     "" using 2:(\$20 + 1) every ::1 with lines lw 2 title "allocstall", \
     "" using 2:(\$21 + 1) every ::1 with lines lw 2 title "compact stall"
unset logscale y
set ylabel "disk"
set y2label "util %"
set y2range [0:100]
set y2tics
plot "$CSV" using 2:24 every ::1 with lines lw 2 title "read KB/s", \
     "" using 2:25 every ::1 with lines lw 2 title "write KB/s", \
     "" using 2:23 every ::1 with lines lw 2 title "writes/s", \
     "" using 2:26 every ::1 axes x1y2 with lines lw 2 dt 2 title "util % (right)"
unset y2tics
unset y2label
set ylabel "network"
set logscale y
plot "$CSV" using 2:(\$27 + \$28 + 1) every ::1 with lines lw 2 title "NIC KB/s", \
     "" using 2:(\$29 + 1) every ::1 with lines lw 2 title "lo KB/s", \
     "" using 2:(\$30 + 1) every ::1 with lines lw 2 title "TCP retrans/s", \
     "" using 2:(\$31 + \$32 + 1) every ::1 with lines lw 2 title "UDP rcvbuf + listen drops/s"
unset logscale y
set xlabel "seconds"
set ylabel "PSI some avg10 %"
set yrange [0:100]
plot "$CSV" using 2:34 every ::1 with lines lw 2 title "cpu", \
     "" using 2:35 every ::1 with lines lw 2 title "memory", \
     "" using 2:36 every ::1 with lines lw 2 title "io"
unset multiplot
EOF
echo "$DIR/metrics.png"
