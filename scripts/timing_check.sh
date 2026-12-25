#!/usr/bin/env bash
# Fail if any clock has negative slack in DECstation5k.sta.summary, in any
# corner the analysis covered.
#   scripts/timing_check.sh <output_files dir>
set -euo pipefail

dir="${1:?usage: timing_check.sh <output_files dir>}"
sum="${dir}/DECstation5k.sta.summary"
[ -f "${sum}" ] || { echo "timing_check: ${sum} not found" >&2; exit 2; }

awk '
  /^Type[ ]*:/ { t = $0; sub(/^Type[ ]*: */, "", t); next }
  /^Slack[ ]*:/ {
    s = $3 + 0
    if (s < 0) { printf "FAIL %s slack %.3f\n", t, s; bad = 1 }
  }
  END { exit bad }
' "${sum}" || { echo "timing_check: FAILED" >&2; exit 1; }
echo "timing_check: OK"
