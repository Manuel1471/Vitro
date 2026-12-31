#!/usr/bin/env bash
set -euo pipefail

# Vitro Offline iOS ERTS Cross-Compilation & Bundling Script
#
# Cross-compiles Erlang/OTP ERTS for iOS (arm64 W^X-compliant interpreter mode
# with `--disable-jit --enable-builtin-zlib` and static linking) and bundles
# static ERTS libraries, `libvitro_ios.a`, `erts_config.args`, and an optional
# Elixir release into an offline `<Name>.app/` bundle directory.
#
# Usage:
#   ./c_src/ios/embed_erts_ios.sh [options]
#
# Options:
#   --otp-src DIR          Path to Erlang/OTP source tree (or set OTP_SRC)
#   --output DIR           Target .app bundle directory (default: _build/vitro_mobile/VitroApp.app)
#   --release-dir DIR      Optional Elixir `mix release` directory to copy into <output>/release
#   --sdk SDK              iphoneos | iphonesimulator (default: iphoneos)
#   --arch ARCH            Target arch (default: arm64)
#   --min-ios-version VER  Minimum iOS deployment target (default: 15.0)
#   --jobs N               Parallel make jobs (default: nproc/sysctl hw.ncpu)
#   --dry-run              Print planned configure/build/bundle steps without executing
#   -h, --help             Show this help text
#
# Environment Variables:
#   OTP_SRC, OUT_DIR, RELEASE_DIR, SDK, ARCH, MIN_IOS_VERSION, JOBS, DRY_RUN

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C_SRC_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOT_DIR="$(cd "${C_SRC_DIR}/.." && pwd)"

OTP_SRC="${OTP_SRC:-}"
OUT_DIR="${OUT_DIR:-${ROOT_DIR}/_build/vitro_mobile/VitroApp.app}"
RELEASE_DIR="${RELEASE_DIR:-}"
SDK="${SDK:-iphoneos}"
ARCH="${ARCH:-arm64}"
MIN_IOS_VERSION="${MIN_IOS_VERSION:-15.0}"
DRY_RUN="${DRY_RUN:-0}"

if [[ -z "${JOBS:-}" ]]; then
  if command -v sysctl >/dev/null 2>&1; then
    JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
  elif command -v nproc >/dev/null 2>&1; then
    JOBS="$(nproc 2>/dev/null || echo 4)"
  else
    JOBS="4"
  fi
fi

usage() {
  sed -n '3,24p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --otp-src)
      OTP_SRC="$2"
      shift 2
      ;;
    --output)
      OUT_DIR="$2"
      shift 2
      ;;
    --release-dir)
      RELEASE_DIR="$2"
      shift 2
      ;;
    --sdk)
      SDK="$2"
      shift 2
      ;;
    --arch)
      ARCH="$2"
      shift 2
      ;;
    --min-ios-version)
      MIN_IOS_VERSION="$2"
      shift 2
      ;;
    --jobs)
      JOBS="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

case "${ARCH}" in
  arm64)
    TARGET_HOST="aarch64-apple-darwin"
    ;;
  x86_64)
    TARGET_HOST="x86_64-apple-darwin"
    ;;
  *)
    echo "Error: Unsupported iOS arch '${ARCH}' (expected arm64 or x86_64)." >&2
    exit 1
    ;;
esac

if ! command -v xcrun >/dev/null 2>&1; then
  echo "Error: xcrun not found. Install Xcode Command Line Tools on macOS." >&2
  exit 1
fi

SDK_PATH="$(xcrun --sdk "${SDK}" --show-sdk-path 2>/dev/null || true)"
if [[ -z "${SDK_PATH}" || ! -d "${SDK_PATH}" ]]; then
  echo "Error: iOS SDK '${SDK}' not found via xcrun." >&2
  exit 1
fi

CC_BIN="$(xcrun --sdk "${SDK}" --find clang)"
CXX_BIN="$(xcrun --sdk "${SDK}" --find clang++)"
AR_BIN="$(xcrun --sdk "${SDK}" --find ar)"
RANLIB_BIN="$(xcrun --sdk "${SDK}" --find ranlib)"

if [[ "${SDK}" == "iphonesimulator" ]]; then
  VERSION_FLAG="-mios-simulator-version-min=${MIN_IOS_VERSION}"
else
  VERSION_FLAG="-miphoneos-version-min=${MIN_IOS_VERSION}"
fi

COMMON_CFLAGS="-O2 -arch ${ARCH} -isysroot ${SDK_PATH} ${VERSION_FLAG} -DIOS_STATIC_ERTS=1"
COMMON_LDFLAGS="-arch ${ARCH} -isysroot ${SDK_PATH} ${VERSION_FLAG}"

BUILD_WORK_DIR="${ROOT_DIR}/_build/erts_ios/${SDK}-${ARCH}"
INSTALL_PREFIX="${BUILD_WORK_DIR}/install"

echo "Vitro iOS ERTS Embedder:"
echo "  SDK:        ${SDK} (${SDK_PATH})"
echo "  Arch/Host:  ${ARCH} (${TARGET_HOST})"
echo "  Min iOS:    ${MIN_IOS_VERSION}"
echo "  Output:     ${OUT_DIR}"
echo "  OTP_SRC:    ${OTP_SRC:-<not set>}"

