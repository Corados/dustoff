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
  <key>CFBundleLocalizations</key><array><string>ko</string><string>en</string></array>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>데스크탑에서 정리할 파일의 이름·크기·날짜를 조사합니다.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>문서 폴더에서 정리할 파일의 이름·크기·날짜를 조사합니다.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>다운로드 폴더에서 정리할 파일의 이름·크기·날짜를 조사합니다.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>연결된 외장 드라이브와 SD 카드의 파일을 조사합니다.</string>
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

# macOS는 서명으로 앱을 알아본다. 임시 서명(-)은 빌드할 때마다 달라져서
# 문서·다운로드·외장 드라이브 접근을 빌드마다 다시 묻는다.
# 이 Mac에 Apple Development 인증서가 있으면 그것으로 서명해, 한 번 허용한 권한이 유지되게 한다.
identity="${DUSTOFF_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
  identity=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/"Apple Development: /{print $2; exit}')
fi
if [ -n "$identity" ]; then
  codesign --force --sign "$identity" "$app"
  echo "개발자 인증서로 서명했습니다. 한 번 허용한 폴더 권한이 다음 빌드에도 유지됩니다."
else
  codesign --force --sign - "$app"
  echo "개발자 인증서가 없어 임시 서명했습니다. 빌드할 때마다 macOS가 폴더 접근을 다시 물을 수 있습니다."
fi
echo "$app"
