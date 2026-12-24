#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
source "$project/Scripts/orca-source.env"
destination="${1:?Usage: archive-source.sh new-output.tar.gz orca-checkout swiftpm-checkouts transfer-source-dir}"
orca="$(cd "${2:?Orca checkout required}" && pwd)"
swiftpm="$(cd "${3:?SwiftPM checkouts directory required}" && pwd)"
transfer="$(cd "${4:?Transfer source directory required}" && pwd)"
[[ ! -e "$destination" ]]
[[ "$(git -C "$orca" rev-parse HEAD)" == "$ORCA_REVISION" ]]

stage="$(mktemp -d)"
partial="$(mktemp "$destination.XXXXXX")"
trap 'rm -rf "$stage"; rm -f "$partial"' EXIT
root="$stage/MadakeSlicer-source"
mkdir -p "$root/MadakeSlicer" "$root/OrcaMobile" "$root/Dependencies/SwiftPM" "$root/Dependencies/Transfer"
for item in App PrintLAN.xcodeproj Scripts docs LICENSE README.md .gitignore; do
    rsync -a --exclude=xcuserdata --exclude=.DS_Store "$project/$item" "$root/MadakeSlicer/"
done
if [[ -d "$project/.github/workflows" ]]; then
    mkdir -p "$root/MadakeSlicer/.github"
    rsync -a "$project/.github/workflows" "$root/MadakeSlicer/.github/"
fi

# Use the locked upstream tree, then apply only the patches shipped in this archive.
git -C "$orca" archive "$ORCA_REVISION" -- . \
    ':(exclude)resources/hms' \
    ':(exclude,glob)resources/profiles/BBL/**/*.png' \
    ':(exclude,glob)resources/profiles/BBL/**/*.stl' \
    ':(exclude,glob)resources/profiles/BBL/**/*.svg' | tar -xf - -C "$root/OrcaMobile"
python3 "$project/Scripts/stage-orca-notice-actions.py" \
    "$orca/resources/hms" "$root/OrcaMobile/resources/madake_notice_actions.json"
printf '%s\n' "$ORCA_REVISION" > "$root/OrcaMobile/.madake-orca-revision"
for patch in "$project"/Scripts/orca-*.patch; do
    (cd "$root/OrcaMobile" && git apply "$patch")
done
if [[ -d "$orca/deps/DL_CACHE" ]]; then
    rsync -a --exclude OpenSSL "$orca/deps/DL_CACHE/" "$root/OrcaMobile/deps/DL_CACHE/"
fi

python3 - "$root" "$swiftpm" <<'PYTHON'
import json
from pathlib import Path
import subprocess
import sys

root, checkouts = map(Path, sys.argv[1:])
pins = root / 'MadakeSlicer/PrintLAN.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
local_directories = {entry.name.lower(): entry for entry in checkouts.iterdir() if entry.is_dir()}
for pin in json.loads(pins.read_text())['pins']:
    folder = local_directories[pin['identity']]
    revision = pin['state']['revision']
    with (root / 'Dependencies/SwiftPM' / (folder.name + '.tar.gz')).open('wb') as archive:
        subprocess.run(['git', '-C', folder, 'archive', '--format=tar.gz', '--prefix=' + folder.name + '/', revision],
                       stdout=archive, check=True)
PYTHON

cp "$transfer/curl-8.24.0.tar.xz" "$transfer/mbedtls-3.6.6.tar.bz2" "$root/Dependencies/Transfer/"
COPYFILE_DISABLE=1 tar -cf - -C "$stage" MadakeSlicer-source | gzip -1 > "$partial"
mv -n "$partial" "$destination"
