#!/bin/bash
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
source="$(cd "${1:?Geef het pad naar de Orca Mobile-broncode}" && pwd)"
source "$scripts/orca-source.env"
if [[ -f "$source/.madake-orca-revision" ]]; then
    revision="$(cat "$source/.madake-orca-revision")"
else
    revision="$(git -C "$source" rev-parse HEAD)"
fi
if [[ "$revision" != "$ORCA_REVISION" ]]; then
    printf 'Expected Orca revision %s, got %s\n' "$ORCA_REVISION" "$revision" >&2
    exit 1
fi
(
    cd "$source"
    for patch in "$scripts"/orca-*.patch; do
        if ! git apply --reverse --check "$patch" 2>/dev/null; then
            git apply "$patch"
        fi
    done
)

cd "$source"
./scripts/build_ios_core.sh -a device -x -j "${ORCA_BUILD_JOBS:-6}"
"$scripts/stage-orca.sh" "$source"
