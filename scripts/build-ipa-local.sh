#!/bin/bash
# 本地打包 TrollStore IPA，步骤与 .github/workflows/trollstore.yml 一致。
# 用法: bash scripts/build-ipa-local.sh [版本号] [构建号]
set -euo pipefail
cd "$(dirname "$0")/.."

APP_VERSION="${1:-1.1.8}"
BUILD_NUMBER="${2:-177}"

# ldid：优先用系统里的，没有就下载 Procursus 官方二进制到 ~/bin
if ! command -v ldid >/dev/null 2>&1; then
  mkdir -p "$HOME/bin"
  if [ ! -x "$HOME/bin/ldid" ]; then
    arch="$(uname -m)"
    curl -fsSL "https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus7/ldid_macosx_${arch}" -o "$HOME/bin/ldid"
    chmod +x "$HOME/bin/ldid"
    xattr -c "$HOME/bin/ldid" || true
  fi
  export PATH="$HOME/bin:$PATH"
fi
ldid -V || true
xcodebuild -version

xcodebuild -resolvePackageDependencies -onlyUsePackageVersionsFromResolvedFile -project nodeseek.xcodeproj -scheme nodeseek

archive_path="$PWD/build/nodeseek.xcarchive"
xcodebuild \
  -project nodeseek.xcodeproj \
  -scheme nodeseek \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive_path" \
  MARKETING_VERSION="$APP_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  clean archive

app_path="$archive_path/Products/Applications/nodeseek.app"
test -d "$app_path"

rm -rf build/Payload
mkdir -p build/Payload
cp -R "$app_path" build/Payload/

main_binary="build/Payload/nodeseek.app/nodeseek"
while IFS= read -r -d '' candidate; do
  if [ "$candidate" = "$main_binary" ]; then
    continue
  fi
  if file "$candidate" | grep -q 'Mach-O'; then
    ldid -S "$candidate"
  fi
done < <(find build/Payload/nodeseek.app -type f -perm -111 -print0)

ldid -S "$main_binary"
ipa_name="Zeu1s-${APP_VERSION}-trollstore-build${BUILD_NUMBER}.ipa"
(cd build && zip -qry "$ipa_name" Payload)
unzip -t "build/$ipa_name" >/dev/null
ls -l "build/$ipa_name"
shasum -a 256 "build/$ipa_name"
echo "DONE: $PWD/build/$ipa_name"
