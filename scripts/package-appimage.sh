#!/usr/bin/env bash
# Assemble AppDir extras and produce the AppImage with appimagetool.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
ARCH="${ARCH:-$(detect_arch)}"
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
APPDIR="${APPDIR:?APPDIR must be set}"
OUT_DIR="${OUT_DIR:-${BUILD_ROOT}/out}"
mkdir -p "${OUT_DIR}" "${BUILD_ROOT}/cache"

export APPIMAGE_EXTRACT_AND_RUN=1

AI_ARCH="$(appimagetool_arch "${ARCH}")"
TOOL_NAME="appimagetool-${AI_ARCH}.AppImage"
TOOL_PATH="${BUILD_ROOT}/cache/${TOOL_NAME}"
TOOL_URL="https://github.com/AppImage/appimagetool/releases/download/${APPIMAGETOOL_VERSION}/${TOOL_NAME}"

if [[ ! -f "${TOOL_PATH}" ]]; then
  log "Downloading ${TOOL_NAME}"
  curl -fsSL -o "${TOOL_PATH}" "${TOOL_URL}"
fi
chmod +x "${TOOL_PATH}"

# AppRun
sed -e "s|@AUTOPSY_VERSION@|${AUTOPSY_VERSION}|g" \
    -e "s|@ARCH@|${ARCH}|g" \
    "${REPO_ROOT}/appimage/AppRun.in" > "${APPDIR}/AppRun"
chmod +x "${APPDIR}/AppRun"

# Desktop entry
sed -e "s|@AUTOPSY_VERSION@|${AUTOPSY_VERSION}|g" \
    "${REPO_ROOT}/appimage/autopsy.desktop.in" > "${APPDIR}/autopsy.desktop"
mkdir -p "${APPDIR}/usr/share/applications"
cp -f "${APPDIR}/autopsy.desktop" "${APPDIR}/usr/share/applications/autopsy.desktop"

# Icon (prefer Autopsy branding; fall back to a generated PNG)
write_fallback_icon() {
  python3 - "${APPDIR}/autopsy.png" <<'PY'
import struct, zlib, pathlib, sys
def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
w = h = 64
rgb = (0x1A, 0x3A, 0x5C)
raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
data = (
    b"\x89PNG\r\n\x1a\n"
    + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    + chunk(b"IDAT", zlib.compress(raw))
    + chunk(b"IEND", b"")
)
pathlib.Path(sys.argv[1]).write_bytes(data)
PY
}

mkdir -p "${APPDIR}/usr/share/icons/hicolor/256x256/apps"
ICON_SRC=""
for candidate in \
  "${BUILD_ROOT}/src/autopsy/branding/core/core.jar/org/netbeans/core/startup/frame48.gif" \
  "${BUILD_ROOT}/src/autopsy/icons/frame48.gif" \
  "${APPDIR}/icon.ico"
do
  if [[ -f "${candidate}" ]]; then
    ICON_SRC="${candidate}"
    break
  fi
done

if [[ -n "${ICON_SRC}" ]] && command -v convert >/dev/null 2>&1; then
  convert "${ICON_SRC}" "${APPDIR}/autopsy.png" 2>/dev/null || write_fallback_icon
elif [[ -n "${ICON_SRC}" ]] && command -v rsvg-convert >/dev/null 2>&1 && [[ "${ICON_SRC}" == *.svg ]]; then
  rsvg-convert -w 256 -h 256 "${ICON_SRC}" -o "${APPDIR}/autopsy.png" || write_fallback_icon
else
  write_fallback_icon
fi

cp -f "${APPDIR}/autopsy.png" "${APPDIR}/usr/share/icons/hicolor/256x256/apps/autopsy.png"
cp -f "${APPDIR}/autopsy.png" "${APPDIR}/.DirIcon"

