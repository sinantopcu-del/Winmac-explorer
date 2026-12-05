#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="/tmp/winmac-build"
DIST_DIR="${ROOT_DIR}/dist"
APP_NAME="WinMac Explorer"
STAGE_APP="${WORK_DIR}/${APP_NAME}.app"
DMG_STAGE="${WORK_DIR}/dmg_stage"
HYBRID_DMG="${WORK_DIR}/hybrid.dmg"
FINAL_DMG_TMP="${WORK_DIR}/WinMac-Explorer-1.0.0-Universal.dmg"
FINAL_DMG="${DIST_DIR}/WinMac-Explorer-1.0.0-Universal.dmg"
FINAL_APP="${DIST_DIR}/${APP_NAME}.app"
MOD_CACHE="/tmp/winmac-swift-cache"

rm -rf "${WORK_DIR}" "${FINAL_APP}" "${FINAL_DMG}"
mkdir -p "${WORK_DIR}" "${DIST_DIR}" "${MOD_CACHE}"

echo "==> 1/5 Uygulama ikonu oluşturuluyor..."
swiftc -module-cache-path "${MOD_CACHE}" "${ROOT_DIR}/macos/IconGen.swift" -o "${WORK_DIR}/IconGen"
"${WORK_DIR}/IconGen" "${WORK_DIR}/icon_1024.png"

ICONSET="${WORK_DIR}/WinMacExplorer.iconset"
mkdir -p "${ICONSET}"
sips -z 16 16     "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_16x16.png" >/dev/null
sips -z 32 32     "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_16x16@2x.png" >/dev/null
sips -z 32 32     "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_32x32.png" >/dev/null
sips -z 64 64     "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_32x32@2x.png" >/dev/null
sips -z 128 128   "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_128x128.png" >/dev/null
sips -z 256 256   "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_256x256.png" >/dev/null
sips -z 512 512   "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "${WORK_DIR}/icon_1024.png" --out "${ICONSET}/icon_512x512.png" >/dev/null
cp "${WORK_DIR}/icon_1024.png" "${ICONSET}/icon_512x512@2x.png"
iconutil -c icns "${ICONSET}" -o "${WORK_DIR}/WinMacExplorer.icns"

echo "==> 2/5 Evrensel macOS binary derleniyor (arm64 + x86_64)..."
SOURCES=(
  "${ROOT_DIR}/macos/Sources/FileTypes.swift"
  "${ROOT_DIR}/macos/Sources/ConfigManager.swift"
  "${ROOT_DIR}/macos/Sources/SearchParser.swift"
  "${ROOT_DIR}/macos/Sources/FileIndexer.swift"
  "${ROOT_DIR}/macos/Sources/FsOps.swift"
  "${ROOT_DIR}/macos/Sources/HttpServer.swift"
  "${ROOT_DIR}/macos/Sources/main.swift"
)

swiftc -O -module-cache-path "${MOD_CACHE}" \
  -target arm64-apple-macosx13.0 \
  "${SOURCES[@]}" \
  -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -lsqlite3 \
  -o "${WORK_DIR}/WinMacExplorer_arm64"

swiftc -O -module-cache-path "${MOD_CACHE}" \
  -target x86_64-apple-macosx13.0 \
  "${SOURCES[@]}" \
  -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -lsqlite3 \
  -o "${WORK_DIR}/WinMacExplorer_x86_64"

lipo -create \
  "${WORK_DIR}/WinMacExplorer_arm64" \
  "${WORK_DIR}/WinMacExplorer_x86_64" \
  -output "${WORK_DIR}/WinMacExplorer"

echo "==> 3/5 .app paketi oluşturuluyor..."
mkdir -p "${STAGE_APP}/Contents/MacOS" "${STAGE_APP}/Contents/Resources/static"
cp "${WORK_DIR}/WinMacExplorer" "${STAGE_APP}/Contents/MacOS/WinMacExplorer"
chmod +x "${STAGE_APP}/Contents/MacOS/WinMacExplorer"
cp "${ROOT_DIR}/macos/Info.plist" "${STAGE_APP}/Contents/Info.plist"
printf "APPL????" > "${STAGE_APP}/Contents/PkgInfo"
cp "${WORK_DIR}/WinMacExplorer.icns" "${STAGE_APP}/Contents/Resources/WinMacExplorer.icns"
cp -R "${ROOT_DIR}/static/"* "${STAGE_APP}/Contents/Resources/static/"

echo "==> 4/5 Ad-hoc kod imzalanıyor ve doğrulanıyor..."
xattr -cr "${STAGE_APP}"
codesign --force --deep --sign - "${STAGE_APP}"
codesign --verify --deep --strict --verbose=2 "${STAGE_APP}"

echo "==> 5/5 DMG imajı oluşturuluyor..."
mkdir -p "${DMG_STAGE}"
ditto --noextattr --noqtn "${STAGE_APP}" "${DMG_STAGE}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGE}/Applications"

hdiutil makehybrid -hfs -hfs-volume-name "${APP_NAME}" -o "${HYBRID_DMG}" "${DMG_STAGE}" >/dev/null
hdiutil convert "${HYBRID_DMG}" -format UDZO -o "${FINAL_DMG_TMP}" >/dev/null
hdiutil verify "${FINAL_DMG_TMP}"

cp "${FINAL_DMG_TMP}" "${FINAL_DMG}"
ditto --noextattr --noqtn "${STAGE_APP}" "${FINAL_APP}"

echo "Tamamlandı!"
echo "  App: ${FINAL_APP}"
echo "  DMG: ${FINAL_DMG}"
ls -lh "${FINAL_DMG}"
