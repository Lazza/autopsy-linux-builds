#!/usr/bin/env bash
# Shared helpers for Autopsy AppImage build scripts.
# shellcheck disable=SC2034

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

detect_arch() {
  local m
  m="$(uname -m)"
  case "${m}" in
    x86_64|amd64)
      echo "amd64"
      ;;
    aarch64|arm64)
      echo "arm64"
      ;;
    *)
      echo "Unsupported architecture: ${m}" >&2
      return 1
      ;;
  esac
}

# Map our ARCH to Temurin / Adoptium API arch names.
temurin_arch() {
  case "${1}" in
    amd64) echo "x64" ;;
    arm64) echo "aarch64" ;;
    *) echo "unknown" >&2; return 1 ;;
  esac
}

# OpenJFX Maven classifier for the current ARCH.
openjfx_classifier() {
  case "${1}" in
    amd64) echo "linux" ;;
    arm64) echo "linux-aarch64" ;;
    *) echo "unknown" >&2; return 1 ;;
  esac
}

# appimagetool binary suffix
appimagetool_arch() {
  case "${1}" in
    amd64) echo "x86_64" ;;
    arm64) echo "aarch64" ;;
    *) echo "unknown" >&2; return 1 ;;
  esac
}

# ELF machine name expected for shipped natives
elf_machine() {
  case "${1}" in
    amd64) echo "x86-64" ;;
    arm64) echo "AArch64" ;;
    *) echo "unknown" >&2; return 1 ;;
  esac
}

load_versions() {
  local versions_file="${REPO_ROOT}/config/versions.env"
  if [[ ! -f "${versions_file}" ]]; then
    echo "Missing ${versions_file}" >&2
    return 1
  fi
  # shellcheck disable=SC1090
  set -a
  # shellcheck disable=SC1091
  source "${versions_file}"
  set +a
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Required command not found: $1" >&2
    return 1
  }
}

log() {
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
}

# Fail if a JAR contains class files with a major version other than expected.
# expected_major: 61 == Java 17
check_jar_class_major() {
  local jar="$1"
  local expected_major="${2:-61}"
  require_cmd javap
  require_cmd jar
  require_cmd python3

  python3 - "$jar" "$expected_major" <<'PY'
import struct, sys, zipfile

jar_path, expected = sys.argv[1], int(sys.argv[2])
bad = []
checked = 0
with zipfile.ZipFile(jar_path) as zf:
    for name in zf.namelist():
        if not name.endswith(".class") or name.endswith("module-info.class"):
            continue
        data = zf.read(name)
        if len(data) < 8 or data[:4] != b"\xca\xfe\xba\xbe":
            continue
        major = struct.unpack(">H", data[6:8])[0]
        checked += 1
        if major != expected:
            bad.append((name, major))
            if len(bad) >= 10:
                break

if checked == 0:
    print(f"ERROR: no class files found in {jar_path}", file=sys.stderr)
    sys.exit(1)
if bad:
    print(f"ERROR: {jar_path} has classes not at major {expected}:", file=sys.stderr)
    for name, major in bad:
        print(f"  {name}: major={major}", file=sys.stderr)
    sys.exit(1)
print(f"OK: {jar_path}: {checked} classes are major {expected}")
PY
}