# Ship one small markdown file per bundled component: name, version, lookup URL.
# Versions come from config/versions.env (including workflow overrides).
write_component_license() {
  local file="$1"
  local name="$2"
  local version="$3"
  local url="$4"
  cat > "${APPDIR}/usr/share/licenses/${file}" <<EOF
# ${name}

- Component: ${name}
- Version: ${version}
- URL: ${url}
EOF
}

OPENJDK_DISPLAY_VERSION="${OPENJDK_FULL_VERSION/_/+}"

mkdir -p "${APPDIR}/usr/share/licenses"
# Drop any leftover license-text trees from older packaging layouts.
find "${APPDIR}/usr/share/licenses" -mindepth 1 -maxdepth 1 -exec rm -rf {} +

write_component_license Autopsy.md "Autopsy" "${AUTOPSY_VERSION}" "https://github.com/sleuthkit/autopsy"
write_component_license SleuthKit.md "Sleuth Kit" "${SLEUTHKIT_VERSION}" "https://github.com/sleuthkit/sleuthkit"
write_component_license OpenJDK.md "OpenJDK" "${OPENJDK_DISPLAY_VERSION}" "https://github.com/adoptium/temurin17-binaries"
write_component_license OpenJFX.md "OpenJFX" "${OPENJFX_VERSION}" "https://github.com/openjdk/jfx"
write_component_license Solr.md "Apache Solr" "${SOLR_VERSION}" "https://solr.apache.org"
write_component_license Tika.md "Apache Tika" "${TIKA_VERSION}" "https://tika.apache.org"
write_component_license NetBeans.md "Apache NetBeans" "${NETBEANS_VERSION}" "https://netbeans.apache.org"
write_component_license Testdisk.md "Testdisk" "${TESTDISK_VERSION}" "https://www.cgsecurity.org/wiki/TestDisk"
write_component_license Libewf.md "libewf" "${LIBEWF_VERSION}" "https://github.com/libyal/libewf"
write_component_license Afflib.md "AFFLIB" "${AFFLIB_VERSION}" "https://github.com/sshock/AFFLIBv3"
write_component_license Libvhdi.md "libvhdi" "${LIBVHDI_VERSION}" "https://github.com/libyal/libvhdi"
write_component_license Libvmdk.md "libvmdk" "${LIBVMDK_VERSION}" "https://github.com/libyal/libvmdk"
write_component_license Libvslvm.md "libvslvm" "${LIBVSLVM_VERSION}" "https://github.com/libyal/libvslvm"
write_component_license Libbfio.md "libbfio" "${LIBBFIO_VERSION}" "https://github.com/libyal/libbfio"
write_component_license Libheif.md "libheif" "${LIBHEIF_VERSION}" "https://github.com/strukturag/libheif"
write_component_license Libde265.md "libde265" "${LIBDE265_VERSION}" "https://github.com/strukturag/libde265"
write_component_license PostgreSQL.md "PostgreSQL" "${POSTGRESQL_VERSION}" "https://www.postgresql.org"
write_component_license Perl.md "Perl" "${PERL_VERSION}" "https://www.perl.org"


OUT_NAME="Autopsy-${AUTOPSY_VERSION}-${ARCH}.AppImage"
OUT_PATH="${OUT_DIR}/${OUT_NAME}"
rm -f "${OUT_PATH}"

log "Running appimagetool (APPIMAGE_EXTRACT_AND_RUN=1)"
(
  cd "${OUT_DIR}"
  export ARCH="${AI_ARCH}"
  "${TOOL_PATH}" --no-appstream "${APPDIR}" "${OUT_PATH}"
)

if [[ ! -f "${OUT_PATH}" ]]; then
  echo "ERROR: AppImage was not produced at ${OUT_PATH}" >&2
  exit 1
fi
chmod +x "${OUT_PATH}"
file "${OUT_PATH}"
ls -lh "${OUT_PATH}"

echo "${OUT_PATH}" > "${BUILD_ROOT}/appimage_path.txt"
log "AppImage ready: ${OUT_PATH}"
