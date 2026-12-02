#!/usr/bin/env bash
# Local mirror of the CI path: unsigned build -> POST to the TrueNAS receiver, which does the
# 365-day concrete signing and catalogues the app.  Mirrors SonyAmpPreamp/*/build-and-publish.sh.
set -uo pipefail

STORE_URL="https://navidrome.nas-server.co.uk"
TOKEN="${SIDESTORE_UPLOAD_TOKEN:?set SIDESTORE_UPLOAD_TOKEN}"
VERSION="1.0.0"
BUNDLE_ID="com.harbor.chat"
NAME="Harbor"
NOTES="Every+DeepAI+Code+chat%2C+live%2C+in+your+pocket"

cd "$(dirname "$0")"        # -> ios/
LOG=/tmp/harbor_build.log

set +e
(
  set -e
  command -v xcodegen >/dev/null 2>&1 || brew install xcodegen
  xcodegen generate
  xcodebuild \
    -project HarborChat.xcodeproj -scheme HarborChat \
    -configuration Release -sdk iphoneos \
    -archivePath build/HarborChat.xcarchive \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    archive
  rm -rf out && mkdir -p out/Payload
  cp -R build/HarborChat.xcarchive/Products/Applications/HarborChat.app out/Payload/
  ( cd out && zip -qry HarborChat.ipa Payload )
) > "$LOG" 2>&1
BUILD_STATUS=$?

tail -c 4000 "$LOG" || true
if [ "$BUILD_STATUS" -ne 0 ]; then
  grep -E "error:|BUILD FAILED|\*\*" "$LOG" | tail -n 80 > /tmp/harbor_tail.log
  curl -fsSL -X POST -H "X-Upload-Token: $TOKEN" --data-binary @/tmp/harbor_tail.log \
    "$STORE_URL/sidestore-api/upload?buildLog=1" || true
  echo "BUILD FAILED ($BUILD_STATUS)"
  exit "$BUILD_STATUS"
fi

echo "=== upload for signing ==="
curl -fsSL -X POST \
  -H "X-Upload-Token: $TOKEN" \
  -H "Content-Type: application/octet-stream" \
  --data-binary @out/HarborChat.ipa \
  "$STORE_URL/sidestore-api/upload?bundleId=${BUNDLE_ID}&version=${VERSION}&name=${NAME}&notes=${NOTES}" \
  | tee out/publish.json
echo
curl -fsSL "$STORE_URL/sidestore-api/verify-ipa?bundleId=${BUNDLE_ID}" || true
echo
