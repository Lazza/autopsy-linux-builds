#!/usr/bin/env bash
# Remove Windows-only binaries and trees from the AppDir before packaging.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

APPDIR="${APPDIR:?APPDIR must be set}"

log "Stripping Windows-only payload from AppDir"

# Executables and scripts that only run on Windows.
find "${APPDIR}" -type f \( \
  -name '*.exe' -o -name '*.dll' -o -name '*.bat' -o -name '*.cmd' \
  -o -name '*.msi' -o -name '*.pdb' \
\) -print -delete 2>/dev/null || true

# Common Windows-only trees shipped in the Autopsy zip.
for path in \
  "${APPDIR}/autopsy/markmckinnon" \
  "${APPDIR}/autopsy/plaso" \
  "${APPDIR}/ewfexport_win32" \
  "${APPDIR}/autopsy/ewfexport_win32"
do
  if [[ -e "${path}" ]]; then
    # Keep markmckinnon if it has Linux tools; only drop obvious Windows bits.
    if [[ "${path}" == *markmckinnon* ]]; then
      find "${path}" -type f \( -name '*.exe' -o -name '*.dll' -o -name '*.bat' \) -delete 2>/dev/null || true
      continue
    fi
    log "Removing ${path#"${APPDIR}/"}"
    rm -rf "${path}"
  fi
done

# Windows natives under OpenCV / TSK NATIVELIBS inside jars are left in place
# (harmless size cost); remove loose Windows native dirs if present.
find "${APPDIR}" -type d \( \
  -iname 'win' -o -iname 'windows' -o -iname 'win32' -o -iname 'win64' \
  -o -iname 'x86_64-w64-mingw32' -o -iname 'i686-w64-mingw32' \
\) 2>/dev/null | while read -r d; do
  # Do not delete NetBeans "windows" UI packages under modules that are Java.
  case "${d}" in
    */modules/*|*/org/netbeans/*|*/org/openide/*) continue ;;
  esac
  log "Removing Windows dir ${d#"${APPDIR}/"}"
  rm -rf "${d}"
done

# Drop leftover GStreamer / JavaFX Windows natives if any loose copies exist.
find "${APPDIR}" -type f \( -name 'jfxwebkit.dll' -o -name 'glass.dll' \) -delete 2>/dev/null || true

log "Windows strip complete"
