#!/usr/bin/env bash
# Builds SOLBE for Mac (Apple silicon, ad hoc signed) into ios/build/SOLBE-Mac.zip.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${IOS_DIR}/build"
DERIVED_DATA="${BUILD_DIR}/DerivedDataMac"
STAGING_DIR="${BUILD_DIR}/mac_staging"
ZIP_PATH="${BUILD_DIR}/SOLBE-Mac.zip"

if ! xcrun -sdk macosx metal --version >/dev/null 2>&1; then
  echo "ERROR: Metal Toolchain not installed. Run: xcodebuild -downloadComponent MetalToolchain" >&2
  exit 1
fi

python3 "${IOS_DIR}/Scripts/generate_xcodeproj.py"
rm -rf "${DERIVED_DATA}" "${STAGING_DIR}" "${ZIP_PATH}"
mkdir -p "${STAGING_DIR}"

xcodebuild -project "${IOS_DIR}/SOLBEMac.xcodeproj" -scheme SOLBEMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "${DERIVED_DATA}" \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build

APP="${STAGING_DIR}/SOLBE.app"
ditto "${DERIVED_DATA}/Build/Products/Release/SOLBE.app" "${APP}"
codesign --force --deep --sign - "${APP}"
codesign --verify --deep --strict "${APP}"
ditto -c -k --keepParent "${APP}" "${ZIP_PATH}"
rm -rf "${STAGING_DIR}"
ls -lh "${ZIP_PATH}"
