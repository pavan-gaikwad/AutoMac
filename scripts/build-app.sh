#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_CONFIG="${1:-release}"
APP_NAME="AutoMac"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"

echo "==> Building ${APP_NAME} (${BUILD_CONFIG})..."
cd "${ROOT_DIR}"
swift build -c "${BUILD_CONFIG}"

BIN_PATH="$(swift build -c "${BUILD_CONFIG}" --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: compiled binary not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "==> Updating ${APP_BUNDLE} in-place..."
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${ROOT_DIR}/Resources/AutoMac.icns" "${APP_BUNDLE}/Contents/Resources/AutoMac.icns"

# Pick a stable code-signing identity so macOS TCC preserves Accessibility,
# Screen Recording, Microphone, and Speech Recognition permissions across rebuilds.
SIGN_ID="${AUTOMAC_SIGN_IDENTITY:-}"
if [[ -z "${SIGN_ID}" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' '/Apple Development:/ { print $2; exit }')"
fi
if [[ -z "${SIGN_ID}" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' '/Developer ID Application:/ { print $2; exit }')"
fi
if [[ -z "${SIGN_ID}" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' '/AutoMac Dev/ { print $2; exit }')"
fi

if [[ -n "${SIGN_ID}" ]]; then
  echo "==> Signing ${APP_BUNDLE} with stable identity: ${SIGN_ID}"
  codesign --force --deep --sign "${SIGN_ID}" "${APP_BUNDLE}"
else
  echo "==> Warning: No code-signing certificate found; falling back to ad-hoc signing (macOS permissions may reset on rebuild)."
  codesign --force --deep --sign - "${APP_BUNDLE}"
fi

echo "==> Done! Launch with:"
echo "    open \"${APP_BUNDLE}\""
