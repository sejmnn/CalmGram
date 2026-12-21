#!/bin/sh
# Builds an unsigned CalmGram.ipa for SideStore / AltStore (they sign it on the phone).
# Usage: scripts/build-ipa.sh   ->   build/CalmGram.ipa
set -e
cd "$(dirname "$0")/.."
DD=build/DerivedData
xcodebuild -project CalmGram.xcodeproj -scheme CalmGram -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
rm -rf build/Payload build/CalmGram.ipa
mkdir -p build/Payload
cp -R "$DD/Build/Products/Release-iphoneos/CalmGram.app" build/Payload/
(cd build && zip -qry CalmGram.ipa Payload)
rm -rf build/Payload
echo "Built $(pwd)/build/CalmGram.ipa"
