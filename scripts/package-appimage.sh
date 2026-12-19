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
  "${APPDIR}/autopsy.png" \
  "${APPDIR}/icon.png" \
  "${APPDIR}/icon.ico" \
  "${APPDIR}/bin/autopsy.ico"
do
  if [[ -f "${candidate}" ]]; then
    ICON_SRC="${candidate}"
    break
  fi
done
# Prefer a gif/png from the unpacked zip if present.
if [[ -z "${ICON_SRC}" ]]; then
  ICON_SRC="$(find "${APPDIR}" -type f \( -name 'frame48.gif' -o -name 'autopsy.png' -o -name 'frame32.gif' \) -print -quit 2>/dev/null || true)"
fi

if [[ -n "${ICON_SRC}" ]] && command -v convert >/dev/null 2>&1; then
  convert "${ICON_SRC}" "${APPDIR}/autopsy.png" 2>/dev/null || write_fallback_icon
elif [[ -n "${ICON_SRC}" ]] && command -v rsvg-convert >/dev/null 2>&1 && [[ "${ICON_SRC}" == *.svg ]]; then
  rsvg-convert -w 256 -h 256 "${ICON_SRC}" -o "${APPDIR}/autopsy.png" || write_fallback_icon
else
  write_fallback_icon
fi

cp -f "${APPDIR}/autopsy.png" "${APPDIR}/usr/share/icons/hicolor/256x256/apps/autopsy.png"
cp -f "${APPDIR}/autopsy.png" "${APPDIR}/.DirIcon"

# Copy the same component notes shipped in licenses/. Versions come from
# versions.env so workflow overrides stay consistent with the AppImage.
OPENJDK_DISPLAY_VERSION="${OPENJDK_FULL_VERSION/_/+}"
rm -rf "${APPDIR}/usr/share/licenses"
mkdir -p "${APPDIR}/usr/share/licenses"
copy_component_note() {
  local file="$1"
  local version="$2"
  local src="${REPO_ROOT}/licenses/${file}"
  local dest="${APPDIR}/usr/share/licenses/${file}"
  if [[ ! -f "${src}" ]]; then
    echo "ERROR: missing component note ${src}" >&2
    exit 1
  fi
  cp -f "${src}" "${dest}"
  sed -i "s/^- Version: .*/- Version: ${version}/" "${dest}"
}
copy_component_note Autopsy.md "${AUTOPSY_VERSION}"
copy_component_note SleuthKit.md "${SLEUTHKIT_VERSION}"
copy_component_note OpenJDK.md "${OPENJDK_DISPLAY_VERSION}"
copy_component_note OpenJFX.md "${OPENJFX_VERSION}"
copy_component_note Solr.md "${SOLR_VERSION}"
copy_component_note Tika.md "${TIKA_VERSION}"
copy_component_note NetBeans.md "${NETBEANS_VERSION}"
if [[ -x "${APPDIR}/usr/bin/photorec" || -x "${APPDIR}/usr/bin/testdisk" ]]; then
  copy_component_note Testdisk.md "${TESTDISK_VERSION}"
fi
if [[ -x "${APPDIR}/usr/bin/perl" ]]; then
  copy_component_note Perl.md "${PERL_VERSION}"
fi
log "Copied component notes under usr/share/licenses/"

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
