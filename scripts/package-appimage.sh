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

# AppImage looks for a root PNG whose basename matches Icon= in the desktop
# file, plus .DirIcon. Fetch the official Autopsy icon and convert the largest
# ICO frame to PNG. python3 is already a build dependency; ImageMagick is not.
ICON_URL="https://raw.githubusercontent.com/sleuthkit/autopsy/develop/icons/icon.ico"
ICON_ICO="${BUILD_ROOT}/cache/autopsy-icon.ico"
if [[ ! -f "${ICON_ICO}" ]]; then
  log "Downloading Autopsy icon ${ICON_URL}"
  curl -fsSL -o "${ICON_ICO}.partial" "${ICON_URL}"
  mv "${ICON_ICO}.partial" "${ICON_ICO}"
fi
if [[ ! -s "${ICON_ICO}" ]]; then
  echo "ERROR: Autopsy icon download is empty: ${ICON_URL}" >&2
  exit 1
fi

python3 - "${ICON_ICO}" "${APPDIR}/autopsy.png" <<'PY'
import struct, sys, zlib
from pathlib import Path

ico_path, png_path = sys.argv[1], sys.argv[2]
data = Path(ico_path).read_bytes()
if len(data) < 6 or data[:4] != b"\x00\x00\x01\x00":
    raise SystemExit(f"ERROR: {ico_path} is not a Windows ICO")

count = struct.unpack_from("<H", data, 4)[0]
if count < 1:
    raise SystemExit(f"ERROR: {ico_path} contains no icon frames")

frames = []
for i in range(count):
    entry = 6 + i * 16
    width, height, _colors, _res, _planes, bpp, size, offset = struct.unpack_from("<BBBBHHII", data, entry)
    width = 256 if width == 0 else width
    height = 256 if height == 0 else height
    frames.append((width * height, width, height, bpp, size, offset))
_area, width, height, bpp, size, offset = max(frames)
blob = data[offset:offset + size]
if len(blob) != size:
    raise SystemExit("ERROR: truncated ICO frame")

def png_chunk(tag, payload):
    return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", zlib.crc32(tag + payload) & 0xffffffff)

def write_png(path, w, h, rgba_rows):
    raw = b"".join(b"\x00" + row for row in rgba_rows)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
        + png_chunk(b"IDAT", zlib.compress(raw, 9))
        + png_chunk(b"IEND", b"")
    )
    Path(path).write_bytes(png)

if blob.startswith(b"\x89PNG\r\n\x1a\n"):
    Path(png_path).write_bytes(blob)
else:
    if len(blob) < 40:
        raise SystemExit("ERROR: ICO frame is shorter than a BITMAPINFOHEADER")
    bi_size, bi_width, bi_height, bi_planes, bi_bitcount, bi_compression = struct.unpack_from("<IiiHHI", blob, 0)
    if bi_size < 40 or bi_compression != 0 or bi_bitcount != 32:
        raise SystemExit(
            f"ERROR: unsupported ICO DIB header size={bi_size} bitcount={bi_bitcount} compression={bi_compression}"
        )
    img_w = bi_width
    img_h = abs(bi_height) // 2
    if img_w != width or img_h != height:
        raise SystemExit(f"ERROR: ICO frame size mismatch {img_w}x{img_h} vs {width}x{height}")
    row_bytes = img_w * 4
    xor_size = row_bytes * img_h
    pixels = blob[bi_size:bi_size + xor_size]
    if len(pixels) != xor_size:
        raise SystemExit("ERROR: truncated ICO pixel data")
    rows = []
    # DIB rows are bottom-up. Convert BGRA to RGBA.
    for y in range(img_h - 1, -1, -1):
        src = pixels[y * row_bytes:(y + 1) * row_bytes]
        row = bytearray(row_bytes)
        for x in range(img_w):
            b, g, r, a = src[x * 4:(x + 1) * 4]
            row[x * 4:(x + 1) * 4] = bytes((r, g, b, a))
        rows.append(bytes(row))
    write_png(png_path, img_w, img_h, rows)

png = Path(png_path).read_bytes()
if png[:8] != b"\x89PNG\r\n\x1a\n" or len(png) < 24:
    raise SystemExit(f"ERROR: failed to write PNG icon {png_path}")
png_w, png_h = struct.unpack(">II", png[16:24])
print(f"icon {png_w}x{png_h} from {ico_path}")
PY

ICON_SIZE="$(python3 - "${APPDIR}/autopsy.png" <<'PY'
import struct, sys
from pathlib import Path
png = Path(sys.argv[1]).read_bytes()
w, h = struct.unpack(">II", png[16:24])
if w != h:
    raise SystemExit(f"ERROR: AppImage icon must be square, got {w}x{h}")
print(w)
PY
)"
ICON_DIR="${APPDIR}/usr/share/icons/hicolor/${ICON_SIZE}x${ICON_SIZE}/apps"
mkdir -p "${ICON_DIR}"
cp -f "${APPDIR}/autopsy.png" "${ICON_DIR}/autopsy.png"
cp -f "${APPDIR}/autopsy.png" "${APPDIR}/.DirIcon"
log "Installed Autopsy icon ${ICON_SIZE}x${ICON_SIZE} from ${ICON_URL}"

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
# Both AppImages keep the 9.20 Java classes. arm64 also ships the 23.01-2.2
# native, so the rewritten Version line must name both.
SEVENZIPJBINDING_NOTE_VERSION="${SEVENZIPJBINDING_VERSION} and arm64 native ${SEVENZIPJBINDING_ARM64_NATIVE_VERSION}"
copy_component_note SevenZipJBinding.md "${SEVENZIPJBINDING_NOTE_VERSION}"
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
