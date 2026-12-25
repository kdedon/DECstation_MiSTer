#!/bin/sh
# Extract AudioFile's LoFi DSP firmware (main.lod) for tb/lofi's DSP bench.
# It is AudioFile's (DEC CRL, MIT-style licence) and is not kept in git.
#   scripts/get_lofi_lod.sh AF2R2-P25.tar.gz|<extracted tree> [out]
#   (default out build/lofi/main.lod)
set -eu
tgz=${1:?usage: $0 AF2R2-P25.tar.gz|dir [out]}
out=${2:-$(dirname "$0")/../build/lofi/main.lod}
want=f0a2980c090057cd92acce30a7234956
mkdir -p "$(dirname "$out")"
if [ -d "$tgz" ]; then
	cat "$tgz/AF/server/dda/lofi/dsp56k/main.lod" > "$out.tmp"
else
	tar -xzOf "$tgz" AF/server/dda/lofi/dsp56k/main.lod > "$out.tmp"
fi
got=$(md5sum < "$out.tmp" | cut -d' ' -f1)
if [ "$got" != "$want" ]; then
	echo "main.lod md5 $got, expected $want" >&2
	rm -f "$out.tmp"
	exit 1
fi
mv "$out.tmp" "$out"
echo "$out"
