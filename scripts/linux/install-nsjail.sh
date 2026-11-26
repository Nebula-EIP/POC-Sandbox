#!/usr/bin/env bash
# Reproducible installer for google/nsjail on Linux (Debian/Ubuntu, Fedora, Arch).
# Supports both system-wide package dependency install (sudo) and rootless local builds
# into .bin/nsjail when sudo is unavailable on Fedora.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
INSTALL_DIR="${INSTALL_DIR:-${REPO_ROOT}/.bin}"
NSJAIL_REPO="${NSJAIL_REPO:-https://github.com/google/nsjail.git}"
NSJAIL_REF="${NSJAIL_REF:-master}"

if command -v nsjail >/dev/null 2>&1; then
    echo "[install-nsjail] nsjail is already available at: $(command -v nsjail)"
    exit 0
fi

if [[ -x "${INSTALL_DIR}/nsjail" ]]; then
    echo "[install-nsjail] nsjail is already built at: ${INSTALL_DIR}/nsjail"
    exit 0
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "[install-nsjail] Cloning ${NSJAIL_REPO} (${NSJAIL_REF})..."
git clone --depth 1 --branch "${NSJAIL_REF}" --recurse-submodules "${NSJAIL_REPO}" "${WORK_DIR}/nsjail"

EXTRA_ENV=()
EXTRA_DEFINES=""

if command -v apt-get >/dev/null 2>&1; then
    echo "[install-nsjail] Installing build dependencies via apt-get..."
    sudo apt-get update
    sudo apt-get install -y autoconf bison flex gcc g++ git libProtobuf-dev \
        libnl-route-3-dev libprotobuf-dev libtool make pkg-config protobuf-compiler
elif command -v dnf >/dev/null 2>&1; then
    if sudo -n true >/dev/null 2>&1; then
        echo "[install-nsjail] Installing build dependencies via dnf..."
        sudo dnf install -y gcc-c++ git make pkgconf-pkg-config bison flex \
            protobuf-compiler protobuf-devel libnl3-devel
    else
        echo "[install-nsjail] No passwordless sudo detected on Fedora; extracting build-only RPMs into user space..."
        mkdir -p "${WORK_DIR}/rpms" "${WORK_DIR}/sysroot"
        dnf download --arch x86_64 --destdir "${WORK_DIR}/rpms" \
            protobuf-compiler protobuf-devel abseil-cpp-devel libnl3-devel bison flex m4
        for rpm_file in "${WORK_DIR}/rpms"/*.rpm; do
            rpm2cpio "${rpm_file}" | (cd "${WORK_DIR}/sysroot" && cpio -idm --quiet)
        done
        sed -i "s|^prefix=/usr|prefix=${WORK_DIR}/sysroot/usr|g" "${WORK_DIR}/sysroot/usr/lib64/pkgconfig/"*.pc
        ln -sf /usr/lib64/libprotobuf.so.* /usr/lib64/libnl-3.so.* /usr/lib64/libnl-route-3.so.* \
            "${WORK_DIR}/sysroot/usr/lib64/"
        EXTRA_ENV=(
            "PATH=${WORK_DIR}/sysroot/usr/bin:${PATH}"
            "LD_LIBRARY_PATH=${WORK_DIR}/sysroot/usr/lib64"
            "PKG_CONFIG_PATH=${WORK_DIR}/sysroot/usr/lib64/pkgconfig"
            "LIBRARY_PATH=${WORK_DIR}/sysroot/usr/lib64"
            "BISON_PKGDATADIR=${WORK_DIR}/sysroot/usr/share/bison"
            "M4=${WORK_DIR}/sysroot/usr/bin/m4"
        )
        EXTRA_DEFINES="-I${WORK_DIR}/sysroot/usr/include -I${WORK_DIR}/sysroot/usr/include/libnl3 -L${WORK_DIR}/sysroot/usr/lib64"
    fi
elif command -v pacman >/dev/null 2>&1; then
    echo "[install-nsjail] Installing build dependencies via pacman..."
    sudo pacman -S --needed --noconfirm base-devel git protobuf libnl bison flex pkgconf
else
    echo "[install-nsjail] Unsupported distribution: install protoc, protobuf-dev, libnl-route-3-dev, bison, flex manually." >&2
    exit 1
fi

echo "[install-nsjail] Building nsjail..."
if [[ -n "${EXTRA_DEFINES}" ]]; then
    env "${EXTRA_ENV[@]}" make -C "${WORK_DIR}/nsjail" -j"$(nproc)" USER_DEFINES="${EXTRA_DEFINES}"
else
    make -C "${WORK_DIR}/nsjail" -j"$(nproc)"
fi

mkdir -p "${INSTALL_DIR}"
install -m 0755 "${WORK_DIR}/nsjail/nsjail" "${INSTALL_DIR}/nsjail"
echo "[install-nsjail] Installed nsjail binary to ${INSTALL_DIR}/nsjail"
