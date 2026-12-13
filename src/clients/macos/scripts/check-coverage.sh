#!/bin/zsh
# Checks that the tests run enough of the app's logic: the code in Model, Server and Viewer. The screens
# (Views and App) aren't counted; they are checked by using the app. Fails below the minimum.
#
#   scripts/check-coverage.sh <Tests.xcresult> [minimum %, default 80]
#
# The .xcresult comes from: xcodebuild test … -enableCodeCoverage YES -resultBundlePath <Tests.xcresult>
set -euo pipefail
result=${1:?"Usage: scripts/check-coverage.sh <Tests.xcresult> [minimum %]"}
minimum=${2:-80}
xcrun xccov view --report --json --files-for-target HoloRepository.app "$result" | python3 -c '
import json, sys
minimum = float(sys.argv[1])
report = json.load(sys.stdin)
targets = report if isinstance(report, list) else report.get("targets", [])
files = [f for t in targets for f in t.get("files", [])
         if any(f"/HoloRepository/{folder}/" in f["path"] for folder in ("Model", "Server", "Viewer"))]
if not files:
    sys.exit("No coverage was found for the app. Run the tests with -enableCodeCoverage YES.")
for f in sorted(files, key=lambda f: f["lineCoverage"]):
    share, covered, lines = 100 * f["lineCoverage"], f["coveredLines"], f["executableLines"]
    name = f["path"].split("/HoloRepository/")[-1]
    print(f"{share:6.1f}%  {covered:4} of {lines:<4} lines  {name}")
covered = sum(f["coveredLines"] for f in files)
lines = sum(f["executableLines"] for f in files)
total = 100 * covered / lines
print(f"\nThe tests run {total:.1f}% of the app logic ({covered} of {lines} lines). The minimum is {minimum:g}%.")
if total < minimum:
    sys.exit(f"Below {minimum:g}%: add tests for the code that changed.")
' "$minimum"
