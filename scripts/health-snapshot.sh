#!/usr/bin/env bash
# One-second, read-only answer to "why is my Mac sluggish right now": disk,
# memory pressure, swap, compressed RAM, and the top CPU / memory consumers.
# The instant thermometer: no LLM, no sudo, no writes — safe to run
# reflexively. (The sys-health skill, the full doctor, was removed 2026-11-30.)
# Deployed as `health-snapshot`; the `health` alias points here.
#
# Memory is grouped by APP (RSS summed across same-named processes, with a
# count) because that is the actionable number: a browser splits itself
# across dozens of helpers that individually never crack the per-process top
# five while jointly dominating RAM. CPU stays per-process — a runaway
# process is what that section exists to name.
#
# Thresholds (set by the removed sys-health skill): < 20 GiB free disk, memory
# pressure level > 1 (2 = warning, 4 = critical), swap used > 1 GiB.

set -u

hr() { printf -- '── %s ────────────────────────────────────────────────\n' "$1"; }

uptime | sed 's/^ *//'

hr "disk"
# / and /nix are separate APFS volumes in one container (shared free space);
# never du the Nix store for this — df reads the same number instantly.
df -h / /nix 2>/dev/null
avail_g=$(df -g / 2>/dev/null | awk 'NR==2 {print $4}')
if [ -n "${avail_g:-}" ] && [ "$avail_g" -lt 20 ] 2>/dev/null; then
  printf 'WARN: %s GiB free on / — below the 20 GiB line\n' "$avail_g"
fi

hr "memory"
mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 ))
free_pct=$(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/ {print $2}')
lvl=$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null || echo "?")
case "$lvl" in
  1) lvl_s="normal" ;;
  2) lvl_s="WARNING" ;;
  4) lvl_s="CRITICAL" ;;
  *) lvl_s="unknown($lvl)" ;;
esac
comp_gb=$(vm_stat 2>/dev/null | awk '
  /page size of/            { ps = $8 }
  /Pages occupied by compressor/ { gsub(/\./, "", $NF); printf "%.1f", $NF * ps / 1073741824 }')
printf 'physical %s GiB   free %s   pressure %s   compressed %s GiB\n' \
  "$mem_gb" "${free_pct:-?}" "$lvl_s" "${comp_gb:-?}"
swap=$(sysctl -n vm.swapusage 2>/dev/null || echo "")
printf 'swap     %s\n' "${swap:-unavailable}"
printf '%s' "$swap" | awk -F'used = ' 'NF > 1 {
  v = $2; sub(/ .*/, "", v)
  unit = substr(v, length(v)); n = substr(v, 1, length(v) - 1) + 0
  if (unit == "G") n *= 1024
  if (n > 1024) print "WARN: swap in active use — RAM pressure is real; the grouped list below names the hog"
}'
if [ "$lvl" != "1" ] && [ "$lvl" != "?" ]; then
  echo "WARN: memory pressure is $lvl_s — quitting the top grouped app below helps more than any tool"
fi

# ONE process-table walk feeds both sections below. Two `ps -A` calls cost two
# full walks: measured on the personal Mac 2026-09-20 with ~700 processes, 94 ms median
# (7 runs) before against 72 ms median (9 runs) after. They also sampled the
# machine at two different instants, so the CPU list and the memory list could
# disagree about which processes exist. `-r` only sorts, and the grouping below
# is order-independent, so one sorted snapshot serves both.
procs=$(ps -A -r -o pcpu=,pmem=,rss=,comm= 2>/dev/null)

hr "top cpu (per process)"
printf '%s\n' "$procs" | head -5 | awk '{
  c = $4; for (i = 5; i <= NF; i++) c = c " " $i
  sub(/.*\//, "", c)
  printf " %5.1f%% cpu  %4.1f%% mem  %s\n", $1, $2, c }'

hr "top memory (grouped by app)"
printf '%s\n' "$procs" | awk '{
  c = $4; for (i = 5; i <= NF; i++) c = c " " $i
  sub(/.*\//, "", c)
  m[c] += $3; n[c]++ }
  END { for (k in m) printf "%d\t%d\t%s\n", m[k], n[k], k }' \
| sort -rn | head -5 \
| awk -F'\t' '{ printf " %6.2f GiB  %3d proc  %s\n", $1 / 1048576, $2, $3 }'

printf -- '── end ──────────────────────────────────────────────────────────────\n'
