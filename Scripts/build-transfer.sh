#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
workspace="$(cd "${1:?Geef een tijdelijke buildmap}" && pwd)"
tls_version=3.6.6
tls_archive="$workspace/mbedtls-$tls_version.tar.bz2"
tls_prefix="$workspace/mbedtls-install"
if [[ ! -f "$tls_archive" ]]; then
    curl -fsSL "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$tls_version/mbedtls-$tls_version.tar.bz2" -o "$tls_archive.part"
    mv "$tls_archive.part" "$tls_archive"
fi
printf '%s  %s\n' 8fb65fae8dcae5840f793c0a334860a411f884cc537ea290ce1c52bb64ca007a "$tls_archive" | shasum -a 256 -c
tar -xf "$tls_archive" -C "$workspace"
cmake -S "$workspace/mbedtls-$tls_version" -B "$workspace/mbedtls-ios" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$tls_prefix" -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF
cmake --build "$workspace/mbedtls-ios" --parallel 6
cmake --install "$workspace/mbedtls-ios"
version=8.24.0
archive="$workspace/curl-$version.tar.xz"
stage="$project/TransferBuild"
if [[ ! -f "$archive" ]]; then
    curl -fsSL "https://curl.se/download/curl-$version.tar.xz" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
printf '%s  %s\n' fc2186817a3966cc99567da5d7284bcd5ed0538d654a634f666ebeeeebe4b174 "$archive" | shasum -a 256 -c
tar -xf "$archive" -C "$workspace"
cmake -S "$workspace/curl-$version" -B "$workspace/curl-ios" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$workspace/curl-install" \
    -DCMAKE_IGNORE_PREFIX_PATH='/opt/homebrew;/opt/local;/usr/local' \
    -DCURL_USE_OPENSSL=OFF -DCURL_USE_MBEDTLS=ON -DMBEDTLS_INCLUDE_DIR="$tls_prefix/include" \
    -DMBEDTLS_LIBRARY="$tls_prefix/lib/libmbedtls.a" -DMBEDX509_LIBRARY="$tls_prefix/lib/libmbedx509.a" \
    -DMBEDCRYPTO_LIBRARY="$tls_prefix/lib/libmbedcrypto.a" \
    -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF \
    -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DCURL_ZSTD=OFF -DCURL_BROTLI=OFF \
    -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON
cmake --build "$workspace/curl-ios" --parallel 6
cmake --install "$workspace/curl-ios"
mkdir -p "$stage/include" "$stage/lib"
cp -R "$workspace/curl-install/include/curl" "$stage/include/"
cp -R "$tls_prefix/include/mbedtls" "$tls_prefix/include/psa" "$stage/include/"
cp "$workspace/curl-install/lib/libcurl.a" "$tls_prefix/lib/"libmbed*.a "$stage/lib/"
cp "$workspace/mbedtls-$tls_version/LICENSE" "$stage/MBEDTLS-LICENSE.txt"
cp "$workspace/curl-$version/COPYING" "$stage/CURL-LICENSE.txt"
cat > "$stage/Local.xcconfig" <<'CONFIG'
PRINTLAN_FTPS_CFLAGS = -DPRINTLAN_FTPS=1
PRINTLAN_FTPS_HEADERS = "$(SRCROOT)/TransferBuild/include"
PRINTLAN_FTPS_LIBRARIES = "$(SRCROOT)/TransferBuild/lib"
PRINTLAN_FTPS_LDFLAGS = -lcurl -lmbedtls -lmbedx509 -lmbedcrypto -lz -framework SystemConfiguration -framework Security
CONFIG
