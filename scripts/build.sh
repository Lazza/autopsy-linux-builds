#!/usr/bin/env bash
# Build an Autopsy AppImage: compile Sleuth Kit, fetch official Autopsy ZIP,
# swap JNI/OpenJFX, strip Windows junk, bundle Temurin 21.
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
export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-${OPENJDK_MAJOR:-21}-openjdk-$(dpkg --print-architecture 2>/dev/null || echo amd64)}"
export PATH="${JAVA_HOME}/bin:${PATH}"

mkdir -p "${BUILD_ROOT}" "${OUT_DIR}"

log "=== Autopsy AppImage build (zip + Sleuth Kit) ==="
log "ARCH=${ARCH}"
log "AUTOPSY_VERSION=${AUTOPSY_VERSION}"
log "SLEUTHKIT_VERSION=${SLEUTHKIT_VERSION}"
log "OPENJDK_MAJOR=${OPENJDK_MAJOR}"
log "GLIBC_MAX=${GLIBC_MAX}"
log "BUILD_ROOT=${BUILD_ROOT}"
log "JAVA_HOME=${JAVA_HOME}"
log "glibc: $(ldd --version | head -1)"

START_EPOCH="$(date +%s)"
echo "${START_EPOCH}" > "${BUILD_ROOT}/build_start_epoch.txt"
date -u +"%Y-%m-%dT%H:%M:%SZ" | tee "${BUILD_ROOT}/build_start_utc.txt"

bash "${SCRIPT_DIR}/install-deps.sh"

export JAVA_HOME="/usr/lib/jvm/java-${OPENJDK_MAJOR:-21}-openjdk-$(dpkg --print-architecture)"
export PATH="${JAVA_HOME}/bin:${PATH}"

bash "${SCRIPT_DIR}/build-sleuthkit.sh"
export TSK_HOME
TSK_HOME="$(cat "${BUILD_ROOT}/tsk_home.txt")"
export TSK_HOME

bash "${SCRIPT_DIR}/fetch-autopsy-zip.sh"
AUTOPSY_DIST="$(cat "${BUILD_ROOT}/autopsy_dist.txt")"

export APPDIR="${BUILD_ROOT}/AppDir"
rm -rf "${APPDIR}"
mkdir -p "${APPDIR}"
log "Copying Autopsy ZIP contents into AppDir"
cp -a "${AUTOPSY_DIST}/." "${APPDIR}/"

# Free multi-GB trees now that AppDir holds the zip + jars are installed.
# Keep /usr/local installs (libtsk / JNI) and BUILD_ROOT/jars for swap-libs.
log "Pruning Sleuth Kit source and Autopsy zip unpack to reclaim disk"
rm -rf "${BUILD_ROOT}/src" \
       "${BUILD_ROOT}/autopsy-zip" \
       "${BUILD_ROOT}/cache/autopsy-"*.zip 2>/dev/null || true
df -h "${BUILD_ROOT}" 2>/dev/null || df -h || true

bash "${SCRIPT_DIR}/swap-libs.sh"
python3 "${SCRIPT_DIR}/patch-ingest-defaults.py" \
  "${APPDIR}/autopsy/modules/org-sleuthkit-autopsy-core.jar"
bash "${SCRIPT_DIR}/strip-windows.sh"
bash "${SCRIPT_DIR}/bundle-runtime.sh"

# Drop downloaded JDK caches after they are copied into AppDir.
rm -rf "${BUILD_ROOT}/cache" || true

bash "${SCRIPT_DIR}/check-glibc.sh"
bash "${SCRIPT_DIR}/package-appimage.sh"

END_EPOCH="$(date +%s)"
echo "${END_EPOCH}" > "${BUILD_ROOT}/build_end_epoch.txt"
date -u +"%Y-%m-%dT%H:%M:%SZ" | tee "${BUILD_ROOT}/build_end_utc.txt"
ELAPSED=$((END_EPOCH - START_EPOCH))
echo "${ELAPSED}" > "${BUILD_ROOT}/build_elapsed_seconds.txt"
log "Build finished in ${ELAPSED}s ($((ELAPSED / 60))m $((ELAPSED % 60))s)"

APPIMAGE_PATH="$(cat "${BUILD_ROOT}/appimage_path.txt")"
log "Artifact: ${APPIMAGE_PATH}"

# Basic post-package checks (avoid --appimage-extract: it doubles disk use ~1GB+)
file "${APPIMAGE_PATH}"
export APPIMAGE_EXTRACT_AND_RUN=1
if "${APPDIR}/jre/bin/java" -version; then
  log "Bundled java -version OK"
fi
file "${APPIMAGE_PATH}" | grep -qi appimage
rm -rf "${APPDIR}" || true
df -h || true

log "=== SUCCESS: ${APPIMAGE_PATH} ==="
