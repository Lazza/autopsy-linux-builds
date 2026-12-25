#!/usr/bin/env bash
# Official Autopsy bin/autopsy exports GDK_SCALE=2 on 192 DPI displays.
# AppRun already sets _JAVA_OPTIONS for FlatLaf, so those HiDPI branches
# append -Dsun.java2d.uiScale=2 instead of replacing _JAVA_OPTIONS.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

APPDIR="${APPDIR:?APPDIR must be set}"

LAUNCHER="${APPDIR}/bin/autopsy"
if [[ ! -f "${LAUNCHER}" ]]; then
  echo "ERROR: missing ${LAUNCHER}" >&2
  exit 1
fi

log "Patching 192 DPI scaling in ${LAUNCHER}"
python3 - "${LAUNCHER}" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
text = path.read_text()
pattern = re.compile(r"^([ \t]*)export GDK_SCALE=2[ \t]*$", re.M)
matches = list(pattern.finditer(text))
if len(matches) != 2:
    raise SystemExit(
        f"ERROR: expected 2 'export GDK_SCALE=2' lines in {path}, found {len(matches)}"
    )
if "grep Xft.dpi" not in text or "xdpyinfo" not in text:
    raise SystemExit(f"ERROR: {path} is missing the 192 DPI checks")

def replace(match: re.Match[str]) -> str:
    indent = match.group(1)
    return (
        f'{indent}_JAVA_OPTIONS="${{_JAVA_OPTIONS}} -Dsun.java2d.uiScale=2"\n'
        f"{indent}export _JAVA_OPTIONS"
    )

updated = pattern.sub(replace, text)
if pattern.search(updated):
    raise SystemExit(f"ERROR: {path} still exports GDK_SCALE=2")
if updated.count("-Dsun.java2d.uiScale=2") != 2:
    raise SystemExit(f"ERROR: {path} did not receive both uiScale appends")
if updated.count("export _JAVA_OPTIONS") != 2:
    raise SystemExit(f"ERROR: {path} did not export _JAVA_OPTIONS in both HiDPI checks")
if "grep Xft.dpi" not in updated or "xdpyinfo" not in updated:
    raise SystemExit(f"ERROR: {path} lost a 192 DPI check while patching")
path.write_text(updated)
print(f"Patched {path}")
PY

chmod a+x "${LAUNCHER}"
log "Autopsy HiDPI launcher patch complete"
