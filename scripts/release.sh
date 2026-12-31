#!/bin/bash
# Builds one version of Homewide for sharing. Puts nothing online.
# Usage: scripts/release.sh <version> <build number> ["what changed"]
# Signed with a certificate that holds no name or email (IDENTITY, in the keychain KEYCHAIN if it is not in the login keychain).
# PRIVATE is a file with one word per line that must not appear in anything shared, such as an email address.
# Result in dist/: the disk image, the source code of exactly this version, and appcast.xml for the update feed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; VERSION="${1:?version}"; BUILD="${2:?build number}"; NOTES="${3:-}"
OUT="${OUT:-$ROOT/dist}"; IDENTITY="${IDENTITY:-Homewide Signing}"
DOWNLOADS="${DOWNLOADS:-https://github.com/devanshu219/homewide/releases/download/v$VERSION/}"
DD="${DD:-$(mktemp -d)}"; NAME="Homewide-$VERSION"; mkdir -p "$OUT" "$DD"
[ ! -e "$OUT/$NAME.dmg" ] || { echo "FAIL $NAME.dmg already exists; use a new version number"; exit 1; }
xcodebuild build -project "$ROOT/FineTune.xcodeproj" -scheme FineTune -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$DD" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGNING_ALLOWED=NO ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO CLANG_COVERAGE_MAPPING_LINKER_ARGS=NO OTHER_SWIFT_FLAGS="\$(inherited) -file-prefix-map $ROOT=. -file-prefix-map $DD=." \
  ${EXTRA_SETTINGS:-} > "$DD/build.log" 2>&1 || { grep "error:" "$DD/build.log" | sort -u | head; exit 1; }
STAGE="$DD/stage"; rm -rf "$STAGE"; mkdir -p "$STAGE"; APP="$STAGE/Homewide.app"
ditto "$DD/Build/Products/Release/Homewide.app" "$APP"
"$ROOT/scripts/safari-addon.sh" "$APP" "$VERSION" "$BUILD"
# Signed from the inside out. Old signatures go first: signing over one leaves its owner's name and email in the file.
sign() { codesign --remove-signature "${@: -1}" 2>/dev/null || true; codesign -f -s "$IDENTITY" ${KEYCHAIN:+--keychain "$KEYCHAIN"} --options runtime --timestamp=none "$@"; }
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
for part in "$SPARKLE"/Versions/B/XPCServices/*.xpc "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app"; do
  rights="$DD/rights.plist"; codesign -d --entitlements "$rights" --xml "$part" 2>/dev/null || true
  if [ -s "$rights" ]; then sign --entitlements "$rights" "$part"; else sign "$part"; fi; rm -f "$rights"
done
sign "$SPARKLE"
for bundle in "$APP"/Contents/Resources/*.bundle; do [ ! -d "$bundle" ] || sign "$bundle"; done
sign --entitlements "$ROOT/scripts/safari-addon.entitlements" "$APP/Contents/PlugIns/HomewideTabs.appex"
# Without an Apple team, macOS loads the update framework only with this exception.
cp "$ROOT/FineTune/FineTune.entitlements" "$DD/app.plist"
/usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$DD/app.plist"
sign --entitlements "$DD/app.plist" "$APP"
codesign --verify --deep --strict "$APP"
! codesign -d --entitlements - "$APP" 2>/dev/null | grep -q get-task-allow || { echo "FAIL the build allows debugging"; exit 1; }
[ "$(lipo -archs "$APP/Contents/MacOS/Homewide" | wc -w)" -eq 2 ] || { echo "FAIL not built for both Apple silicon and Intel"; exit 1; }
"$APP/Contents/MacOS/Homewide" --tab-player < /dev/null || { echo "FAIL the signed app does not start"; exit 1; }
private() { [ -z "${PRIVATE:-}" ] || ! grep -rlaiF -f "$PRIVATE" "$@" || { echo "FAIL private words in the files above"; exit 1; }; }
private "$APP"
! grep -rlaF "$ROOT" "$APP" || { echo "FAIL the files above name a folder of this Mac"; exit 1; }
# Turns the addresses in a crash report into lines of code. Keep it; it is not for publishing.
ditto -c -k --keepParent "$DD/Build/Products/Release/Homewide.app.dSYM" "$OUT/$NAME-symbols.zip"
ln -s /Applications "$STAGE/Applications"; cp "$ROOT/FRIEND-GUIDE.md" "$STAGE/Read me first.txt"
hdiutil create -quiet -volname "Homewide" -srcfolder "$STAGE" -format UDZO "$OUT/$NAME.dmg"
# The GPL asks for the source of the version people get. Personal QA notes and old builds stay out. The public repository gets exactly these files, never the whole folder.
tar -czf "$OUT/$NAME-source.tar.gz" -C "$ROOT" --exclude .DS_Store --exclude xcuserdata \
  FineTune FineTuneTests FineTune.xcodeproj LICENSE README.md README.zh-CN.md FRIEND-GUIDE.md RELEASING.md CONTRIBUTING.md .gitignore \
  assets guide HomewideIcon.icon scripts/release.sh scripts/safari-addon.sh scripts/safari-addon.entitlements
mkdir -p "$DD/source"; tar -xzf "$OUT/$NAME-source.tar.gz" -C "$DD/source"; private "$DD/source"
# The keychain asks once before the signing key may be used. FEED=no stops here, for example to try a build first.
[ "${FEED:-yes}" != no ] || { echo "RELEASE_OK (no feed) $OUT/$NAME.dmg"; exit 0; }
FEED="$DD/feed"; rm -rf "$FEED"; mkdir -p "$FEED"; cp "$OUT/$NAME.dmg" "$FEED/"
[ -z "$NOTES" ] || printf '%s\n' "$NOTES" > "$FEED/$NAME.md"
[ ! -f "$OUT/appcast.xml" ] || cp "$OUT/appcast.xml" "$FEED/"
"$DD/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast" --account homewide --download-url-prefix "$DOWNLOADS" \
  --embed-release-notes --maximum-deltas 0 -o "$FEED/appcast.xml" "$FEED" > "$DD/appcast.log" 2>&1 || { cat "$DD/appcast.log"; exit 1; }
grep -q 'sparkle:edSignature' "$FEED/appcast.xml" || { echo "FAIL the update is not signed"; exit 1; }
private "$FEED/appcast.xml"
cp "$FEED/appcast.xml" "$OUT/appcast.xml"
echo "RELEASE_OK $OUT/$NAME.dmg"
