#!/bin/zsh
# Builds "Napkin Notes.app" into ./build. Pass --install to copy it to ~/Applications and launch it.
# TEAM_ID=… ./build.sh --app-store makes build/app-store/*.pkg, signed with the Apple account in Xcode.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Napkin Notes.app"
APP="build/$APP_NAME"

ARCHS=()
[[ "${1:-}" == "--app-store" ]] && ARCHS=(--arch arm64 --arch x86_64)
swift build -c release $ARCHS
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release $ARCHS --show-bin-path)/NapkinNotes" "$APP/Contents/MacOS/NapkinNotes"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
# The icon (edit it in Icon Composer): Assets.car, plus an .icns for places that want one.
# Full paths: actool runs in a background process with a working folder of its own.
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" \
  --app-icon AppIcon --platform macosx --minimum-deployment-target 26.0 \
  --output-partial-info-plist "$PWD/.build/icon.plist" > .build/icon.log || { cat .build/icon.log; exit 1; }
if [[ "${1:-}" == "--app-store" ]]; then
  # What Xcode would normally add, so the App Store can tell what the app was built with.
  PLIST="$APP/Contents/Info.plist"
  SDK=$(xcrun --sdk macosx --show-sdk-version)
  XCODE=$(xcodebuild -version | awk 'NR==1 {split($2, v, "."); printf "%02d%d%d", v[1], v[2], v[3]}')
  plutil -insert CFBundleSupportedPlatforms -json '["MacOSX"]' "$PLIST"
  plutil -insert DTPlatformName -string macosx "$PLIST"
  plutil -insert DTPlatformVersion -string "$SDK" "$PLIST"
  plutil -insert DTSDKName -string "macosx$SDK" "$PLIST"
  plutil -insert DTSDKBuild -string "$(xcrun --sdk macosx --show-sdk-build-version)" "$PLIST"
  plutil -insert DTXcode -string "$XCODE" "$PLIST"
  plutil -insert DTXcodeBuild -string "$(xcodebuild -version | awk 'NR==2 {print $3}')" "$PLIST"
  plutil -insert BuildMachineOSBuild -string "$(sw_vers -buildVersion)" "$PLIST"
fi
codesign --force --sign - --entitlements Resources/NapkinNotes.entitlements "$APP" >/dev/null
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x NapkinNotes 2>/dev/null || true
  # Opening it while the old copy is still quitting fails (error -600).
  for _ in {1..50}; do pgrep -x NapkinNotes >/dev/null || break; sleep 0.1; done
  mkdir -p ~/Applications
  rm -rf ~/Applications/"$APP_NAME"
  cp -R "$APP" ~/Applications/
  open ~/Applications/"$APP_NAME"
  echo "Installed to ~/Applications/$APP_NAME and launched"
fi

if [[ "${1:-}" == "--app-store" ]]; then
  # Xcode signs and packages archives, so wrap the app in one.
  : "${TEAM_ID:?Set TEAM_ID to your Apple developer team ID}"
  ARCHIVE="build/NapkinNotes.xcarchive"
  rm -rf "$ARCHIVE" build/app-store
  mkdir -p "$ARCHIVE/Products/Applications"
  cp -R "$APP" "$ARCHIVE/Products/Applications/"
  version() { plutil -extract "$1" raw Resources/Info.plist; }
  plutil -create xml1 "$ARCHIVE/Info.plist"
  plutil -insert ArchiveVersion -integer 2 "$ARCHIVE/Info.plist"
  plutil -insert Name -string "Napkin Notes" "$ARCHIVE/Info.plist"
  plutil -insert SchemeName -string NapkinNotes "$ARCHIVE/Info.plist"
  plutil -insert CreationDate -date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$ARCHIVE/Info.plist"
  plutil -insert ApplicationProperties -json "{
    \"ApplicationPath\": \"Applications/$APP_NAME\", \"Architectures\": [\"arm64\", \"x86_64\"],
    \"CFBundleIdentifier\": \"$(version CFBundleIdentifier)\", \"SigningIdentity\": \"\", \"Team\": \"$TEAM_ID\",
    \"CFBundleShortVersionString\": \"$(version CFBundleShortVersionString)\",
    \"CFBundleVersion\": \"$(version CFBundleVersion)\"}" "$ARCHIVE/Info.plist"
  plutil -create xml1 build/export.plist
  plutil -insert method -string app-store-connect build/export.plist
  plutil -insert teamID -string "$TEAM_ID" build/export.plist
  plutil -insert signingStyle -string automatic build/export.plist
  plutil -insert destination -string "${DESTINATION:-export}" build/export.plist  # DESTINATION=upload sends it to Apple
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath build/app-store \
    -exportOptionsPlist build/export.plist -allowProvisioningUpdates
fi
