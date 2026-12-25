#!/bin/sh
# Replace sys/ with Template_MiSTer's sys/ at a commit (default HEAD), taken
# with git archive, and record the commit in sys/../SYS_VERSION.
#   TEMPLATE_DIR=<repo> TEMPLATE_REF=<rev> scripts/sync_sys.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tpl=${TEMPLATE_DIR:-$here/../Template_MiSTer}
ref=$(git -C "$tpl" rev-parse "${TEMPLATE_REF:-HEAD}")
rm -rf "$here/sys"
git -C "$tpl" archive "$ref" sys | tar -x -C "$here"
echo "Template_MiSTer $ref ($(git -C "$tpl" log -1 --format=%cs "$ref"))" > "$here/SYS_VERSION"
cat "$here/SYS_VERSION"
