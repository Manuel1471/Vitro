#!/usr/bin/env bash
set -euo pipefail

# Vitro Offline Android ERTS Cross-Compilation & Bundling Script
#
# Cross-compiles Erlang/OTP ERTS shared libraries for Android NDK targets
# (`arm64-v8a` and `x86_64`) with `--enable-builtin-zlib` and bundles the
# resulting ERTS shared libs, `libvitro_android.so`, `erts_config.args`, and
# an optional Elixir release into `<Name>-android/` Gradle/NDK layout.
#
# Usage:
#   ./c_src/android/embed_erts_android.sh [options]
#
# Options:
#   --otp-src DIR          Path to Erlang/OTP source tree (or set OTP_SRC)
#   --output DIR           Target Android project directory (default: _build/vitro_mobile/VitroApp-android)
#   --release-dir DIR      Optional Elixir `mix release` directory to stage into src/main/assets/release
#   --abis "ABI1 ABI2"     Space-separated ABIs (default: "arm64-v8a x86_64")
#   --api-level LEVEL      Android NDK API level (default: 24)
#   --jobs N               Parallel make jobs (default: nproc/sysctl hw.ncpu)
#   --dry-run              Print planned configure/build/bundle steps without executing
#   -h, --help             Show this help text
#
# Environment Variables:
#   ANDROID_NDK_HOME / ANDROID_NDK_ROOT / NDK_HOME, OTP_SRC, OUT_DIR,
#   RELEASE_DIR, ANDROID_ABIS, ANDROID_API_LEVEL, JOBS, DRY_RUN

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C_SRC_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOT_DIR="$(cd "${C_SRC_DIR}/.." && pwd)"

OTP_SRC="${OTP_SRC:-}"
OUT_DIR="${OUT_DIR:-${ROOT_DIR}/_build/vitro_mobile/VitroApp-android}"
RELEASE_DIR="${RELEASE_DIR:-}"
ANDROID_ABIS="${ANDROID_ABIS:-arm64-v8a x86_64}"
API_LEVEL="${ANDROID_API_LEVEL:-24}"
DRY_RUN="${DRY_RUN:-0}"

if [[ -z "${JOBS:-}" ]]; then
  if command -v nproc >/dev/null 2>&1; then
    JOBS="$(nproc 2>/dev/null || echo 4)"
  elif command -v sysctl >/dev/null 2>&1; then
    JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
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
    --abis)
      ANDROID_ABIS="$2"
      shift 2
      ;;
    --api-level)
      API_LEVEL="$2"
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

NDK_DIR="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-${NDK_HOME:-}}}"
if [[ -z "${NDK_DIR}" || ! -d "${NDK_DIR}" ]]; then
  if [[ "${DRY_RUN}" == "1" ]]; then
    NDK_DIR="<ANDROID_NDK_HOME>"
  else
    echo "Error: ANDROID_NDK_HOME or ANDROID_NDK_ROOT must point to an installed Android NDK." >&2
    exit 1
  fi
fi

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
if [[ "${DRY_RUN}" != "1" ]]; then
  if [[ ! -d "${TOOLCHAIN}" && "${UNAME_S}" == "Darwin" && -d "${NDK_DIR}/toolchains/llvm/prebuilt/darwin-arm64" ]]; then
    TOOLCHAIN="${NDK_DIR}/toolchains/llvm/prebuilt/darwin-arm64"
  fi

  if [[ ! -d "${TOOLCHAIN}" ]]; then
    echo "Error: NDK LLVM toolchain not found under ${TOOLCHAIN}" >&2
    exit 1
  fi
fi

if [[ -z "${OTP_SRC}" || ! -d "${OTP_SRC}" ]]; then
  if [[ "${DRY_RUN}" == "1" ]]; then
    OTP_SRC="<OTP_SRC>"
  else
    echo "Error: --otp-src / OTP_SRC must point to an extracted Erlang/OTP source directory." >&2
    exit 1
  fi
fi

abi_to_triple() {
  case "$1" in
    arm64-v8a) echo "aarch64-linux-android" ;;
    x86_64)    echo "x86_64-linux-android" ;;
    *)
      echo "Error: Unsupported Android ABI '$1' (expected arm64-v8a or x86_64)." >&2
      exit 1
      ;;
  esac
}

echo "Vitro Android ERTS Embedder:"
echo "  NDK:       ${NDK_DIR}"
echo "  Toolchain: ${TOOLCHAIN}"
echo "  API Level: ${API_LEVEL}"
echo "  ABIs:      ${ANDROID_ABIS}"
echo "  Output:    ${OUT_DIR}"
echo "  OTP_SRC:   ${OTP_SRC}"

