#!/usr/bin/env bash
# DECstation 5000/1xx board test: load the DECstation5k core on the MiSTer
# with the KN02-BA and HX ROMs, capture the serial console from the MiSTer
# UART (/dev/ttyS1), wait for the self-test and the >> prompt, type console
# commands, and check the transcript against the expected one
# (tests/board/kn02ba_selftest.txt, from the simulation; scripts/console_check.py).
# Optionally a second load with the HX in slot 0 and a screenshot of it.
# PASS/FAIL on the last line; exit status 0 only on PASS.
#
#   scripts/board_test.sh [--rbf FILE] [--speed 0-4] [--mem 0-7] [--kn02 [--k2mem 0-3]]
#                         [--hx-shot] [--timeout SEC] [--out DIR]
#     --speed   CPU speed OSD code (0 Authentic: 33 MHz, 25 on the 5000/200;
#               1 Fast 50, 2 20, 3 25, 4 33 MHz; default 0)
#     --mem     5000/1xx memory OSD code (0 32 MB, 1 48, 2 64, 3 96, 4 128, 5 8,
#               6 16, 7 112 MB; default 0)
#     --kn02    the 5000/200: roms/kn02/boot0.rom as F1 and roms/kn02/boot1.rom
#               as F2 (from mkbootrom.py, with the PMAZ-AA and PMAD-AA),
#               checked against tests/board/kn02aa_selftest.txt
#     --k2mem   5000/200 memory OSD code (0 SDRAM only, 1 128 MB, 2 256, 3 480;
#               default 0)
#     --hx-shot also load with the HX in slot 0 and keep a screenshot
#     --timeout seconds to wait for >> (default 240)
#     --out     where results go (default output_files/board5k_<time>)
#
# Environment:
#   MISTER_SSH   command that runs a command on the MiSTer over ssh
#   MISTER_SCP   scp with the same connection (args as for scp, the remote
#                side written as mister:<path>)
#   MISTER_LOCK  optional lock directory: taken with mkdir <dir>/held and
#                released at the end
#
# The CFGs are restored and the menu core loaded at the end.
set -uo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CORE=DECstation5k

rbf="${repo}/output_files/${CORE}.rbf"; speed=0; mem=0; kn02=0; k2mem=0; hx_shot=0; to=240; out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --rbf) rbf=$2; shift ;;
    --speed) speed=$2; shift ;;
    --kn02) kn02=1 ;;
    --k2mem) k2mem=$2; shift ;;
    --mem) mem=$2; shift ;;
    --hx-shot) hx_shot=1 ;;
    --timeout) to=$2; shift ;;
    --out) out=$2; shift ;;
    *) echo "board_test: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
: "${MISTER_SSH:?set MISTER_SSH to the ssh wrapper}"
: "${MISTER_SCP:?set MISTER_SCP to the scp wrapper}"
[ -f "${rbf}" ] || { echo "board_test: no ${rbf}" >&2; exit 2; }
[ -f "${repo}/roms/ds5k133.zip" ] || { echo "board_test: no roms/ds5k133.zip" >&2; exit 2; }
for f in boot0.rom boot1.rom; do
  [ ${kn02} = 0 ] || [ -f "${repo}/roms/kn02/${f}" ] || { echo "board_test: no roms/kn02/${f}" >&2; exit 2; }
done

tag="$(git -C "${repo}" rev-parse --short HEAD)"
out="${out:-${repo}/output_files/board5k_$(date +%H%M%S)}"
mkdir -p "${out}"
loc="$(mktemp -d)"
log() { echo "$*" | tee -a "${out}/run.log"; }
m() { timeout 60 ${MISTER_SSH} "$@"; }
put() { timeout 120 ${MISTER_SCP} "$1" "mister:$2"; }
get() { timeout 120 ${MISTER_SCP} "mister:$1" "$2"; }

# Remote names, all ours, all removed by name at the end
R_RBF="/media/fat/_Test/${CORE}_${tag}.rbf"
R_MGL="/media/fat/_Test/${CORE}_${tag}.mgl"
R_DIR="/media/fat/games/${CORE}"
R_TDIR="${R_DIR}/test"
R_SYS="${R_TDIR}/kn02ba_${tag}.bin"
R_HX="${R_TDIR}/pmagb_${tag}.img"
R_CON="/tmp/${CORE}_${tag}.con"
R_CFGBAK="/tmp/${CORE}_${tag}_cfg"
made_dir=0; made_tdir=0; cap_pid=""; locked=0; cfgs=""

# Main reads <core>.CFG, or <core>_v<n>.CFG with a non-zero "v," in CONF_STR
ver="$(sed -n 's/.*"v,\([0-9]*\);".*/\1/p' "${repo}/${CORE}.sv")"
cfgnames="${CORE}.CFG"; [ "${ver:-0}" != 0 ] && cfgnames="${CORE}_v${ver}.CFG"
# the MGL's F1/F2 loads are remembered: keep the user's picks
picks="${CORE}.f1 ${CORE}.f2"

