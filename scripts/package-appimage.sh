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

# Fail the job if the OpenJFX jar Autopsy loads is missing or wrong-arch.
OPENJFX_AUTOPSY_VERSION="${OPENJFX_ARTIFACT_VERSION//+/}"
GRAPHICS_NATIVE="${APPDIR}/autopsy/modules/ext/javafx-graphics-${OPENJFX_AUTOPSY_VERSION}-linux.jar"
if [[ ! -f "${GRAPHICS_NATIVE}" ]]; then
  echo "ERROR: missing Autopsy OpenJFX jar ${GRAPHICS_NATIVE}" >&2
  exit 1
fi
TMP_SO="$(mktemp -d)"
unzip -qo "${GRAPHICS_NATIVE}" -d "${TMP_SO}" "libglass.so" 2>/dev/null \
  || unzip -qo "${GRAPHICS_NATIVE}" -d "${TMP_SO}" "*/libglass.so" 2>/dev/null \
  || true
SO_FILE="$(find "${TMP_SO}" -name "libglass.so" -print -quit 2>/dev/null || true)"
if [[ -z "${SO_FILE}" ]]; then
  echo "ERROR: ${GRAPHICS_NATIVE} does not contain libglass.so" >&2
  rm -rf "${TMP_SO}"
  exit 1
fi
SO_FILE_OUT="$(file "${SO_FILE}")"
if ! elf_matches_arch "${SO_FILE_OUT}" "${ARCH}"; then
  echo "ERROR: ${GRAPHICS_NATIVE} libglass.so does not match ARCH=${ARCH}" >&2
  echo "${SO_FILE_OUT}" >&2
  rm -rf "${TMP_SO}"
  exit 1
fi
rm -rf "${TMP_SO}"
if ! grep -q 'SOLR_LOGS_DIR' "${APPDIR}/AppRun" || ! grep -q 'SOLR_PID_DIR' "${APPDIR}/AppRun"; then
  echo "ERROR: AppRun is missing writable Solr log/pid paths" >&2
  exit 1
fi

# Ship the same component markdown files kept in the repository.
mkdir -p "${APPDIR}/usr/share/licenses"
# Drop any leftover license-text trees from older packaging layouts.
find "${APPDIR}/usr/share/licenses" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
cp -a "${REPO_ROOT}/licenses/"*.md "${APPDIR}/usr/share/licenses/"

# Workflow version overrides still need the copied notes to match config.
sed -i "s/^- Version: .*/- Version: ${AUTOPSY_VERSION}/" \
  "${APPDIR}/usr/share/licenses/Autopsy.md"
sed -i "s/^- Version: .*/- Version: ${SLEUTHKIT_VERSION}/" \
  "${APPDIR}/usr/share/licenses/SleuthKit.md"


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
