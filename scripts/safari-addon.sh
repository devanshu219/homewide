#!/bin/bash
# Puts the browser add-on into the app for Safari, which takes add-ons only from inside an app. release.sh signs it.
# Usage: scripts/safari-addon.sh <app> <version> <build number>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; APP="${1:?app}"; W="$(mktemp -d)"
X="$APP/Contents/PlugIns/HomewideTabs.appex"; mkdir -p "$X/Contents/MacOS" "$X/Contents/Resources"
cp "$ROOT"/FineTune/BrowserAddOn/* "$X/Contents/Resources/"
cat > "$W/main.swift" <<'S'
import SafariServices
/// Safari asks for this class. The add-on talks to Homewide by itself, so there is nothing to answer.
final class Handler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) { context.completeRequest(returningItems: nil) }
}
S
mv "$W/main.swift" "$W/Handler.swift"
for arch in arm64 x86_64; do
  xcrun swiftc -O -parse-as-library -application-extension -module-name HomewideTabs -target "$arch-apple-macos15.4" \
    -framework SafariServices -Xlinker -e -Xlinker _NSExtensionMain "$W/Handler.swift" -o "$W/$arch"
done
lipo -create "$W/arm64" "$W/x86_64" -output "$X/Contents/MacOS/HomewideTabs"
cat > "$X/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleDisplayName</key><string>Homewide Tabs</string>
<key>CFBundleName</key><string>HomewideTabs</string>
<key>CFBundleExecutable</key><string>HomewideTabs</string>
<key>CFBundleIdentifier</key><string>com.devanshu.homewide.tabs</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleShortVersionString</key><string>${2:?version}</string>
<key>CFBundleVersion</key><string>${3:?build}</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>LSMinimumSystemVersion</key><string>15.4</string>
<key>NSExtension</key><dict>
<key>NSExtensionPointIdentifier</key><string>com.apple.Safari.web-extension</string>
<key>NSExtensionPrincipalClass</key><string>HomewideTabs.Handler</string>
</dict></dict></plist>
P
