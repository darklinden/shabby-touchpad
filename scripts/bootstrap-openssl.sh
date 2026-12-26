#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="4.1.1"
TARBALL="openssl-${VERSION}.tar.gz"
DOWNLOAD_DIR="${ROOT}/tmp/downloads"
BUILD_DIR="${ROOT}/tmp/build/openssl"
VENDOR_DIR="${ROOT}/vendor/openssl"
URL="https://github.com/openssl/openssl/releases/download/openssl-${VERSION}/${TARBALL}"
SHA256="cb6a1080edd2f71fd0cf785d57df479fe67998aa166151f407cb50e50db8fc62"
JOBS="$(sysctl -n hw.ncpu)"

mkdir -p "${DOWNLOAD_DIR}" "${BUILD_DIR}"

if [[ ! -f "${DOWNLOAD_DIR}/${TARBALL}" ]]; then
  curl -L --fail --silent --show-error -o "${DOWNLOAD_DIR}/${TARBALL}" "${URL}"
fi

ACTUAL="$(shasum -a 256 "${DOWNLOAD_DIR}/${TARBALL}" | awk '{print $1}')"
if [[ "${ACTUAL}" != "${SHA256}" ]]; then
  echo "OpenSSL source checksum mismatch" >&2
  exit 1
fi

if [[ ! -d "${BUILD_DIR}/source/Configure" && ! -f "${BUILD_DIR}/source/Configure" ]]; then
  mkdir -p "${BUILD_DIR}/source"
  tar -xzf "${DOWNLOAD_DIR}/${TARBALL}" -C "${BUILD_DIR}/source" --strip-components=1
fi

if [[ -f "${VENDOR_DIR}/OpenSSL.xcframework/Info.plist" ]]; then
  echo "OpenSSL ${VERSION} XCFramework already present at ${VENDOR_DIR}/OpenSSL.xcframework"
  exit 0
fi

COMMON_OPTIONS=(no-shared no-tests no-docs no-apps no-dso no-ui-console no-module)

build_slice() {
  local target="$1"
  local out="${BUILD_DIR}/${target}"
  local install="${BUILD_DIR}/install-${target}"
  if [[ ! -f "${install}/lib/libssl.a" || ! -f "${install}/lib/libcrypto.a" ]]; then
    mkdir -p "${out}"
    (
      cd "${out}"
      "${BUILD_DIR}/source/Configure" "${target}" "${COMMON_OPTIONS[@]}" \
        --prefix="${install}" --openssldir="${install}/ssl" >/dev/null
      make -j"${JOBS}" build_libs >/dev/null
      make install_dev >/dev/null
    )
  fi
  echo "Built OpenSSL ${VERSION} for ${target}"
}

build_slice darwin64-arm64-cc
build_slice ios64-xcrun
build_slice iossimulator-arm64-xcrun

mkdir -p "${VENDOR_DIR}/slices"

for target in darwin64-arm64-cc ios64-xcrun iossimulator-arm64-xcrun; do
  mkdir -p "${VENDOR_DIR}/slices/${target}"
  cp "${BUILD_DIR}/install-${target}/lib/libssl.a" "${VENDOR_DIR}/slices/${target}/libssl.a"
  cp "${BUILD_DIR}/install-${target}/lib/libcrypto.a" "${VENDOR_DIR}/slices/${target}/libcrypto.a"
  mkdir -p "${VENDOR_DIR}/slices/${target}/include"
  cp -R "${BUILD_DIR}/install-${target}/include/openssl" "${VENDOR_DIR}/slices/${target}/include/openssl"
  /usr/bin/libtool -static -no_warning_for_no_symbols \
    -o "${VENDOR_DIR}/slices/${target}/libOpenSSL.a" \
    "${VENDOR_DIR}/slices/${target}/libssl.a" \
    "${VENDOR_DIR}/slices/${target}/libcrypto.a"
done

xcodebuild -create-xcframework \
  -library "${VENDOR_DIR}/slices/darwin64-arm64-cc/libOpenSSL.a" \
  -headers "${VENDOR_DIR}/slices/darwin64-arm64-cc/include" \
  -library "${VENDOR_DIR}/slices/ios64-xcrun/libOpenSSL.a" \
  -headers "${VENDOR_DIR}/slices/ios64-xcrun/include" \
  -library "${VENDOR_DIR}/slices/iossimulator-arm64-xcrun/libOpenSSL.a" \
  -headers "${VENDOR_DIR}/slices/iossimulator-arm64-xcrun/include" \
  -output "${VENDOR_DIR}/OpenSSL.xcframework"

echo "OpenSSL ${VERSION} ready at ${VENDOR_DIR}/OpenSSL.xcframework"
