#!/bin/zsh
# Builds, signs (Developer ID), notarizes and staples the GitHub release zip.
# Prereq: a "perch-notary" keychain profile (xcrun notarytool store-credentials).
set -euo pipefail

cd "$(dirname "$0")"

echo "==> Building universal Release"
xcodebuild -project Perch.xcodeproj -scheme Perch -configuration Release \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build | tail -2

APP=$(ls -d "$HOME"/Library/Developer/Xcode/DerivedData/Perch-*/Build/Products/Release/Perch.app | head -1)
VERSION=$(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString)
ZIP="Perch-$VERSION-universal.zip"

echo "==> Verifying signature"
codesign --verify --deep --strict "$APP"

echo "==> Notarizing (this takes a few minutes)"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile perch-notary --wait

echo "==> Stapling and rebuilding the zip"
xcrun stapler staple "$APP"
rm "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> Gatekeeper check"
spctl -a -vv "$APP"

echo "==> Done: $ZIP"
