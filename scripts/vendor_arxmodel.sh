#!/usr/bin/env bash
# Copy arxmodel's library (the arxmodel/ folder, self-contained: its built-in texts are in its
# source) at a stated commit into arxmodel/ here, and record the commit in arxmodel/VENDORED.
# Then vendor the flatxml commit that arxmodel vendors, so the two are always the pair arxmodel
# was tested with. Nothing copied is edited here: to change it, vendor another commit. Tests are
# left out, since they read arxmodel's own test data.
#
#   scripts/vendor_arxmodel.sh <full commit sha> [arxmodel checkout or URL]
set -euo pipefail
commit=${1:?usage: vendor_arxmodel.sh <commit> [arxmodel checkout or URL]}
src=${2:-https://github.com/MartenH/arxmodel}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$work" init -q
git -C "$work" fetch -q --depth=1 "$src" "$commit"
full=$(git -C "$work" rev-parse FETCH_HEAD)
git -C "$work" checkout -q FETCH_HEAD -- arxmodel flatxml/VENDORED
find "$work/arxmodel" -name '*_test.v' -delete
rm -rf "$root/arxmodel"
cp -R "$work/arxmodel" "$root/arxmodel"
printf 'arxmodel %s\nsource %s\nThe library folder at that commit, without its tests. Do not edit; re-vendor.\n' \
	"$full" "$src" > "$root/arxmodel/VENDORED"
echo "vendored arxmodel ${full}"
flatxml=$(awk '$1 == "flatxml" { print $2 }' "$work/flatxml/VENDORED")
"$root/scripts/vendor_flatxml.sh" "$flatxml"
