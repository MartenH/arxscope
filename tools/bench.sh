#!/usr/bin/env bash
# bench.sh — time and peak memory of arxscope against other parsers on one synthetic ARXML.
#
#   tools/bench.sh <megabytes> [workdir]
#
# Builds the binaries (V3, no fallback to the old compiler), writes <workdir>/gen_<MB>.arxml
# with cmd/gen_arxml if it is not there, reads it once to warm the page cache, and runs:
#   arxscope stats           parse + path index + resolve every reference
#   baseline_encoding_xml    the same with vlib encoding.xml and a path map,
#                            stopped after $BASELINE_TIMEOUT seconds (600)
#   python ElementTree       parse only
#   lxml (python3.11)        parse only, if installed
# Peak RSS includes arxscope's mapped file pages (clean, evictable page cache).
set -euo pipefail
cd "$(dirname "$0")/.."
mb=${1:?usage: tools/bench.sh <megabytes> [workdir]}
work=${2:-/tmp/arxscope_bench}
mkdir -p "$work" bin
export V_MACOS_V3_NO_FALLBACK=1
v -prod -o bin/arxscope cmd/arxscope
v -prod -o bin/gen_arxml cmd/gen_arxml
v -prod -o bin/baseline_encoding_xml cmd/baseline_encoding_xml
f="$work/gen_${mb}.arxml"
[ -f "$f" ] || ./bin/gen_arxml "$f" "$mb"
cat "$f" > /dev/null
t() { /usr/bin/time -f "  wall %e s   peak RSS %M KB" "$@"; }
echo "== arxscope stats"
t ./bin/arxscope stats "$f" | sed -n '2,6p'
echo "== vlib encoding.xml + path map"
t timeout "${BASELINE_TIMEOUT:-600}" ./bin/baseline_encoding_xml "$f" || echo "  (stopped after ${BASELINE_TIMEOUT:-600} s)"
echo "== python3 xml.etree.ElementTree (parse only)"
t python3 -I -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$f"
if python3.11 -c 'import lxml.etree' 2>/dev/null; then
	echo "== lxml (parse only)"
	t python3.11 -c 'import sys, lxml.etree as E; E.parse(sys.argv[1])' "$f"
fi
