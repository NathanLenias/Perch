#!/bin/zsh
# Archives the sandboxed build and uploads it to App Store Connect.
# Usage: ./release-mas.sh <ASC_KEY_ID> <ASC_ISSUER_ID>
# Prereq: the .p8 key in ~/.appstoreconnect/private_keys/ (or ./private_keys).
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "Usage: $0 <ASC_KEY_ID> <ASC_ISSUER_ID>" >&2
  exit 1
fi
KEY_ID=$1
ISSUER_ID=$2

cd "$(dirname "$0")"
ARCHIVE="build/Perch-MAS.xcarchive"

echo "==> Archiving (Release-MAS)"
xcodebuild -project Perch.xcodeproj -scheme Perch -configuration Release-MAS \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  -archivePath "$ARCHIVE" archive | tail -2

echo "==> Uploading to App Store Connect"
xcodebuild -exportArchive -archivePath "$ARCHIVE" \
  -exportOptionsPlist ExportOptions-MAS.plist \
  -authenticationKeyID "$KEY_ID" \
  -authenticationKeyIssuerID "$ISSUER_ID" \
  -allowProvisioningUpdates

echo "==> Uploaded. Check App Store Connect (processing takes a few minutes)."
