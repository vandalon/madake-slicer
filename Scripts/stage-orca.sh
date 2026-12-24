#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
source="$(cd "${1:?Geef het pad naar de Orca Mobile-broncode}" && pwd)"
framework="$source/build/ios-xcframework/OrcaCore.xcframework"
device="$framework/ios-arm64"
stage="$project/OrcaBuild"

test -f "$device/libOrcaCore.a"
test -f "$device/Headers/OrcaCore/Session.hpp"
test -f "$source/resources/profiles/BBL.json"
test -d "$source/resources/profiles/BBL"

mkdir -p "$stage/Resources/profiles" "$stage/Resources/info"
ln -sfn "$device" "$stage/iPhone"
cp "$source/resources/profiles/BBL.json" "$stage/Resources/profiles/"
cp "$source/resources/info/nozzle_info.json" "$stage/Resources/info/"
rsync -a --delete-excluded --include='*/' --include='*.json' --exclude='*' \
  "$source/resources/profiles/BBL/" "$stage/Resources/profiles/BBL/"
if [[ -f "$source/resources/madake_notice_actions.json" ]]; then
  cp "$source/resources/madake_notice_actions.json" "$stage/Resources/NoticeActions.json"
else
  python3 "$project/Scripts/stage-orca-notice-actions.py" \
    "$source/resources/hms" "$stage/Resources/NoticeActions.json"
fi

cat > "$stage/Local.xcconfig" <<'CONFIG'
PRINTLAN_ORCA_DEFINES = PRINTLAN_ORCA=1
PRINTLAN_ORCA_HEADERS = "$(SRCROOT)/OrcaBuild/iPhone/Headers"
PRINTLAN_ORCA_LIBRARIES = "$(SRCROOT)/OrcaBuild/iPhone"
PRINTLAN_ORCA_LDFLAGS = -lOrcaCore -lc++ -liconv -lz -llzma -framework ModelIO -framework Metal -framework MetalKit -framework QuartzCore -framework CoreGraphics -framework WebKit
CONFIG
