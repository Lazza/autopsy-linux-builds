#!/usr/bin/env bash
# Single entry point for building an Autopsy AppImage on the current architecture.
# Adapts for amd64 and arm64; run inside ubuntu:22.04 (glibc 2.35) as root.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions

export ARCH="${ARCH:-$(detect_arch)}"
export BUILD_ROOT="${BUILD_ROOT:-/build}"
export OUT_DIR="${OUT_DIR:-${BUILD_ROOT}/out}"
export APPIMAGE_EXTRACT_AND_RUN="${APPIMAGE_EXTRACT_AND_RUN:-1}"
export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-17-openjdk-$(dpkg --print-architecture 2>/dev/null || echo amd64)}"
export PATH="${JAVA_HOME}/bin:${PATH}"

mkdir -p "${BUILD_ROOT}" "${OUT_DIR}"

log "=== Autopsy AppImage build ==="
log "ARCH=${ARCH}"
log "AUTOPSY_VERSION=${AUTOPSY_VERSION}"
log "SLEUTHKIT_VERSION=${SLEUTHKIT_VERSION}"
log "GLIBC_MAX=${GLIBC_MAX}"
log "BUILD_ROOT=${BUILD_ROOT}"
log "JAVA_HOME=${JAVA_HOME}"
log "glibc: $(ldd --version | head -1)"

START_EPOCH="$(date +%s)"
echo "${START_EPOCH}" > "${BUILD_ROOT}/build_start_epoch.txt"
date -u +"%Y-%m-%dT%H:%M:%SZ" | tee "${BUILD_ROOT}/build_start_utc.txt"

# 1. Dependencies
bash "${SCRIPT_DIR}/install-deps.sh"

# Re-resolve JAVA_HOME after package install
export JAVA_HOME="/usr/lib/jvm/java-17-openjdk-$(dpkg --print-architecture)"
export PATH="${JAVA_HOME}/bin:${PATH}"

# 2. Sleuth Kit
bash "${SCRIPT_DIR}/build-sleuthkit.sh"
export TSK_HOME
TSK_HOME="$(cat "${BUILD_ROOT}/tsk_home.txt")"
export TSK_HOME

# 3. Autopsy
bash "${SCRIPT_DIR}/build-autopsy.sh"
AUTOPSY_DIST="$(cat "${BUILD_ROOT}/autopsy_dist.txt")"

# 4. Assemble AppDir from Autopsy dist
export APPDIR="${BUILD_ROOT}/AppDir"
rm -rf "${APPDIR}"
mkdir -p "${APPDIR}"
log "Copying Autopsy dist into AppDir"
cp -a "${AUTOPSY_DIST}/." "${APPDIR}/"

# 5. Bundle OpenJDK + OpenJFX + native libs
bash "${SCRIPT_DIR}/bundle-runtime.sh"

# 6. glibc audit before packaging
bash "${SCRIPT_DIR}/check-glibc.sh"

# 7. Package AppImage
bash "${SCRIPT_DIR}/package-appimage.sh"

END_EPOCH="$(date +%s)"
echo "${END_EPOCH}" > "${BUILD_ROOT}/build_end_epoch.txt"
date -u +"%Y-%m-%dT%H:%M:%SZ" | tee "${BUILD_ROOT}/build_end_utc.txt"
ELAPSED=$((END_EPOCH - START_EPOCH))
echo "${ELAPSED}" > "${BUILD_ROOT}/build_elapsed_seconds.txt"
log "Build finished in ${ELAPSED}s ($((ELAPSED / 60))m $((ELAPSED % 60))s)"

APPIMAGE_PATH="$(cat "${BUILD_ROOT}/appimage_path.txt")"
log "Artifact: ${APPIMAGE_PATH}"

# Basic post-package checks
file "${APPIMAGE_PATH}"
# Extract-and-run smoke: java -version via AppDir, and AppImage --appimage-help / extract
export APPIMAGE_EXTRACT_AND_RUN=1
if "${APPDIR}/jre/bin/java" -version; then
  log "Bundled java -version OK"
fi

# Confirm AppImage can extract (valid type-2 AppImage)
SMOKE_DIR="${BUILD_ROOT}/smoke"
rm -rf "${SMOKE_DIR}"
mkdir -p "${SMOKE_DIR}"
(
  cd "${SMOKE_DIR}"
  # Prefer extract; fall back to file magic check
  if "${APPIMAGE_PATH}" --appimage-extract >/dev/null 2>&1; then
    log "AppImage --appimage-extract succeeded"
    test -x squashfs-root/AppRun
    test -x squashfs-root/jre/bin/java
    squashfs-root/jre/bin/java -version
  else
    log "WARNING: --appimage-extract failed; checking file magic only"
    file "${APPIMAGE_PATH}" | grep -qi appimage
  fi
)

log "=== SUCCESS: ${APPIMAGE_PATH} ==="
