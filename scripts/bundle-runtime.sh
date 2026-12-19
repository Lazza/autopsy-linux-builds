#!/usr/bin/env bash
# Download Temurin OpenJDK into the AppDir and ship forensic .so deps.
# OpenJFX arch swap is handled in swap-libs.sh (zip already has linux jars).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
ARCH="${ARCH:-$(detect_arch)}"
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
APPDIR="${APPDIR:?APPDIR must be set}"

TEMURIN="$(temurin_arch "${ARCH}")"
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

# --- OpenJDK (Temurin), major from versions.env ---
JDK_TGZ="${CACHE}/OpenJDK${OPENJDK_MAJOR}U-jdk_${TEMURIN}_linux_hotspot_${OPENJDK_FULL_VERSION}.tar.gz"
JDK_URL="https://github.com/adoptium/temurin${OPENJDK_MAJOR}-binaries/releases/download/${OPENJDK_TAG}/OpenJDK${OPENJDK_MAJOR}U-jdk_${TEMURIN}_linux_hotspot_${OPENJDK_FULL_VERSION}.tar.gz"
download "${JDK_URL}" "${JDK_TGZ}"

log "Extracting Temurin JDK ${OPENJDK_MAJOR} into AppDir/jre"
rm -rf "${APPDIR}/jre"
mkdir -p "${APPDIR}/jre"
tar -xzf "${JDK_TGZ}" -C "${APPDIR}/jre" --strip-components=1
"${APPDIR}/jre/bin/java" -version

# --- Bundle forensic / runtime shared libraries needed by libtsk_jni ---
bundle_lib() {
  local libname="$1"
  local resolved
  resolved="$(ldconfig -p 2>/dev/null | awk -v n="${libname}" '$1 == n {print $NF; exit}')"
  if [[ -z "${resolved}" ]]; then
    resolved="$(find /usr/lib /lib /usr/local/lib -name "${libname}" 2>/dev/null | head -1 || true)"
  fi
  if [[ -n "${resolved}" && -f "${resolved}" ]]; then
    cp -aL "${resolved}" "${APPDIR}/usr/lib/"
    log "Bundled ${libname} -> $(basename "${resolved}")"
  else
    log "WARNING: could not find ${libname} to bundle"
  fi
}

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

JNI_SO="$(find /usr/local -name "libtsk_jni.so*" 2>/dev/null | head -1 || true)"
if [[ -z "${JNI_SO}" ]]; then
  JNI_SO="$(find "${BUILD_ROOT}/src/sleuthkit" -path "*/.libs/libtsk_jni.so" 2>/dev/null | head -1 || true)"
fi
if [[ -n "${JNI_SO}" ]]; then
  cp -aL "${JNI_SO}" "${APPDIR}/usr/lib/libtsk_jni.so"
  log "Bundled libtsk_jni.so from ${JNI_SO}"
  if command -v ldd >/dev/null; then
    while read -r dep; do
      [[ -z "${dep}" || "${dep}" == *"not found"* ]] && continue
      case "$(basename "${dep}")" in
        libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|ld-linux*.so.*|linux-vdso.so.*)
          continue
          ;;
      esac
      cp -aL "${dep}" "${APPDIR}/usr/lib/" 2>/dev/null || true
    done < <(ldd "${JNI_SO}" | awk '/=>/ {print $3} /^[^ ]/ && /=>/ {print $3}')
  fi
fi

if command -v photorec >/dev/null; then
  cp -aL "$(command -v photorec)" "${APPDIR}/usr/bin/photorec"
  command -v testdisk >/dev/null && cp -aL "$(command -v testdisk)" "${APPDIR}/usr/bin/testdisk" || true
  log "Bundled photorec"
fi

if command -v perl >/dev/null; then
  cp -aL "$(command -v perl)" "${APPDIR}/usr/bin/perl"
  for plib in /usr/lib/*/libperl.so* /usr/lib/libperl.so*; do
    [[ -e "${plib}" ]] || continue
    cp -aL "${plib}" "${APPDIR}/usr/lib/" 2>/dev/null || true
  done
  log "Bundled perl"
fi

# Point autopsy.conf at the bundled JDK; Solr uses the same home.
CONF="${APPDIR}/etc/autopsy.conf"
if [[ -f "${CONF}" ]]; then
  if grep -qE '^\s*#?\s*jdkhome=' "${CONF}"; then
    sed -i -E '/^\s*#?\s*jdkhome=/d' "${CONF}"
  fi
  echo 'jdkhome=jre' >> "${CONF}"
  log "Set jdkhome=jre in autopsy.conf"
else
  echo "WARNING: ${CONF} not found" >&2
fi

# Solr env file / bin scripts often honor SOLR_JAVA_HOME (set in AppRun too).
mkdir -p "${APPDIR}/etc"
printf 'SOLR_JAVA_HOME=jre\n' > "${APPDIR}/etc/solr-java-home.env"

log "Runtime bundle complete"