if [[ -z "${OTP_SRC}" || ! -d "${OTP_SRC}" ]]; then
  if [[ "${DRY_RUN}" == "1" ]]; then
    OTP_SRC="<OTP_SRC>"
  else
    echo "Error: --otp-src / OTP_SRC must point to an extracted Erlang/OTP source directory." >&2
    exit 1
  fi
fi

CONFIGURE_ARGS=(
  "--host=${TARGET_HOST}"
  "--disable-jit"
  "--enable-builtin-zlib"
  "--disable-dynamic-ssl-lib"
  "--disable-shared"
  "--enable-static"
  "--without-termcap"
  "--without-javac"
  "--without-odbc"
  "--without-wx"
  "--without-observer"
  "--without-debugger"
  "--without-et"
  "--prefix=${INSTALL_PREFIX}"
  "erl_xcomp_sysroot=${SDK_PATH}"
)

if [[ "${DRY_RUN}" == "1" ]]; then
  echo "[dry-run] mkdir -p \"${BUILD_WORK_DIR}\" \"${OUT_DIR}/erts/lib\" \"${OUT_DIR}/release\""
  echo "[dry-run] (cd \"${OTP_SRC}\" && CC=\"${CC_BIN}\" CXX=\"${CXX_BIN}\" AR=\"${AR_BIN}\" RANLIB=\"${RANLIB_BIN}\" CFLAGS=\"${COMMON_CFLAGS}\" CXXFLAGS=\"${COMMON_CFLAGS}\" LDFLAGS=\"${COMMON_LDFLAGS}\" ./configure ${CONFIGURE_ARGS[*]})"
  echo "[dry-run] make -C \"${OTP_SRC}\" -j\"${JOBS}\" libs && make -C \"${OTP_SRC}\" install"
  echo "[dry-run] bundle static libbeam.a/liberts.a -> \"${OUT_DIR}/erts/lib/\""
  echo "[dry-run] bundle libvitro_ios.a -> \"${OUT_DIR}/libvitro_ios.a\""
  exit 0
fi

if [[ ! -x "${OTP_SRC}/configure" ]]; then
  echo "Error: ${OTP_SRC}/configure not found or not executable." >&2
  exit 1
fi

BUILD_TRIPLET=""
if [[ -x "${OTP_SRC}/erts/autoconf/config.guess" ]]; then
  BUILD_TRIPLET="$("${OTP_SRC}/erts/autoconf/config.guess")"
fi

mkdir -p "${BUILD_WORK_DIR}" "${OUT_DIR}/erts/lib" "${OUT_DIR}/release"

(
  cd "${OTP_SRC}"
  export CC="${CC_BIN}"
  export CXX="${CXX_BIN}"
  export AR="${AR_BIN}"
  export RANLIB="${RANLIB_BIN}"
  export CFLAGS="${COMMON_CFLAGS}"
  export CXXFLAGS="${COMMON_CFLAGS}"
  export LDFLAGS="${COMMON_LDFLAGS}"

  if [[ -n "${BUILD_TRIPLET}" ]]; then
    ./configure "--build=${BUILD_TRIPLET}" "${CONFIGURE_ARGS[@]}"
  else
    ./configure "${CONFIGURE_ARGS[@]}"
  fi

  make -j"${JOBS}"
  make install
)

# Copy static ERTS / BEAM archives into <bundle>/erts/lib
while IFS= read -r -d '' archive; do
  cp "${archive}" "${OUT_DIR}/erts/lib/"
done < <(find "${INSTALL_PREFIX}" -type f \( -name "libbeam*.a" -o -name "liberts*.a" -o -name "libei*.a" \) -print0)

# Ensure libvitro_ios.a is built and bundled
VITRO_IOS_LIB="${ROOT_DIR}/priv/ios/libvitro_ios.a"
if [[ ! -f "${VITRO_IOS_LIB}" ]]; then
  SDK="${SDK}" ARCH="${ARCH}" MIN_IOS_VERSION="${MIN_IOS_VERSION}" bash "${SCRIPT_DIR}/build_ios.sh"
fi
cp "${VITRO_IOS_LIB}" "${OUT_DIR}/libvitro_ios.a"

# Ensure W^X-compliant VM flags exist in bundle
if [[ ! -f "${OUT_DIR}/erts_config.args" ]]; then
  cat > "${OUT_DIR}/erts_config.args" <<EOF
# Vitro Offline iOS ERTS Configuration (W^X interpreter mode)
--disable-jit +S 2:2 +SDcpu 1:1 +SDio 1 +sbwt none +sbwtdcpu none +sbwtdio none +MMscs 8 +MHlmbcs 128 +MBlmbcs 128 +MBas aobf +MEas aobf
EOF
fi

# Optionally stage compiled Elixir release
if [[ -n "${RELEASE_DIR}" ]]; then
  if [[ ! -d "${RELEASE_DIR}" ]]; then
    echo "Error: --release-dir '${RELEASE_DIR}' does not exist." >&2
    exit 1
  fi
  cp -R "${RELEASE_DIR}/." "${OUT_DIR}/release/"
fi

echo "Embedded iOS static ERTS (W^X --disable-jit) into ${OUT_DIR} successfully."
