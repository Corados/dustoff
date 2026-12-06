#!/bin/sh
# build/Dustoff.app을 조립한다. Xcode 없이 명령줄 도구만으로도 동작한다.
set -eu
cd "$(dirname "$0")"
swift build -c release

app=build/Dustoff.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Dustoff "$app/Contents/MacOS/"
cp -R .build/release/Dustoff_Dustoff.bundle "$app/Contents/Resources/"
iconset=build/Dustoff.iconset
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" Assets/Dustoff.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  retina=$((size * 2))
  sips -z "$retina" "$retina" Assets/Dustoff.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/Dustoff.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIconFile</key><string>Dustoff.icns</string>
  <key>CFBundleName</key><string>Dustoff</string>
  <key>CFBundleIdentifier</key><string>io.github.dustoff.Dustoff</string>
  <key>CFBundleExecutable</key><string>Dustoff</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleDevelopmentRegion</key><string>ko</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAccentColorName</key><string>AccentColor</string>
</dict>
</plist>
PLIST

# 앱 고유 강조색은 에셋 카탈로그에 있고, 컴파일하려면 Xcode에 든 actool이 필요하다.
# Xcode가 없으면 건너뛴다. 그때 앱은 시스템 강조색을 쓰고 나머지는 똑같이 동작한다.
xcode=/Applications/Xcode.app/Contents/Developer
if xcrun --find actool >/dev/null 2>&1; then
  actool="xcrun actool"
elif [ -d "$xcode" ]; then
  actool="env DEVELOPER_DIR=$xcode xcrun actool"
else
  actool=""
fi
if [ -n "$actool" ]; then
  $actool Assets.xcassets --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 15.0 --accent-color AccentColor \
    --output-partial-info-plist build/assets-info.plist >/dev/null
else
  echo "Xcode를 찾지 못해 앱 강조색 없이 빌드합니다(시스템 강조색 사용)."
fi

codesign --force --sign - "$app"
echo "$app"
