#!/bin/bash
set -euo pipefail

app="${1:?Pass the path to the unsigned device .app}"
[[ -f "$app/Info.plist" && -x "$app/Redline" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes:0' "$app/Info.plist")" == location ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes:1' "$app/Info.plist")" == audio ]]
for key in NSLocationWhenInUseUsageDescription NSLocationAlwaysAndWhenInUseUsageDescription NSMotionUsageDescription; do
  /usr/libexec/PlistBuddy -c "Print :$key" "$app/Info.plist" > /dev/null
done
[[ "$(lipo -archs "$app/Redline")" == arm64 ]]
xcrun vtool -show-build "$app/Redline" | awk '$1 == "platform" && $2 == "IOS" { found=1 } END { exit !found }'
[[ ! -e "$app/embedded.mobileprovision" ]]
[[ -x "$app/PlugIns/RedlineNavigationActivity.appex/RedlineNavigationActivity" ]]
[[ "$(lipo -archs "$app/PlugIns/RedlineNavigationActivity.appex/RedlineNavigationActivity")" == arm64 ]]
[[ -e "$app/PrivacyInfo.xcprivacy" ]]
# The Apple Watch app is embedded, built for the watch.
[[ -x "$app/Watch/RedlineWatch.app/RedlineWatch" ]]
xcrun vtool -show-build "$app/Watch/RedlineWatch.app/RedlineWatch" | awk '$1 == "platform" && $2 == "WATCHOS" { found=1 } END { exit !found }'
mkdir -p dist
dist="$(cd dist && pwd)"
staging="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/redline-package.XXXXXX")"
mkdir "$staging/Payload"
ditto "$app" "$staging/Payload/Redline.app"
(
  cd "$staging"
  ditto -c -k --norsrc --keepParent Payload "$dist/Redline.ipa"
)
(
  cd "$dist"
  shasum -a 256 Redline.ipa > Redline.ipa.sha256
  unzip -tq Redline.ipa
)
python3 scripts/verify-ipa.py "$dist/Redline.ipa" --sha256-file "$dist/Redline.ipa.sha256"
