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

# ELF machine name expected for shipped natives (human label for logs).
elf_machine() {
  case "${1}" in
    amd64) echo "x86-64" ;;
    arm64) echo "AArch64" ;;
    *) echo "unknown" >&2; return 1 ;;
  esac
}

# Return 0 if `file` output for an ELF matches ARCH.
# `file` prints "ARM aarch64" / "x86-64"; do not require exact "AArch64".
elf_matches_arch() {
  local file_out="$1"
  local arch="$2"
  local lower
  lower="$(printf '%s' "${file_out}" | tr '[:upper:]' '[:lower:]')"
  case "${arch}" in
    amd64)
      [[ "${lower}" == *"x86-64"* || "${lower}" == *"x86_64"* ]]
      ;;
    arm64)
      # Match "aarch64", "arm aarch64", "arm64" (case-insensitive).
      [[ "${lower}" == *"aarch64"* || "${lower}" == *"arm64"* ]]
      ;;
    *)
      return 1
      ;;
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
# expected_major: 61 == Java 17. Comma-separated majors allowed (e.g. "61,52").
# Jars with zero .class entries (NetBeans wrapper modules that only ship nested
# jars/resources, e.g. org-sleuthkit-autopsy-Tika.jar) are skipped, not failed.
# Nested .jar members are inspected when the outer jar has no classes.
check_jar_class_major() {
  local jar="$1"
  local expected_major="${2:-61}"
  require_cmd python3

  python3 - "$jar" "$expected_major" <<'PY'
import io, struct, sys, zipfile

jar_path, expected_spec = sys.argv[1], sys.argv[2]
expected = {int(x) for x in expected_spec.split(",") if x.strip()}

def scan_classes(zf, label_prefix=""):
    bad = []
    checked = 0
    for name in zf.namelist():
        if not name.endswith(".class") or name.endswith("module-info.class"):
            continue
        data = zf.read(name)
        if len(data) < 8 or data[:4] != b"\xca\xfe\xba\xbe":
            continue
        major = struct.unpack(">H", data[6:8])[0]
        checked += 1
        if major not in expected:
            bad.append((f"{label_prefix}{name}", major))
            if len(bad) >= 10:
                break
    return checked, bad

bad = []
checked = 0
nested_checked = 0
with zipfile.ZipFile(jar_path) as zf:
    checked, bad = scan_classes(zf)
    if checked == 0:
        # Wrapper / resource-only module: look inside nested jars.
        for name in zf.namelist():
            if not name.endswith(".jar"):
                continue
            try:
                nested = zipfile.ZipFile(io.BytesIO(zf.read(name)))
            except zipfile.BadZipFile:
                continue
            with nested:
                n_checked, n_bad = scan_classes(nested, label_prefix=f"{name}!")
            nested_checked += n_checked
            bad.extend(n_bad)
            if len(bad) >= 10:
                break

total = checked + nested_checked
if total == 0:
    print(f"SKIP: {jar_path}: no class files (wrapper/resource jar)")
    sys.exit(0)
if bad:
    exp = ",".join(str(x) for x in sorted(expected))
    print(f"ERROR: {jar_path} has classes not at major {exp}:", file=sys.stderr)
    for name, major in bad:
        print(f"  {name}: major={major}", file=sys.stderr)
    sys.exit(1)
exp = ",".join(str(x) for x in sorted(expected))
where = f"{checked} top-level"
if nested_checked:
    where += f" + {nested_checked} nested"
print(f"OK: {jar_path}: {where} classes are major {exp}")
PY
}