# md5 of the files in games/DECstation5k that Main mounts or loads at the
# core's start (bootN.vhd, *.nvr, bootN.rom): taken before the load and
# again after MENU; any change is reported loudly
media_md5() {
  timeout 600 ${MISTER_SSH} "cd '${R_DIR}' 2>/dev/null && for f in boot*.vhd *.nvr boot*.rom; do [ -f \"\$f\" ] && md5sum \"\$f\"; done" 2>/dev/null | sort
}
media_before=""
ini_md5() { m "md5sum /media/fat/MiSTer.ini" | cut -d' ' -f1; }
ini_before=""

handback() {
  log "hand-back"
  if [ -n "${cap_pid}" ]; then
    # the capture ends by itself (timeout); stop it early only by its PID
    if m "tr '\\0' ' ' < /proc/${cap_pid}/cmdline | grep -q 'cat /dev/ttyS1'"; then m "kill ${cap_pid}"; fi
  fi
  m "rm -f '${R_RBF}' '${R_MGL}' '${R_SYS}' '${R_HX}' '${R_CON}'"
  [ ${made_tdir} = 1 ] && m "rmdir '${R_TDIR}'"
  [ ${made_dir} = 1 ] && m "rmdir '${R_DIR}'"
  for c in ${cfgnames} ${picks}; do
    if m "test -f '${R_CFGBAK}/${c}'"; then
      m "cp '${R_CFGBAK}/${c}' '/media/fat/config/${c}' && rm -f '${R_CFGBAK}/${c}'"
    else
      m "rm -f '/media/fat/config/${c}'"
    fi
  done
  m "rmdir '${R_CFGBAK}'" 2>/dev/null
  m "echo 'load_core /media/fat/menu.rbf' > /dev/MiSTer_cmd"
  local core="" md5=""
  for _ in $(seq 1 30); do
    core="$(m "cat /tmp/CORENAME" 2>/dev/null)"
    [ "${core}" = MENU ] && break
    sleep 1
  done
  md5="$(ini_md5)"
  log "hand-back: core ${core}, MiSTer.ini md5 ${md5}"
  if [ "${core}" != MENU ] || [ "${md5}" != "${ini_before}" ]; then log "hand-back: CHECK THE BOARD"; fi
  if [ -n "${media_before}" ]; then
    local media_after
    media_after="$(media_md5)"
    echo "${media_after}" > "${out}/media_after.md5"
    if [ "${media_after}" != "${media_before}" ]; then
      log "hand-back: !!!!!!!! FILES IN ${R_DIR} CHANGED !!!!!!!!"
      diff <(echo "${media_before}") <(echo "${media_after}") | tee -a "${out}/run.log"
    else
      log "hand-back: ${R_DIR} files unchanged ($(echo "${media_before}" | wc -l) checked)"
    fi
  fi
  if [ ${locked} = 1 ]; then rm -f "${MISTER_LOCK}/held/owner"; rmdir "${MISTER_LOCK}/held"; fi
  rm -f "${loc}"/*; rmdir "${loc}"
}

if [ -n "${MISTER_LOCK:-}" ]; then
  mkdir "${MISTER_LOCK}/held" 2>/dev/null || { echo "board_test: board lock held" >&2; exit 3; }
  echo "decstation board_test $(date)" > "${MISTER_LOCK}/held/owner"; locked=1
fi
trap handback EXIT

# ------------------------------------------------------------ install
ini_before="$(ini_md5)"
media_before="$(media_md5)"
echo "${media_before}" > "${out}/media_before.md5"
log "media before the load: $(echo "${media_before}" | tr '\n' ' ')"
if [ ${kn02} = 1 ]; then
  cp "${repo}/roms/kn02/boot0.rom" "${loc}/sys.bin"
  cp "${repo}/roms/kn02/boot1.rom" "${loc}/hx.img"
else
  unzip -p "${repo}/roms/ds5k133.zip" ds5000-133_005eb.bin > "${loc}/sys.bin"
  unzip -p "${repo}/roms/ds5k133.zip" pmagb-ba-rom.img > "${loc}/hx.img"
fi
m "test -d '${R_DIR}'" || { m "mkdir '${R_DIR}'" && made_dir=1; }
m "test -d '${R_TDIR}'" || { m "mkdir '${R_TDIR}'" && made_tdir=1; }
# F1/F2 sit on the BIOS page: an MGL reaches them with a Main from November 2026 on
cat > "${loc}/core.mgl" <<EOF
<mistergamedescription>
  <rbf>_Test/${CORE}_${tag}</rbf>
  <file delay="1" type="f" index="2" path="${R_HX}"/>
  <file delay="1" type="f" index="1" path="${R_SYS}"/>
</mistergamedescription>
EOF
put "${rbf}" "${R_RBF}" && put "${loc}/core.mgl" "${R_MGL}" && put "${loc}/sys.bin" "${R_SYS}" &&
  put "${loc}/hx.img" "${R_HX}" || { log "FAIL copying to the MiSTer"; exit 1; }
m "mkdir -p '${R_CFGBAK}'"
for c in ${cfgnames} ${picks}; do
  m "test -f '/media/fat/config/${c}' && cp '/media/fat/config/${c}' '${R_CFGBAK}/${c}'"
done

# status bytes: [3:1] speed, [7:6] model (0 5000/200, 1 5000/1xx), [8] slot 0
# empty, [11:9] memory, [41:40] 5000/200 memory
setcfg() {   # setcfg <slot empty 0/1>
  local b0=$(( (speed << 1) | ((1 - kn02) << 6) )) b1=$(( $1 | (mem << 1) )) b4=0 b5=${k2mem}
  printf "$(printf '\\x%02x\\x%02x\\x00\\x00\\x%02x\\x%02x' ${b0} ${b1} ${b4} ${b5})" > "${loc}/cfg"
  head -c 10 /dev/zero >> "${loc}/cfg"
  for c in ${cfgnames}; do put "${loc}/cfg" "/media/fat/config/${c}"; done
}

# ------------------------------------------------------------ serial run
setcfg 1
# 8N1 in full: raw leaves the size and parity as they were (at rest the
# port is 1200 baud, 7 bits, even parity, two stop bits)
STTY="9600 cs8 -parenb -cstopb raw -echo clocal -crtscts"
m "stty -F /dev/ttyS1 ${STTY}"
log "ttyS1 before the load: $(m "stty -F /dev/ttyS1 -a" | tr '\n' ' ')"
cap_pid="$(m "nohup timeout $((to + 60)) cat /dev/ttyS1 > '${R_CON}' </dev/null 2>&1 & echo \$!")"
log "capture PID ${cap_pid}; loading ${R_MGL}"
t0=$(date +%s)
m "echo 'load_core ${R_MGL}' > /dev/MiSTer_cmd"
sleep 5
running="$(m "cat /tmp/CORENAME")"
log "running core: ${running}"
[ "${running}" = "${CORE}" ] || { log "FAIL the core did not load"; exit 1; }

prompt=0
while [ $(( $(date +%s) - t0 )) -lt "${to}" ]; do
  sleep 5
  if m "grep -q '>>' '${R_CON}'"; then prompt=1; break; fi
done
log "prompt: ${prompt} after $(( $(date +%s) - t0 )) s"
log "ttyS1 after the load: $(m "stty -F /dev/ttyS1 -a" | tr '\n' ' ')"
if [ ${prompt} = 1 ]; then
  # console commands, about 0.1 s per character
  for cmd in "printenv"; do
    for ((i = 0; i < ${#cmd}; i++)); do m "printf '%s' '${cmd:i:1}' > /dev/ttyS1"; sleep 0.1; done
    m "printf '\\r' > /dev/ttyS1"
    sleep 4
  done
fi
get "${R_CON}" "${out}/console.raw"
if [ -n "${cap_pid}" ] && m "tr '\\0' ' ' < /proc/${cap_pid}/cmdline | grep -q 'cat /dev/ttyS1'"; then
  m "kill ${cap_pid}"
fi
cap_pid=""

expect="${repo}/tests/board/kn02ba_selftest.txt"; [ ${kn02} = 1 ] && expect="${repo}/tests/board/kn02aa_selftest.txt"
python3 -I "${repo}/scripts/console_check.py" "${expect}" "${out}/console.raw" \
  > "${out}/check.txt" 2>&1
verdict=$?
cat "${out}/check.txt" | tee -a "${out}/run.log"

# ------------------------------------------------------------ HX screenshot
if [ ${hx_shot} = 1 ]; then
  setcfg 0
  m "test -d /media/fat/screenshots/${CORE}" && shots_dir=1 || shots_dir=0
  before="$(m "ls /media/fat/screenshots/${CORE} 2>/dev/null")"
  m "echo 'load_core ${R_MGL}' > /dev/MiSTer_cmd"
  sleep 75        # ROM load, power-up tests, HX initialisation, language menu
  m "echo screenshot > /dev/MiSTer_cmd"
  sleep 3
  after="$(m "ls /media/fat/screenshots/${CORE} 2>/dev/null")"
  for f in $(comm -13 <(echo "${before}" | sort) <(echo "${after}" | sort)); do
    get "/media/fat/screenshots/${CORE}/${f}" "${out}/${f}" && m "rm -f '/media/fat/screenshots/${CORE}/${f}'"
    log "screenshot ${out}/${f}"
  done
  # Main made the directory for us: remove it again if it is empty
  [ ${shots_dir} = 0 ] && m "rmdir /media/fat/screenshots/${CORE}" 2>/dev/null
fi

if [ ${verdict} = 0 ]; then log "PASS board self-test (${tag}), results in ${out}"; exit 0; fi
log "FAIL board self-test (${tag}), results in ${out}"
exit 1
