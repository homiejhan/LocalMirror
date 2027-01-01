#!/bin/sh
# Some Command Line Tools installs define the module "SwiftBridging" twice, which stops every Swift
# compile. This writes an overlay that hides the stale copy from our own builds only.
set -eu
out_dir=$1
stale=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
: > "$out_dir/empty.modulemap"
if [ -f "$stale" ] && [ -f "$(dirname "$stale")/bridging.modulemap" ]; then
    contents="{ \"name\": \"$(basename "$stale")\", \"type\": \"file\", \"external-contents\": \"$out_dir/empty.modulemap\" }"
    roots="{ \"name\": \"$(dirname "$stale")\", \"type\": \"directory\", \"contents\": [ $contents ] }"
else
    roots=""
fi
echo "{ \"version\": 0, \"case-sensitive\": \"false\", \"roots\": [ $roots ] }" > "$out_dir/overlay.yaml"
