#!/usr/bin/env bash
# Full Quartus compile of the core and a summary of area and timing.
#   scripts/build.sh
# DEC_DEBUG=1 builds with the debug overlay (the QSF's DEC_NO_DEBUG left
# out) and also copies the .rbf to DECstation5k_debug.rbf.
# Uses quartus_sh on PATH, else the pinned Quartus Lite 17.0.2 image
# (memory and CPU capped: docker escapes systemd scopes).
# Output: output_files/DECstation5k.rbf and DECstation5k_summary.txt. The QSF
# is restored afterwards (Quartus writes the expanded settings back into it).
# Fails if scripts/timing_check.sh finds negative slack, or if synthesis
# made a dual-clock RAM of our logic (its read-during-write is undefined)
# other than the ones listed below.
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
image="${QUARTUS_IMAGE:-theypsilon/quartus-lite-c5@sha256:f638634df509786bc7507dbcb45673acd6adf32e5278c7b4e64ce67ae8ac2c70}"

quartus() {
  if command -v "$1" >/dev/null 2>&1; then
    (cd "${repo}" && "$@")
  else
    docker run --rm --memory=12g --memory-swap=12g --cpus=4 --user "$(id -u):$(id -g)" \
      --volume "${repo}:/work" --workdir /work \
      "${image}" "/opt/intelFPGA_lite/quartus/bin/$1" "${@:2}"
  fi
}

rev=DECstation5k
out="${repo}/output_files"
sumf="${out}/${rev}_summary.txt"
mkdir -p "${out}"
cp "${repo}/${rev}.qsf" "${out}/${rev}.qsf.orig"
trap 'cp "${out}/${rev}.qsf.orig" "${repo}/${rev}.qsf"' EXIT
if [ "${DEC_DEBUG:-0}" = 1 ]; then
  sed -i '/VERILOG_MACRO "DEC_NO_DEBUG=1"/d' "${repo}/${rev}.qsf"
fi
quartus quartus_sh --flow compile "${rev}" > "${out}/${rev}_flow.log" 2>&1 ||
  { tail -60 "${out}/${rev}_flow.log"; exit 1; }

{
  echo "${rev} $(date -I)"
  grep -E 'Logic utilization|Total registers|Total block memory bits|Total RAM Blocks|Total DSP Blocks|Total PLLs' "${out}/${rev}.fit.summary"
  for t in 'Fmax Summary' 'Setup Summary' 'Hold Summary' 'Recovery Summary' 'Removal Summary'; do
    grep -E -A14 "^; (.* Model )?${t} " "${out}/${rev}.sta.rpt" | grep -E '^; ' | grep -v "^; ${t}" || true
  done
} > "${sumf}"
cat "${sumf}"
[ "${DEC_DEBUG:-0}" != 1 ] || cp "${out}/${rev}.rbf" "${out}/${rev}_debug.rbf"

# The core's dual-clock RAMs, each written on clk and read on clk_pix, and
# why an undefined read-during-write is harmless:
#   hx_scan fifo      the Gray pointers never let a read use a word being written
#   hx_bt459 pal_pix  display only: one wrong pixel as the CPU writes the entry
#   hx_bt459 cur_pix  display only: up to four wrong cursor pixels, likewise
#   kn01_fb cmap      display only: one wrong pixel, likewise
#   kn01_fb spr_a/b   display only: one sprite row, hidden while loading
hx='emu:emu\|dec5k:dec5k\|kmin_core:u_core\|hx_slot:g_hx\.u_hx\|'
fb='emu:emu\|dec5k:dec5k\|kmin_core:u_core\|kn01_fb:u_k1fb\|'
dual_ok="^ *(${hx}hx_scan:u_scan\|altsyncram:fifo_rtl_0"
dual_ok+="|${hx}hx_bt459:u_bt\|altsyncram:(pal|cur)_pix_rtl_0"
dual_ok+="|${fb}altsyncram:(cmap|spr_a|spr_b)_rtl_0)\|"
dual="$(grep -E "^; emu:emu.*; Dual Clocks +;" "${out}/${rev}.fit.rpt" | cut -d';' -f2 | grep -vE "${dual_ok}" || true)"
if [ -n "${dual}" ]; then
  echo "${dual}"
  echo "build: dual-clock RAM inferred in the core" >&2; exit 1
fi

# The registers the QSF keeps from retiming (two-clock multicycle paths)
# must come out of the fit as they were written.
rt="$(grep -E 'Retimed Register|Register Retiming' "${out}/${rev}.fit.rpt" |
  grep -E 'kmin:u_kmin\||r3000_bus_ce:u_bce\||kmin_core:u_core\|ce_(cpu_)?rst_n|kmin_scc:u_scc[01]\||lk201:u_kbd\|' || true)"
if [ -n "${rt}" ]; then
  echo "${rt}" | head -20
  echo "build: a register kept from retiming was retimed" >&2; exit 1
fi

# Block RAMs whose ports have two clocks (DECstation5k.sdc) must gate their
# input registers with the enable: an address caught while it settles can
# corrupt the contents.
"${repo}/scripts/ram_gate_check.sh" "${out}/${rev}.fit.rpt" "${repo}/db"
quartus quartus_sta -t scripts/ram_ports.tcl > "${out}/ram_ports.log" 2>&1 || true
grep '^ram_ports:' "${out}/ram_ports.log" || true
grep -q '^ram_ports: PASSED' "${out}/ram_ports.log" || { echo "build: ram_ports.tcl failed" >&2; exit 1; }

# Where the timing is tight, for reading: the worst three of each kind here,
# all in worst_paths.log.
quartus quartus_sta -t scripts/worst_paths.tcl > "${out}/worst_paths.log" 2>&1 ||
  echo "build: worst_paths.tcl failed" >&2
awk '/^worst_paths: / { if (!/^worst_paths:   /) { n = 0; print } else if (n++ < 3 || /endpoints$/) print }' \
  "${out}/worst_paths.log"

"${repo}/scripts/timing_check.sh" "${out}"
