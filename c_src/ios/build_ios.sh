#!/usr/bin/env bash
set -euo pipefail

# Vitro iOS Static Library Build Script
#
# Builds `libvitro_ios.a` for arm64 iOS targets against `iphoneos` (or
# `iphonesimulator` via `SDK=iphonesimulator`).
#
# iOS W^X & Code-Signing Compliance:
#   - iOS enforces W^X (Write XOR Execute) on non-jailbroken devices, so the
#     embedded BEAM / ERTS runtime MUST be cross-compiled with `--disable-jit`
#     (interpreter mode) and statically linked into the Xcode application target.
#   - All Vitro native C/Obj-C drivers and NIFs are archived into `libvitro_ios.a`
#     so no unsigned dynamic `.so` loading is needed at runtime.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C_SRC_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOT_DIR="$(cd "${C_SRC_DIR}/.." && pwd)"

SDK="${SDK:-iphoneos}"
ARCH="${ARCH:-arm64}"
MIN_IOS_VERSION="${MIN_IOS_VERSION:-15.0}"
OUT_DIR="${OUT_DIR:-${ROOT_DIR}/priv/ios}"
BUILD_DIR="${BUILD_DIR:-${SCRIPT_DIR}/.build/${SDK}-${ARCH}}"
OUT_LIB="${OUT_DIR}/libvitro_ios.a"

if ! command -v xcrun >/dev/null 2>&1; then
  echo "Error: xcrun not found. Install Xcode Command Line Tools on macOS." >&2
  exit 1
fi

SDK_PATH="$(xcrun --sdk "${SDK}" --show-sdk-path 2>/dev/null || true)"
if [[ -z "${SDK_PATH}" || ! -d "${SDK_PATH}" ]]; then
  echo "Error: iOS SDK '${SDK}' not found via xcrun." >&2
  exit 1
fi

CC="$(xcrun --sdk "${SDK}" --find clang)"
AR="$(xcrun --sdk "${SDK}" --find ar)"

if [[ "${SDK}" == "iphonesimulator" ]]; then
  VERSION_FLAG="-mios-simulator-version-min=${MIN_IOS_VERSION}"
else
  VERSION_FLAG="-miphoneos-version-min=${MIN_IOS_VERSION}"
fi

mkdir -p "${BUILD_DIR}" "${OUT_DIR}"

echo "Building Vitro iOS static library (${SDK} / ${ARCH})..."
echo "  SDK: ${SDK_PATH}"
echo "  Output: ${OUT_LIB}"

"${CC}" -std=c11 -O2 -Wall -Wextra -Werror \
  -arch "${ARCH}" \
  -isysroot "${SDK_PATH}" \
  "${VERSION_FLAG}" \
  -I"${C_SRC_DIR}" \
  -c "${C_SRC_DIR}/vitro_protocol.c" \
  -o "${BUILD_DIR}/vitro_protocol.o"

"${CC}" -std=c11 -O2 -Wall -Wextra -Werror \
  -arch "${ARCH}" \
  -isysroot "${SDK_PATH}" \
  "${VERSION_FLAG}" \
  -I"${C_SRC_DIR}" \
  -c "${C_SRC_DIR}/vitro_plugin.c" \
  -o "${BUILD_DIR}/vitro_plugin.o"

"${CC}" -O2 -Wall -Wextra -Werror -fobjc-arc \
  -arch "${ARCH}" \
  -isysroot "${SDK_PATH}" \
  "${VERSION_FLAG}" \
  -I"${C_SRC_DIR}" \
  -c "${SCRIPT_DIR}/uikit_driver.m" \
  -o "${BUILD_DIR}/uikit_driver.o"

"${CC}" -O2 -Wall -Wextra -Werror -fobjc-arc \
  -arch "${ARCH}" \
  -isysroot "${SDK_PATH}" \
  "${VERSION_FLAG}" \
  -I"${C_SRC_DIR}" \
  -c "${SCRIPT_DIR}/uikit_plugins.m" \
  -o "${BUILD_DIR}/uikit_plugins.o"

rm -f "${OUT_LIB}"
"${AR}" rcs "${OUT_LIB}" \
  "${BUILD_DIR}/vitro_protocol.o" \
  "${BUILD_DIR}/vitro_plugin.o" \
  "${BUILD_DIR}/uikit_driver.o" \
  "${BUILD_DIR}/uikit_plugins.o"

echo "Built ${OUT_LIB} successfully."
