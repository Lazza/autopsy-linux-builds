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

# Host glibc and the loader stay on the target system. Everything else an
# ELF needs is copied into usr/lib so the AppImage does not depend on distro
# packages such as libjpeg.so.8 or libntfs-3g.so.89.
is_host_runtime_lib() {
  case "$1" in
    libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|ld-linux*.so.*|linux-vdso.so.*)
      return 0
      ;;
  esac
  return 1
}

bundle_elf_deps() {
  local elf="$1"
  local line dep base missing=0
  require_cmd ldd
  if ! ldd "${elf}" >/dev/null; then
    echo "ERROR: ldd failed for ${elf}" >&2
    exit 1
  fi
  while IFS= read -r line; do
    if [[ "${line}" == *"not found"* ]]; then
      echo "ERROR: ${elf} has an unresolved shared library: ${line}" >&2
      missing=1
      continue
    fi
    dep="$(awk '/=>/ {print $3}' <<<"${line}")"
    [[ -n "${dep}" && -e "${dep}" ]] || continue
    base="$(basename "${dep}")"
    if is_host_runtime_lib "${base}"; then
      continue
    fi
    cp -aL "${dep}" "${APPDIR}/usr/lib/"
    log "Bundled ${base} for $(basename "${elf}")"
  done < <(ldd "${elf}")
  if [[ "${missing}" -ne 0 ]]; then
    exit 1
  fi
}

# patchelf writes DT_RUNPATH. That path is used for the binary's own NEEDED
# entries, so a direct ./usr/bin/photorec can find usr/lib without AppRun.
# Libraries loaded afterwards search their own runpath, which is why each
# bundled .so also gets $ORIGIN.
set_appdir_rpath() {
  local elf="$1"
  require_cmd patchelf
  patchelf --set-rpath '$ORIGIN/../lib' "${elf}"
  log "Set rpath on $(basename "${elf}") to \$ORIGIN/../lib"
}

is_elf_file() {
  local path="$1"
  [[ "$(head -c 4 "${path}" 2>/dev/null || true)" == $'\x7fELF' ]]
}

set_origin_rpath() {
  local elf="$1"
  require_cmd patchelf
  patchelf --set-rpath '$ORIGIN' "${elf}"
}

# Point an ELF file at usr/lib with a path relative to its own directory.
set_rpath_to_usr_lib() {
  local elf="$1"
  local elfdir rel
  require_cmd patchelf
  require_cmd python3
  elfdir="$(cd "$(dirname "${elf}")" && pwd)"
  rel="$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "${APPDIR}/usr/lib" "${elfdir}")"
  if [[ "${rel}" == "." ]]; then
    set_origin_rpath "${elf}"
  else
    patchelf --set-rpath "\$ORIGIN/${rel}" "${elf}"
  fi
}

