#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_PATH="${IOS_DIR}/SOLBE.xcodeproj"
BUILD_DIR="${IOS_DIR}/build"
DERIVED_DATA="${BUILD_DIR}/DerivedData"
STAGING_DIR="${BUILD_DIR}/ipa_staging"
PAYLOAD_DIR="${STAGING_DIR}/Payload"
IPA_PATH="${BUILD_DIR}/SOLBE.ipa"

if ! xcrun -sdk iphoneos metal --version >/dev/null 2>&1; then
  echo "ERROR: Metal Toolchain not installed (needed to precompile SpektrafilmShaders.metal)." >&2
  echo "       Run: xcodebuild -downloadComponent MetalToolchain" >&2
  exit 1
fi

echo "==> Regenerating Xcode project..."
python3 "${SCRIPT_DIR}/generate_xcodeproj.py"

echo "==> Building SOLBE (Release, iphoneos, arm64)..."
rm -rf "${DERIVED_DATA}" "${STAGING_DIR}" "${IPA_PATH}"
mkdir -p "${PAYLOAD_DIR}"

xcodebuild \
  -project "${PROJECT_PATH}" \
  -scheme SOLBE \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP_PATH="${DERIVED_DATA}/Build/Products/Release-iphoneos/SOLBE.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "ERROR: Expected .app not found at ${APP_PATH}" >&2
  exit 1
fi

echo "==> Copying .app into Payload staging..."
cp -R "${APP_PATH}" "${PAYLOAD_DIR}/SOLBE.app"

echo "==> Applying ad-hoc signature..."
codesign --force --deep --sign - \
  --entitlements "${IOS_DIR}/SOLBEApp/SOLBE.entitlements" \
  "${PAYLOAD_DIR}/SOLBE.app"
codesign -vv "${PAYLOAD_DIR}/SOLBE.app"

echo "==> Packaging ${IPA_PATH}..."
(
  cd "${STAGING_DIR}"
  zip -r -y "${IPA_PATH}" Payload
)

rm -rf "${STAGING_DIR}"

echo "==> IPA built successfully:"
ls -lh "${IPA_PATH}"
