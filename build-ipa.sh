#!/bin/bash
# Build IPA unsigned di Mac (alternatif GitHub Actions). Butuh: Xcode + brew install xcodegen
set -e
cd "$(dirname "$0")"
if [ ! -f MandyAgent/Assets.xcassets/AppIcon.appiconset/icon-1024.png ]; then
  base64 -D -i MandyAgent/Assets.xcassets/AppIcon.appiconset/icon-1024.png.b64 \
    -o MandyAgent/Assets.xcassets/AppIcon.appiconset/icon-1024.png
fi
xcodegen generate
xcodebuild build -project MandyAgent.xcodeproj -scheme MandyAgent -configuration Release   -sdk iphoneos -derivedDataPath build ARCHS=arm64 ONLY_ACTIVE_ARCH=NO   CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO AD_HOC_CODE_SIGNING_ALLOWED=YES
rm -rf Payload MandyAgent-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/MandyAgent.app Payload/
codesign --force --sign - --timestamp=none Payload/MandyAgent.app || true
zip -qry MandyAgent-unsigned.ipa Payload
echo "Selesai: MandyAgent-unsigned.ipa — install via AltStore/SideStore."
