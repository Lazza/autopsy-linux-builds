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
rm -f "${JDK_TGZ}" || true
"${APPDIR}/jre/bin/java" -version

# --- Bundle forensic / runtime shared libraries needed by libtsk_jni ---
# Avoid `cmd | head` / `ldconfig | awk; exit` under `set -o pipefail`: early close
# yields SIGPIPE (exit 141) and aborts the whole build mid-list.
find_one() {
  # Usage: find_one NAME DIR...
  local name="$1"
  shift
  find "$@" -name "${name}" -print -quit 2>/dev/null || true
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
  JNI_SO="$(find "${BUILD_ROOT}/src/sleuthkit" -path '*/.libs/libtsk_jni.so' -print -quit 2>/dev/null || true)"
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
  for plib in /usr/lib/*/libperl.so* /usr/lib/libperl.so*; do
    [[ -e "${plib}" ]] || continue
    cp -aL "${plib}" "${APPDIR}/usr/lib/" 2>/dev/null || true
  done
  log "Bundled perl"
fi

# Point autopsy.conf at the bundled JDK; Solr uses the same home.
# NetBeans rewrites the X11 WM_CLASS only when java.desktop/sun.awt.X11 is
# opened. The official ZIP default_options omit that flag, so the main window
# otherwise stays java-lang-Thread. bin/autopsy passes default_options to
# nbexec, and nbexec forwards every -J option to the JVM.
CONF="${APPDIR}/etc/autopsy.conf"
WM_OPEN_FLAG='-J--add-opens=java.desktop/sun.awt.X11=ALL-UNNAMED'
if [[ -f "${CONF}" ]]; then
  if grep -qE '^\s*#?\s*jdkhome=' "${CONF}"; then
    sed -i -E '/^\s*#?\s*jdkhome=/d' "${CONF}"
  fi
  echo 'jdkhome=jre' >> "${CONF}"
  log "Set jdkhome=jre in autopsy.conf"

  if ! grep -qE '^default_options="' "${CONF}"; then
    echo "ERROR: ${CONF} has no default_options line for the Autopsy launcher" >&2
    exit 1
  fi
  if grep -qF -- "${WM_OPEN_FLAG}" "${CONF}"; then
    log "autopsy.conf already opens java.desktop/sun.awt.X11"
  else
    # Append inside the quoted default_options value the launcher reads.
    sed -i -E '/^default_options="/ s|"$| '"${WM_OPEN_FLAG}"'"|' "${CONF}"
    if ! grep -qF -- "${WM_OPEN_FLAG}" "${CONF}"; then
      echo "ERROR: failed to add ${WM_OPEN_FLAG} to ${CONF}" >&2
      exit 1
    fi
    log "Added ${WM_OPEN_FLAG} to autopsy.conf default_options"
  fi
else
  echo "ERROR: ${CONF} not found" >&2
  exit 1
fi

# Solr env file / bin scripts often honor SOLR_JAVA_HOME (set in AppRun too).
mkdir -p "${APPDIR}/etc"
printf 'SOLR_JAVA_HOME=jre\n' > "${APPDIR}/etc/solr-java-home.env"

log "Runtime bundle complete"
