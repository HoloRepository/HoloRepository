#!/usr/bin/env bash
#
# Copies the viewer shared with the other mobile client from src/clients/shared into the iOS app's Resources,
# so the copy in the app stays identical to the shared original.
#
#   ../shared/viewer/  ->  HoloRepository/Resources/Viewer/
#
# Files in the destination that no longer exist in shared/ are removed.
# Usage: scripts/sync-shared.sh   (from anywhere)

set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
shared_dir="$(cd "$ios_dir/../shared" && pwd)"
resources_dir="$ios_dir/HoloRepository/Resources"

viewer_src="$shared_dir/viewer"
viewer_dst="$resources_dir/Viewer"
if [ -d "$viewer_src" ] && [ -n "$(ls -A "$viewer_src" 2>/dev/null | grep -v '^\.DS_Store$')" ]; then
    mkdir -p "$viewer_dst"
    rsync -a --delete --exclude='.DS_Store' "$viewer_src/" "$viewer_dst/"
    echo "Synced viewer -> ${viewer_dst#"$ios_dir/"}"
else
    echo "error: $viewer_src is empty or missing" >&2
    exit 1
fi
