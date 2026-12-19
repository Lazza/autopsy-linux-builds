#!/usr/bin/env bash
# Replace zip Sleuth Kit jars with source-built jars; ensure JNI path;
# on arm64 replace OpenJFX linux jars with linux-aarch64.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
ARCH="${ARCH:-$(detect_arch)}"
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
APPDIR="${APPDIR:?APPDIR must be set}"

EXT_DIR="${APPDIR}/autopsy/modules/ext"
mkdir -p "${EXT_DIR}"

SK_JAR="${BUILD_ROOT}/jars/sleuthkit-${SLEUTHKIT_VERSION}.jar"
CASEUCO_JAR="${BUILD_ROOT}/jars/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar"

if [[ ! -f "${SK_JAR}" ]]; then
  echo "ERROR: missing source-built ${SK_JAR}" >&2
  exit 1
fi

log "Swapping Sleuth Kit jar into AppDir"
# Remove any versioned sleuthkit jars from the zip, then install ours.
rm -f "${EXT_DIR}"/sleuthkit-*.jar
cp -f "${SK_JAR}" "${EXT_DIR}/sleuthkit-${SLEUTHKIT_VERSION}.jar"
if [[ -f "${CASEUCO_JAR}" ]]; then
  cp -f "${CASEUCO_JAR}" "${EXT_DIR}/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar"
fi

# Confirm JNI for this arch is inside the jar.
case "${ARCH}" in
  amd64) jni_path="NATIVELIBS/amd64/linux/libtsk_jni.so" ;;
  arm64) jni_path="NATIVELIBS/aarch64/linux/libtsk_jni.so" ;;
esac
if ! jar tf "${EXT_DIR}/sleuthkit-${SLEUTHKIT_VERSION}.jar" | grep -q "${jni_path}"; then
  echo "ERROR: swapped jar missing ${jni_path}" >&2
  jar tf "${EXT_DIR}/sleuthkit-${SLEUTHKIT_VERSION}.jar" | grep NATIVELIBS || true
  exit 1
fi
log "JNI present: ${jni_path}"

# Keep / verify class major on the jar we built (Java 21 → 65).
check_jar_class_major "${EXT_DIR}/sleuthkit-${SLEUTHKIT_VERSION}.jar" "${OPENJDK_CLASS_MAJOR:-65}"
if [[ -f "${EXT_DIR}/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar" ]]; then
  check_jar_class_major "${EXT_DIR}/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar" "52,61,65"
fi

# OpenJFX: zip ships linux (x86_64) classifiers. On arm64, replace with aarch64.
JFX_CLASSIFIER="$(openjfx_classifier "${ARCH}")"
CACHE="${BUILD_ROOT}/cache"
mkdir -p "${CACHE}"

download() {
  local url="$1"
  local out="$2"
  if [[ -f "${out}" ]]; then
    return 0
  fi
  log "Downloading ${url}"
  curl -fsSL -o "${out}.partial" "${url}"
  mv "${out}.partial" "${out}"
}

if [[ "${ARCH}" == "arm64" ]]; then
  log "Replacing OpenJFX linux jars with ${JFX_CLASSIFIER}"
  JFX_MODULES=(base controls fxml graphics media swing web)
  MAVEN_BASE="https://repo1.maven.org/maven2/org/openjfx"
  for mod in "${JFX_MODULES[@]}"; do
    native="javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-${JFX_CLASSIFIER}.jar"
    native_url="${MAVEN_BASE}/javafx-${mod}/${OPENJFX_ARTIFACT_VERSION}/${native}"
    download "${native_url}" "${CACHE}/${native}"
    # Drop wrong-arch classifier from the zip; keep plain jars.
    rm -f "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-linux.jar"
    cp -f "${CACHE}/${native}" "${EXT_DIR}/${native}"
  done

  # Spot-check libglass.so arch
  GRAPHICS_NATIVE="${CACHE}/javafx-graphics-${OPENJFX_ARTIFACT_VERSION}-${JFX_CLASSIFIER}.jar"
  TMP_SO="$(mktemp -d)"
  unzip -qo "${GRAPHICS_NATIVE}" -d "${TMP_SO}" "libglass.so" 2>/dev/null \
    || unzip -qo "${GRAPHICS_NATIVE}" -d "${TMP_SO}" "**/libglass.so" 2>/dev/null \
    || true
  SO_FILE="$(find "${TMP_SO}" -name "libglass.so" -print -quit 2>/dev/null || true)"
  if [[ -n "${SO_FILE}" ]]; then
    SO_FILE_OUT="$(file "${SO_FILE}")"
    echo "${SO_FILE_OUT}"
    if ! elf_matches_arch "${SO_FILE_OUT}" "${ARCH}"; then
      echo "ERROR: OpenJFX libglass.so does not match ARCH=${ARCH}" >&2
      echo "${SO_FILE_OUT}" >&2
      rm -rf "${TMP_SO}"
      exit 1
    fi
    log "OpenJFX libglass.so matches ARCH=${ARCH} ($(elf_machine "${ARCH}"))"
  fi
  rm -rf "${TMP_SO}"
else
  log "amd64: keeping zip OpenJFX linux classifier jars"
fi

# Drop Windows/mac OpenJFX classifier jars regardless of arch.
rm -f "${EXT_DIR}"/javafx-*-win.jar "${EXT_DIR}"/javafx-*-mac.jar \
      "${EXT_DIR}"/javafx-*-mac-aarch64.jar 2>/dev/null || true

chmod a+x "${APPDIR}/bin/autopsy" || true
chmod -R a+x "${APPDIR}/autopsy/solr/bin" 2>/dev/null || true
chmod a+x "${APPDIR}/autopsy/markmckinnon/"* 2>/dev/null || true

log "Library swap complete"
