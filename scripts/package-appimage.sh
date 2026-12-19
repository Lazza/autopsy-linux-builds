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

# Official Autopsy icon from sleuthkit/autopsy develop. AppImage tooling needs PNG.
ICON_ICO_URL="https://raw.githubusercontent.com/sleuthkit/autopsy/develop/icons/icon.ico"
ICON_ICO="${BUILD_ROOT}/cache/autopsy-icon.ico"
if [[ ! -f "${ICON_ICO}" ]]; then
  log "Downloading Autopsy icon from ${ICON_ICO_URL}"
  curl -fsSL -o "${ICON_ICO}.partial" "${ICON_ICO_URL}"
  mv "${ICON_ICO}.partial" "${ICON_ICO}"
fi

python3 - "${ICON_ICO}" "${APPDIR}/autopsy.png" <<'PY'
import struct, sys, zlib
from pathlib import Path

def png_chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)

def write_png(path, width, height, rgba):
    raw = b"".join(b"\x00" + rgba[y * width * 4:(y + 1) * width * 4] for y in range(height))
    Path(path).write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
        + png_chunk(b"IDAT", zlib.compress(raw, 9))
        + png_chunk(b"IEND", b"")
    )

ico_path, png_path = sys.argv[1], sys.argv[2]
data = Path(ico_path).read_bytes()
if len(data) < 6:
    raise SystemExit(f"icon file too small: {ico_path}")
reserved, typ, count = struct.unpack_from("<HHH", data, 0)
if reserved != 0 or typ != 1 or count < 1:
    raise SystemExit(f"not a Windows icon: {ico_path}")

best = None
entry_off = 6
for _ in range(count):
    width, height, _colors, _res, _planes, bpp, size, offset = struct.unpack_from("<BBBBHHII", data, entry_off)
    width = 256 if width == 0 else width
    height = 256 if height == 0 else height
    blob = data[offset:offset + size]
    if len(blob) != size:
        raise SystemExit(f"truncated icon entry in {ico_path}")
    if best is None or width * height > best[0]:
        best = (width * height, width, height, bpp, blob)
    entry_off += 16

_area, width, height, bpp, blob = best
if blob.startswith(b"\x89PNG\r\n\x1a\n"):
    Path(png_path).write_bytes(blob)
    raise SystemExit(0)

header_size, bi_width, bi_height, planes, bitcount = struct.unpack_from("<IiiHH", blob, 0)
if header_size < 40 or planes != 1 or bitcount != 32 or bi_width != width:
    raise SystemExit(f"unsupported icon DIB in {ico_path}")
xor_height = abs(bi_height) // 2 if abs(bi_height) == height * 2 else abs(bi_height)
if xor_height != height:
    raise SystemExit(f"unexpected icon height in {ico_path}")

row = width * 4
rgba = bytearray()
for y in range(height - 1, -1, -1):
    start = header_size + y * row
    row_bytes = blob[start:start + row]
    if len(row_bytes) != row:
        raise SystemExit(f"truncated icon pixels in {ico_path}")
    for x in range(width):
        blue, green, red, alpha = row_bytes[x * 4:(x + 1) * 4]
        rgba.extend((red, green, blue, alpha))
write_png(png_path, width, height, bytes(rgba))
PY

ICON_PNG_INFO="$(file "${APPDIR}/autopsy.png")"
if [[ ! -s "${APPDIR}/autopsy.png" || "${ICON_PNG_INFO}" != *"PNG image data"* ]]; then
  echo "ERROR: failed to convert official Autopsy icon to PNG" >&2
  echo "${ICON_PNG_INFO}" >&2
  exit 1
fi

mkdir -p "${APPDIR}/usr/share/icons/hicolor/256x256/apps"
cp -f "${APPDIR}/autopsy.png" "${APPDIR}/usr/share/icons/hicolor/256x256/apps/autopsy.png"
cp -f "${APPDIR}/autopsy.png" "${APPDIR}/.DirIcon"
log "Installed Autopsy icon from ${ICON_ICO_URL}"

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