for abi in ${ANDROID_ABIS}; do
  triple="$(abi_to_triple "${abi}")"
  cc_bin="${TOOLCHAIN}/bin/${triple}${API_LEVEL}-clang"
  cxx_bin="${TOOLCHAIN}/bin/${triple}${API_LEVEL}-clang++"
  ar_bin="${TOOLCHAIN}/bin/llvm-ar"
  ranlib_bin="${TOOLCHAIN}/bin/llvm-ranlib"
  strip_bin="${TOOLCHAIN}/bin/llvm-strip"

  build_work_dir="${ROOT_DIR}/_build/erts_android/${abi}"
  install_prefix="${build_work_dir}/install"
  jni_dir="${OUT_DIR}/src/main/jniLibs/${abi}"

  configure_args=(
    "--host=${triple}"
    "--enable-builtin-zlib"
    "--disable-jit"
    "--enable-shared"
    "--without-termcap"
    "--without-javac"
    "--without-odbc"
    "--without-wx"
    "--without-observer"
    "--without-debugger"
    "--without-et"
    "--prefix=${install_prefix}"
    "erl_xcomp_sysroot=${TOOLCHAIN}/sysroot"
  )

  if [[ "${DRY_RUN}" == "1" ]]; then
    echo "[dry-run] (${abi}) mkdir -p \"${build_work_dir}\" \"${jni_dir}\" \"${OUT_DIR}/src/main/assets/release\""
    echo "[dry-run] (${abi}) (cd \"${OTP_SRC}\" && CC=\"${cc_bin}\" CXX=\"${cxx_bin}\" AR=\"${ar_bin}\" RANLIB=\"${ranlib_bin}\" ./configure ${configure_args[*]})"
    echo "[dry-run] (${abi}) make -C \"${OTP_SRC}\" -j\"${JOBS}\" && make -C \"${OTP_SRC}\" install"
    echo "[dry-run] (${abi}) copy shared ERTS libs + libvitro_android.so -> \"${jni_dir}/\""
    continue
  fi

  if [[ ! -x "${cc_bin}" ]]; then
    echo "Error: NDK compiler not found at ${cc_bin}" >&2
    exit 1
  fi

  if [[ ! -x "${OTP_SRC}/configure" ]]; then
    echo "Error: ${OTP_SRC}/configure not found or not executable." >&2
    exit 1
  fi

  build_triplet=""
  if [[ -x "${OTP_SRC}/erts/autoconf/config.guess" ]]; then
    build_triplet="$("${OTP_SRC}/erts/autoconf/config.guess")"
  fi

  mkdir -p "${build_work_dir}" "${jni_dir}" "${OUT_DIR}/src/main/assets/release"

  (
    cd "${OTP_SRC}"
    export CC="${cc_bin}"
    export CXX="${cxx_bin}"
    export AR="${ar_bin}"
    export RANLIB="${ranlib_bin}"
    export STRIP="${strip_bin}"
    export CFLAGS="-O2 -fPIC -DANDROID"
    export CXXFLAGS="-O2 -fPIC -DANDROID"
    export LDFLAGS="-llog -landroid"

    if [[ -n "${build_triplet}" ]]; then
      ./configure "--build=${build_triplet}" "${configure_args[@]}"
    else
      ./configure "${configure_args[@]}"
    fi

    make -j"${JOBS}"
    make install
  )

  # Stage ERTS shared libraries into src/main/jniLibs/<abi>/
  while IFS= read -r -d '' so_file; do
    cp "${so_file}" "${jni_dir}/"
  done < <(find "${install_prefix}" -type f -name "*.so" -print0)

  # Ensure libvitro_android.so is built and bundled
  vitro_so="${ROOT_DIR}/priv/android/${abi}/libvitro_android.so"
  if [[ ! -f "${vitro_so}" ]]; then
    ANDROID_API_LEVEL="${API_LEVEL}" bash "${SCRIPT_DIR}/build_android.sh"
  fi
  if [[ -f "${vitro_so}" ]]; then
    cp "${vitro_so}" "${jni_dir}/libvitro_android.so"
  fi
done

if [[ "${DRY_RUN}" == "1" ]]; then
  echo "[dry-run] write \"${OUT_DIR}/erts_config.args\""
  if [[ -n "${RELEASE_DIR}" ]]; then
    echo "[dry-run] copy \"${RELEASE_DIR}\" -> \"${OUT_DIR}/src/main/assets/release/\""
  fi
  exit 0
fi

if [[ ! -f "${OUT_DIR}/erts_config.args" ]]; then
  cat > "${OUT_DIR}/erts_config.args" <<EOF
# Vitro Offline Android ERTS Configuration
+S 2:2 +SDcpu 1:1 +SDio 1 +sbwt none +sbwtdcpu none +sbwtdio none +MMscs 8 +MHlmbcs 128 +MBlmbcs 128 +MBas aobf +MEas aobf
EOF
fi

if [[ -n "${RELEASE_DIR}" ]]; then
  if [[ ! -d "${RELEASE_DIR}" ]]; then
    echo "Error: --release-dir '${RELEASE_DIR}' does not exist." >&2
    exit 1
  fi
  mkdir -p "${OUT_DIR}/src/main/assets/release"
  cp -R "${RELEASE_DIR}/." "${OUT_DIR}/src/main/assets/release/"
fi

echo "Embedded Android ERTS shared libraries into ${OUT_DIR} successfully."
