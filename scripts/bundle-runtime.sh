#!/usr/bin/env bash
# Download Temurin OpenJDK 17 + matching OpenJFX 17 natives into the AppDir.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
ARCH="${ARCH:-$(detect_arch)}"
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
APPDIR="${APPDIR:?APPDIR must be set}"

TEMURIN="$(temurin_arch "${ARCH}")"
JFX_CLASSIFIER="$(openjfx_classifier "${ARCH}")"
CACHE="${BUILD_ROOT}/cache"
mkdir -p "${CACHE}" "${APPDIR}/jre" "${APPDIR}/usr/lib" "${APPDIR}/usr/bin"

download() {
  local url="$1"
  local out="$2"
  if [[ -f "${out}" ]]; then
    log "Using cached $(basename "${out}")"
    return 0
  fi
  log "Downloading ${url}"
  curl -fsSL -o "${out}.partial" "${url}"
  mv "${out}.partial" "${out}"
}

# --- OpenJDK 17 (Temurin) ---
JDK_TGZ="${CACHE}/OpenJDK17U-jdk_${TEMURIN}_linux_hotspot_${OPENJDK_FULL_VERSION}.tar.gz"
JDK_URL="https://github.com/adoptium/temurin17-binaries/releases/download/${OPENJDK_TAG}/OpenJDK17U-jdk_${TEMURIN}_linux_hotspot_${OPENJDK_FULL_VERSION}.tar.gz"
download "${JDK_URL}" "${JDK_TGZ}"

log "Extracting Temurin JDK into AppDir/jre"
rm -rf "${APPDIR}/jre"
mkdir -p "${APPDIR}/jre"
tar -xzf "${JDK_TGZ}" -C "${APPDIR}/jre" --strip-components=1
rm -f "${JDK_TGZ}" || true
"${APPDIR}/jre/bin/java" -version

# --- OpenJFX 17 classifier jars (architecture-correct) ---
# Autopsy loads these from autopsy/modules/ext/. Replace any wrong-arch jars.
EXT_DIR="${APPDIR}/autopsy/modules/ext"
mkdir -p "${EXT_DIR}"

JFX_MODULES=(base controls fxml graphics media swing web)
MAVEN_BASE="https://repo1.maven.org/maven2/org/openjfx"

for mod in "${JFX_MODULES[@]}"; do
  # Platform-independent jar
  plain="javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}.jar"
  plain_url="${MAVEN_BASE}/javafx-${mod}/${OPENJFX_ARTIFACT_VERSION}/${plain}"
  download "${plain_url}" "${CACHE}/${plain}"
  cp -f "${CACHE}/${plain}" "${EXT_DIR}/${plain}"

  # Native classifier jar
  native="javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-${JFX_CLASSIFIER}.jar"
  native_url="${MAVEN_BASE}/javafx-${mod}/${OPENJFX_ARTIFACT_VERSION}/${native}"
  download "${native_url}" "${CACHE}/${native}"
  cp -f "${CACHE}/${native}" "${EXT_DIR}/${native}"

  # Remove conflicting classifiers that Autopsy may have downloaded.
  # Keep the one for this arch; drop other linux* variants with wrong arch.
  if [[ "${ARCH}" == "arm64" ]]; then
    rm -f "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-linux.jar" || true
  else
    rm -f "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-linux-aarch64.jar" || true
  fi
  # Drop Windows/mac classifier jars from the AppImage to save space.
  rm -f "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-win.jar" \
        "${EXT_DIR}/javafx-${mod}-${OPENJFX_ARTIFACT_VERSION}-mac.jar" || true
done

# Spot-check that a native .so inside the graphics classifier matches ARCH.
GRAPHICS_NATIVE="${CACHE}/javafx-graphics-${OPENJFX_ARTIFACT_VERSION}-${JFX_CLASSIFIER}.jar"
TMP_SO="$(mktemp -d)"
unzip -qo "${GRAPHICS_NATIVE}" -d "${TMP_SO}" "libglass.so" 2>/dev/null \
  || unzip -qo "${GRAPHICS_NATIVE}" -d "${TMP_SO}" "**/libglass.so" 2>/dev/null \
  || true
SO_FILE="$(find "${TMP_SO}" -name "libglass.so" | head -1 || true)"
if [[ -n "${SO_FILE}" ]]; then
  SO_FILE_OUT="$(file "${SO_FILE}")"
  echo "${SO_FILE_OUT}"
  if ! elf_matches_arch "${SO_FILE_OUT}" "${ARCH}"; then
    echo "ERROR: OpenJFX libglass.so does not match ARCH=${ARCH}" >&2
    echo "${SO_FILE_OUT}" >&2
    exit 1
  fi
  log "OpenJFX libglass.so matches ARCH=${ARCH} ($(elf_machine "${ARCH}"))"
else
  log "WARNING: could not extract libglass.so for arch check"
fi
rm -rf "${TMP_SO}"

# --- Bundle forensic / runtime shared libraries needed by libtsk_jni ---
# Avoid `cmd | head` / `ldconfig | awk; exit` under `set -o pipefail`: early close
# yields SIGPIPE (exit 141) and aborts the whole build mid-list.
find_one() {
  # Usage: find_one NAME DIR...
  local name="$1"
  shift
  find "$@" -name "${name}" -print -quit 1 2>/dev/null || true
}