stamp_usr_lib_rpaths() {
  local lib
  shopt -s nullglob
  for lib in "${APPDIR}/usr/lib"/*.so "${APPDIR}/usr/lib"/*.so.*; do
    [[ -f "${lib}" ]] || continue
    is_elf_file "${lib}" || continue
    set_origin_rpath "${lib}"
  done
  shopt -u nullglob
  log "Set \$ORIGIN rpath on bundled libraries in usr/lib"
}

assert_elf_libs_resolve() {
  local elf="$1"
  local line dep base resolved
  local appdir_real
  appdir_real="$(cd "${APPDIR}" && pwd)"
  while IFS= read -r line; do
    if [[ "${line}" == *"not found"* ]]; then
      echo "ERROR: ${elf} still has an unresolved library: ${line}" >&2
      exit 1
    fi
    dep="$(awk '/=>/ {print $3}' <<<"${line}")"
    [[ -n "${dep}" && -e "${dep}" ]] || continue
    base="$(basename "${dep}")"
    if is_host_runtime_lib "${base}"; then
      continue
    fi
    resolved="$(readlink -f "${dep}")"
    case "${resolved}" in
      "${appdir_real}"/*) ;;
      *)
        echo "ERROR: ${elf} resolved ${base} outside the AppDir: ${dep}" >&2
        exit 1
        ;;
    esac
  done < <(env -u LD_LIBRARY_PATH ldd "${elf}")
  log "$(basename "${elf}") shared libraries resolve from the AppDir"
}

# PhotoRec (testdisk) — Autopsy unix_setup expects it on PATH.
if ! command -v photorec >/dev/null; then
  echo "ERROR: photorec is required in the build image" >&2
  exit 1
fi
cp -aL "$(command -v photorec)" "${APPDIR}/usr/bin/photorec"
bundle_elf_deps "${APPDIR}/usr/bin/photorec"
set_appdir_rpath "${APPDIR}/usr/bin/photorec"
stamp_usr_lib_rpaths
assert_elf_libs_resolve "${APPDIR}/usr/bin/photorec"
log "Bundled photorec"
if command -v testdisk >/dev/null; then
  cp -aL "$(command -v testdisk)" "${APPDIR}/usr/bin/testdisk"
  bundle_elf_deps "${APPDIR}/usr/bin/testdisk"
  set_appdir_rpath "${APPDIR}/usr/bin/testdisk"
  stamp_usr_lib_rpaths
  assert_elf_libs_resolve "${APPDIR}/usr/bin/testdisk"
  log "Bundled testdisk"
fi

# Perl — Recent Activity / RegRipper. Autopsy 4.23.1 launches /usr/bin/perl, so
# the Recent Activity jar is patched to search PATH first. AppRun puts the
# bundled interpreter ahead of the host PATH.
if ! command -v perl >/dev/null; then
  echo "ERROR: perl is required in the build image" >&2
  exit 1
fi
mkdir -p "${APPDIR}/usr/lib/autopsy" "${APPDIR}/perl" "${APPDIR}/etc"
cp -aL "$(command -v perl)" "${APPDIR}/usr/lib/autopsy/perl"
bundle_elf_deps "${APPDIR}/usr/lib/autopsy/perl"
require_cmd patchelf
# The real interpreter lives in usr/lib/autopsy, beside the bundled libraries in usr/lib.
patchelf --set-rpath '$ORIGIN/..' "${APPDIR}/usr/lib/autopsy/perl"
log "Set rpath on bundled perl to \$ORIGIN/.."
assert_elf_libs_resolve "${APPDIR}/usr/lib/autopsy/perl"

# Copy every existing @INC directory so RegRipper can load core modules such as
# Digest::MD5 and JSON::PP from the AppImage.
perl_inc_index=0
: > "${APPDIR}/etc/perl5lib.paths"
while IFS= read -r inc; do
  [[ -n "${inc}" && "${inc}" != "." && -d "${inc}" ]] || continue
  perl_inc_index=$((perl_inc_index + 1))
  dest="${APPDIR}/perl/${perl_inc_index}"
  mkdir -p "${dest}"
  cp -a "${inc}/." "${dest}/"
  echo "perl/${perl_inc_index}" >> "${APPDIR}/etc/perl5lib.paths"
  log "Bundled Perl modules from ${inc}"
done < <(perl -e 'print join("\n", grep { $_ ne "." } @INC), "\n"')
if [[ "${perl_inc_index}" -eq 0 ]]; then
  echo "ERROR: perl reported no module directories to bundle" >&2
  exit 1
fi

# XS modules are shared libraries too; copy their non-glibc deps and point
# each module at usr/lib so Digest::MD5 and friends load without the host.
while IFS= read -r -d '' perl_so; do
  bundle_elf_deps "${perl_so}"
  set_rpath_to_usr_lib "${perl_so}"
done < <(find "${APPDIR}/perl" -type f -name '*.so' -print0)
stamp_usr_lib_rpaths
assert_elf_libs_resolve "${APPDIR}/usr/lib/autopsy/perl"
assert_elf_libs_resolve "${APPDIR}/usr/bin/photorec"
if [[ -x "${APPDIR}/usr/bin/testdisk" ]]; then
  assert_elf_libs_resolve "${APPDIR}/usr/bin/testdisk"
fi

# libstdc++.so.6 and libgcc_s.so.1 arrive from the libtsk_jni ldd walk and can
# be copied again by later bundle_elf_deps walks. Delete them after every copy
# so a later walk cannot put them back. The host C++ runtime stays in use.
rm -f "${APPDIR}/usr/lib/libstdc++.so.6" "${APPDIR}/usr/lib/libgcc_s.so.1"
log "Removed bundled libstdc++.so.6 and libgcc_s.so.1"

cat > "${APPDIR}/usr/bin/perl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPDIR="$(cd "${HERE}/../.." && pwd)"
perl5lib=""
if [[ -f "${APPDIR}/etc/perl5lib.paths" ]]; then
  while IFS= read -r rel; do
    [[ -n "${rel}" ]] || continue
    perl5lib="${perl5lib:+${perl5lib}:}${APPDIR}/${rel}"
  done < "${APPDIR}/etc/perl5lib.paths"
fi
export PERL5LIB="${perl5lib}${PERL5LIB:+:${PERL5LIB}}"
export LD_LIBRARY_PATH="${APPDIR}/usr/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
exec "${APPDIR}/usr/lib/autopsy/perl" "$@"
EOF
chmod +x "${APPDIR}/usr/bin/perl" "${APPDIR}/usr/lib/autopsy/perl"

# Confirm the wrapper can load a module RegRipper needs.
if ! "${APPDIR}/usr/bin/perl" -MDigest::MD5 -MJSON::PP -MGetopt::Long -e '1'; then
  echo "ERROR: bundled perl cannot load RegRipper core modules" >&2
  exit 1
fi
log "Bundled perl"

# Point Recent Activity at PATH so the AppImage perl is used.
bash "${SCRIPT_DIR}/patch-regripper-perl.sh"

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
