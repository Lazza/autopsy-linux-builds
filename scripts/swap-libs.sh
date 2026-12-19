#!/usr/bin/env bash
# Replace zip Sleuth Kit jars with source-built jars; ensure JNI path;
# on arm64 install aarch64 OpenJFX natives under Autopsy ea2-linux jar names;
# install 7-Zip-JBinding 23.01-2.2 under the classpath names Autopsy loads.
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

# OpenJFX: the official ZIP ships Autopsy/Ivy names with '+' stripped from the
# Maven revision (17.0.14-ea+2 -> 17.0.14-ea2). CoreLibs Class-Path loads
# javafx-<module>-17.0.14-ea2-linux.jar. On arm64, put aarch64 natives in
# those same filenames. Do not leave the x86-64 ea2-linux jars, and do not
# install unused Maven ea+2 names that Autopsy never opens.
JFX_CLASSIFIER="$(openjfx_classifier "${ARCH}")"
OPENJFX_AUTOPSY_VERSION="${OPENJFX_ARTIFACT_VERSION//+/}"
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

# Inspect the graphics jar Autopsy actually loads. Fail if libglass.so is
# missing or is not built for ARCH.
check_classpath_libglass() {
  local jar="$1"
  local tmp so_file so_out
  if [[ ! -f "${jar}" ]]; then
    echo "ERROR: Autopsy classpath jar missing: ${jar}" >&2
    exit 1
  fi
  tmp="$(mktemp -d)"
  unzip -qo "${jar}" -d "${tmp}" "libglass.so" 2>/dev/null \
    || unzip -qo "${jar}" -d "${tmp}" "**/libglass.so" 2>/dev/null \
    || true
  so_file="$(find "${tmp}" -name "libglass.so" -print -quit 2>/dev/null || true)"
  if [[ -z "${so_file}" ]]; then
    echo "ERROR: ${jar} has no libglass.so" >&2
    unzip -l "${jar}" | sed -n '1,40p' >&2 || true
    rm -rf "${tmp}"
    exit 1
  fi
  so_out="$(file "${so_file}")"
  echo "${so_out}"
  if ! elf_matches_arch "${so_out}" "${ARCH}"; then
    echo "ERROR: ${jar} libglass.so does not match ARCH=${ARCH}" >&2
    echo "${so_out}" >&2
    rm -rf "${tmp}"
    exit 1
  fi
  rm -rf "${tmp}"
  log "Classpath $(basename "${jar}") libglass.so matches ARCH=${ARCH} ($(elf_machine "${ARCH}"))"
}

JFX_MODULES=(base controls fxml graphics media swing web)
if [[ "${ARCH}" == "arm64" ]]; then
  log "Installing aarch64 OpenJFX natives as ${OPENJFX_AUTOPSY_VERSION}-linux jars"
  MAVEN_BASE="https://repo1.maven.org/maven2/org/openjfx"
  for mod in "${JFX_MODULES[@]}"; do
    native="javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-${JFX_CLASSIFIER}.jar"
    native_url="${MAVEN_BASE}/javafx-${mod}/${OPENJFX_ARTIFACT_VERSION}/${native}"
    dest="${EXT_DIR}/javafx-${mod}-${OPENJFX_AUTOPSY_VERSION}-linux.jar"
    download "${native_url}" "${CACHE}/${native}"
    # Replace the ZIP's x86-64 classpath jar. Drop unused Maven-named copies.
    rm -f "${dest}" \
      "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-linux.jar" \
      "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-${JFX_CLASSIFIER}.jar" \
      "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}.jar"
    cp -f "${CACHE}/${native}" "${dest}"
    if [[ ! -f "${dest}" ]]; then
      echo "ERROR: failed to install ${dest}" >&2
      exit 1
    fi
  done
else
  log "amd64: keeping zip OpenJFX linux classifier jars"
fi

check_classpath_libglass "${EXT_DIR}/javafx-graphics-${OPENJFX_AUTOPSY_VERSION}-linux.jar"

# Drop Windows/mac OpenJFX classifier jars regardless of arch.
rm -f "${EXT_DIR}"/javafx-*-win.jar "${EXT_DIR}"/javafx-*-mac.jar \
      "${EXT_DIR}"/javafx-*-mac-aarch64.jar 2>/dev/null || true