bundle_lib() {
  local libname="$1"
  local resolved=""
  local dir arch
  arch="$(dpkg --print-architecture 2>/dev/null || true)"
  for dir in \
    /usr/local/lib \
    /usr/lib \
    /lib \
    ${arch:+/usr/lib/${arch}} \
    ${arch:+/lib/${arch}} \
    /usr/lib/aarch64-linux-gnu \
    /usr/lib/x86_64-linux-gnu
  do
    [[ -n "${dir}" && -e "${dir}/${libname}" ]] || continue
    resolved="${dir}/${libname}"
    break
  done
  if [[ -z "${resolved}" ]]; then
    resolved="$(find_one "${libname}" /usr/local/lib /usr/lib /lib)"
  fi
  if [[ -n "${resolved}" && -e "${resolved}" ]]; then
    cp -aL "${resolved}" "${APPDIR}/usr/lib/"
    log "Bundled ${libname} -> $(basename "${resolved}")"
  else
    log "WARNING: could not find ${libname} to bundle"
  fi
}

# Direct and common transitive deps for Sleuth Kit JNI / EWF / VMDK / VHDI / HEIF.
for lib in \
  libtsk.so.0 libtsk.so \
  libewf.so.3 libewf.so.2 libewf.so \
  libafflib.so.0 libafflib.so \
  libvhdi.so.1 libvhdi.so \
  libvmdk.so.1 libvmdk.so \
  libvslvm.so.1 libvslvm.so \
  libbfio.so.1 libbfio.so \
  libcdata.so.1 libcdata.so \
  libcerror.so.1 libcerror.so \
  libclocale.so.1 libclocale.so \
  libcnotify.so.1 libcnotify.so \
  libcthreads.so.1 libcthreads.so \
  libcfile.so.1 libcfile.so \
  libfcache.so.1 libfcache.so \
  libfdata.so.1 libfdata.so \
  libfvalue.so.1 libfvalue.so \
  libuna.so.1 libuna.so \
  libhmac.so.1 libhmac.so \
  libcaes.so.1 libcaes.so \
  libheif.so.1 libheif.so \
  libde265.so.0 libde265.so \
  libpq.so.5 libpq.so
do
  bundle_lib "${lib}"
done

# Also copy any soname variants present under /usr/local/lib (covers libtsk.so.0*
# when only the real file + linker name were installed).
shopt -s nullglob
for so in /usr/local/lib/libtsk.so* /usr/local/lib/libtsk_jni.so*; do
  cp -aL "${so}" "${APPDIR}/usr/lib/" 2>/dev/null || true
done
shopt -u nullglob

# Recursively gather NEEDED deps for libtsk_jni (installed copy; src tree may be pruned).
JNI_SO="$(find_one 'libtsk_jni.so*' /usr/local)"
if [[ -z "${JNI_SO}" && -d "${BUILD_ROOT}/src/sleuthkit" ]]; then
  JNI_SO="$(find "${BUILD_ROOT}/src/sleuthkit" -path '*/.libs/libtsk_jni.so' -print -quit 1 2>/dev/null || true)"
fi
if [[ -n "${JNI_SO}" ]]; then
  cp -aL "${JNI_SO}" "${APPDIR}/usr/lib/libtsk_jni.so"
  log "Bundled libtsk_jni.so from ${JNI_SO}"
  if command -v ldd >/dev/null; then
    # Disable pipefail for ldd|awk: awk may exit before ldd finishes.
    set +o pipefail
    mapfile -t _jni_deps < <(ldd "${JNI_SO}" | awk '/=>/ {print $3}')
    set -o pipefail
    for dep in "${_jni_deps[@]}"; do
      [[ -z "${dep}" || "${dep}" == *"not found"* ]] && continue
      case "$(basename "${dep}")" in
        libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|ld-linux*.so.*|linux-vdso.so.*)
          continue
          ;;
      esac
      cp -aL "${dep}" "${APPDIR}/usr/lib/" 2>/dev/null || true
    done
  fi
fi

# PhotoRec (testdisk) — Autopsy unix_setup expects it on PATH.
if command -v photorec >/dev/null; then
  cp -aL "$(command -v photorec)" "${APPDIR}/usr/bin/photorec"
  command -v testdisk >/dev/null && cp -aL "$(command -v testdisk)" "${APPDIR}/usr/bin/testdisk" || true
  log "Bundled photorec"
fi

# Perl — Recent Activity / regripper (Flatpak PR 8014 bundles perl for the same reason).
if command -v perl >/dev/null; then
  cp -aL "$(command -v perl)" "${APPDIR}/usr/bin/perl"
  # Best-effort: ship arch-specific libperl if present.
  for plib in /usr/lib/*/libperl.so* /usr/lib/libperl.so*; do
    [[ -e "${plib}" ]] || continue
    cp -aL "${plib}" "${APPDIR}/usr/lib/" 2>/dev/null || true
  done
  log "Bundled perl"
fi

# Point autopsy.conf at the bundled JDK.
CONF="${APPDIR}/etc/autopsy.conf"
if [[ -f "${CONF}" ]]; then
  # Remove any existing jdkhome line, then set relative jre/
  if grep -qE '^\s*#?\s*jdkhome=' "${CONF}"; then
    sed -i -E '/^\s*#?\s*jdkhome=/d' "${CONF}"
  fi
  echo 'jdkhome=jre' >> "${CONF}"
  log "Set jdkhome=jre in autopsy.conf"
else
  echo "WARNING: ${CONF} not found" >&2
fi

log "Runtime bundle complete"
