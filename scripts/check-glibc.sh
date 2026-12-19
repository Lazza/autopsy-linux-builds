#!/usr/bin/env bash
# Fail if any shipped ELF .so needs GLIBC newer than the configured floor.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
APPDIR="${APPDIR:?APPDIR must be set}"
MAX="${GLIBC_MAX:-2.35}"

require_cmd objdump
require_cmd python3

log "Auditing shipped .so files for GLIBC > ${MAX}"

mapfile -t SOS < <(find "${APPDIR}" -type f \( -name "*.so" -o -name "*.so.*" \) 2>/dev/null || true)
if [[ ${#SOS[@]} -eq 0 ]]; then
  echo "ERROR: no shared libraries found under ${APPDIR}" >&2
  exit 1
fi

python3 - "${MAX}" "${SOS[@]}" <<'PY'
import re, subprocess, sys

max_version = tuple(int(x) for x in sys.argv[1].split("."))
# Pad to 3 components for comparison
max3 = (max_version + (0, 0, 0))[:3]
paths = sys.argv[2:]
pat = re.compile(r"GLIBC_(\d+)\.(\d+)(?:\.(\d+))?")
failures = []

for path in paths:
    try:
        out = subprocess.check_output(
            ["objdump", "-T", path], stderr=subprocess.DEVNULL, text=True
        )
    except (subprocess.CalledProcessError, FileNotFoundError):
        continue
    needed = set()
    for m in pat.finditer(out):
        needed.add((int(m.group(1)), int(m.group(2)), int(m.group(3) or 0)))
    too_new = sorted(v for v in needed if v > max3)
    if too_new:
        failures.append((path, too_new))

if failures:
    print(
        f"ERROR: shared libraries require GLIBC newer than {sys.argv[1]}:",
        file=sys.stderr,
    )
    for path, vers in failures:
        pretty = ", ".join(
            f"{a}.{b}" + (f".{c}" if c else "") for a, b, c in vers
        )
        print(f"  {path}: GLIBC_{pretty}", file=sys.stderr)
    sys.exit(1)

print(f"OK: {len(paths)} libraries stay within GLIBC_{sys.argv[1]}")
PY

log "glibc audit passed"
