#!/usr/bin/env bash
set -euo pipefail

# Vitro Android NDK Shared Library Build Script
#
# Targets `arm64-v8a` and `x86_64` to produce `libvitro_android.so` under
# `priv/android/<abi>/libvitro_android.so`.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C_SRC_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOT_DIR="$(cd "${C_SRC_DIR}/.." && pwd)"

NDK_DIR="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-${NDK_HOME:-}}}"
if [[ -z "${NDK_DIR}" || ! -d "${NDK_DIR}" ]]; then
  echo "Error: ANDROID_NDK_HOME or ANDROID_NDK_ROOT must point to an installed Android NDK." >&2
  exit 1
fi

API_LEVEL="${ANDROID_API_LEVEL:-24}"
OUT_BASE="${OUT_BASE:-${ROOT_DIR}/priv/android}"

UNAME_S="$(uname -s)"
UNAME_M="$(uname -m)"
case "${UNAME_S}-${UNAME_M}" in
  Darwin-arm64)  HOST_TAG="darwin-x86_64" ;;
  Darwin-x86_64) HOST_TAG="darwin-x86_64" ;;
  Linux-x86_64)  HOST_TAG="linux-x86_64" ;;
  *)
    echo "Error: Unsupported host platform ${UNAME_S}-${UNAME_M}" >&2
    exit 1
    ;;
esac

TOOLCHAIN="${NDK_DIR}/toolchains/llvm/prebuilt/${HOST_TAG}"
if [[ ! -d "${TOOLCHAIN}" && "${UNAME_S}" == "Darwin" && -d "${NDK_DIR}/toolchains/llvm/prebuilt/darwin-arm64" ]]; then
  TOOLCHAIN="${NDK_DIR}/toolchains/llvm/prebuilt/darwin-arm64"
fi

if [[ ! -d "${TOOLCHAIN}" ]]; then
  echo "Error: NDK LLVM toolchain not found under ${TOOLCHAIN}" >&2
  exit 1
fi

build_abi() {
  local abi="$1"
  local target_triple="$2"
  local cc="${TOOLCHAIN}/bin/${target_triple}${API_LEVEL}-clang"
  local out_dir="${OUT_BASE}/${abi}"
  local out_so="${out_dir}/libvitro_android.so"

  if [[ ! -x "${cc}" ]]; then
    echo "Error: NDK compiler not found at ${cc}" >&2
    exit 1
  fi

  mkdir -p "${out_dir}"
  echo "Building ${out_so} (${abi})..."
  "${cc}" -std=c11 -O2 -Wall -Wextra -Werror -fPIC -shared \
    -I"${C_SRC_DIR}" \
    "${C_SRC_DIR}/vitro_protocol.c" \
    "${SCRIPT_DIR}/android_driver.c" \
    -llog -landroid \
    -o "${out_so}"
}

build_abi "arm64-v8a" "aarch64-linux-android"
build_abi "x86_64" "x86_64-linux-android"

echo "Built Android NDK libraries successfully under ${OUT_BASE}."
