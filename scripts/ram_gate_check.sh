#!/usr/bin/env bash
# The block RAMs in the two-clock groups have gated input registers.
#   scripts/ram_gate_check.sh <fit.rpt> <Quartus db directory>
set -euo pipefail
rams="$(grep -E '^; emu:emu.*\|(kmin:u_kmin|lk201:u_kbd)\|.*altsyncram_[a-z0-9]+:auto_generated\|ALTSYNCRAM ' "$1" |
  cut -d';' -f2 | sed 's/ //g' | sort -u)"
[ -n "${rams}" ] || { echo "ram_gate_check: no RAMs found in $1" >&2; exit 1; }
bad=0
for r in ${rams}; do
  m="$(sed -E 's/.*(altsyncram_[a-z0-9]+):auto_generated.*/\1/' <<<"${r}")"
  if [ ! -f "$2/${m}.tdf" ]; then
    echo "no ${m}.tdf: ${r}"; bad=1
  else
    # every block on one clock, with inputs and core gated by clocken0
    f="$2/${m}.tdf"
    blocks="$(grep -c 'CLK0_CORE_CLOCK_ENABLE = ' "${f}" || true)"
    if [ "${blocks}" = 0 ] ||
       [ "$(grep -c 'CLK0_CORE_CLOCK_ENABLE = "ena0"' "${f}" || true)" != "${blocks}" ] ||
       [ "$(grep -c 'CLK0_INPUT_CLOCK_ENABLE = "ena0"' "${f}" || true)" != "${blocks}" ] ||
       grep -qE 'CLK1_[A-Z_]+ = ' "${f}" || ! grep -q '\.ena0 = clocken0;' "${f}"; then
      echo "inputs not gated: ${r}"; bad=1
    fi
  fi
done
[ "${bad}" = 0 ] || { echo "ram_gate_check: FAILED" >&2; exit 1; }
echo "ram_gate_check: OK ($(wc -l <<<"${rams}") RAMs)"