# 7-Zip-JBinding: Autopsy loads ext/sevenzipjbinding.jar and
# ext/sevenzipjbinding-AllPlatforms.jar. The ZIP ships 9.20, which has no
# aarch64 native. Both architectures get the 23.01-2.2 pair under those
# same classpath names. 23.01 maps os.arch=amd64 to Linux-amd64 and
# os.arch=aarch64 to Linux-arm64.
SZ_JAVA_JAR="${EXT_DIR}/sevenzipjbinding.jar"
SZ_PLATFORM_JAR="${EXT_DIR}/sevenzipjbinding-AllPlatforms.jar"
SZ_JAVA_SRC="sevenzipjbinding-${SEVENZIPJBINDING_VERSION}.jar"
SZ_PLATFORM_SRC="sevenzipjbinding-all-platforms-${SEVENZIPJBINDING_VERSION}.jar"
SZ_MAVEN="https://repo1.maven.org/maven2/net/sf/sevenzipjbinding"
download "${SZ_MAVEN}/sevenzipjbinding/${SEVENZIPJBINDING_VERSION}/${SZ_JAVA_SRC}" "${CACHE}/${SZ_JAVA_SRC}"
download "${SZ_MAVEN}/sevenzipjbinding-all-platforms/${SEVENZIPJBINDING_VERSION}/${SZ_PLATFORM_SRC}" "${CACHE}/${SZ_PLATFORM_SRC}"
echo "${SEVENZIPJBINDING_JAVA_SHA256}  ${CACHE}/${SZ_JAVA_SRC}" | sha256sum -c
echo "${SEVENZIPJBINDING_ALLPLATFORMS_SHA256}  ${CACHE}/${SZ_PLATFORM_SRC}" | sha256sum -c
cp -f "${CACHE}/${SZ_JAVA_SRC}" "${SZ_JAVA_JAR}"
cp -f "${CACHE}/${SZ_PLATFORM_SRC}" "${SZ_PLATFORM_JAR}"
if ! unzip -p "${SZ_JAVA_JAR}" META-INF/MANIFEST.MF | grep -q "Implementation-Version: ${SEVENZIPJBINDING_VERSION}"; then
  echo "ERROR: ${SZ_JAVA_JAR} is not 7-Zip-JBinding ${SEVENZIPJBINDING_VERSION}" >&2
  exit 1
fi
log "Installed 7-Zip-JBinding ${SEVENZIPJBINDING_VERSION} as $(basename "${SZ_JAVA_JAR}") and $(basename "${SZ_PLATFORM_JAR}")"

check_sevenzip_native() {
  local jar="$1"
  local member="$2"
  local tmp so_file so_out
  tmp="$(mktemp -d)"
  if ! unzip -qo "${jar}" "${member}" -d "${tmp}"; then
    echo "ERROR: ${jar} is missing ${member}" >&2
    unzip -l "${jar}" | sed -n '1,40p' >&2 || true
    rm -rf "${tmp}"
    exit 1
  fi
  so_file="${tmp}/${member}"
  so_out="$(file "${so_file}")"
  echo "${so_out}"
  if ! elf_matches_arch "${so_out}" "${ARCH}"; then
    echo "ERROR: ${jar} ${member} does not match ARCH=${ARCH}" >&2
    echo "${so_out}" >&2
    rm -rf "${tmp}"
    exit 1
  fi
  rm -rf "${tmp}"
  log "Classpath $(basename "${jar}") ${member} matches ARCH=${ARCH} ($(elf_machine "${ARCH}"))"
}

case "${ARCH}" in
  amd64) SZ_NATIVE_MEMBER="Linux-amd64/lib7-Zip-JBinding.so" ;;
  arm64) SZ_NATIVE_MEMBER="Linux-arm64/lib7-Zip-JBinding.so" ;;
  *)
    echo "ERROR: no 7-Zip-JBinding native mapped for ARCH=${ARCH}" >&2
    exit 1
    ;;
esac
check_sevenzip_native "${SZ_PLATFORM_JAR}" "${SZ_NATIVE_MEMBER}"

chmod a+x "${APPDIR}/bin/autopsy" || true
chmod -R a+x "${APPDIR}/autopsy/solr/bin" 2>/dev/null || true
chmod a+x "${APPDIR}/autopsy/markmckinnon/"* 2>/dev/null || true

log "Library swap complete"
