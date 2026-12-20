#!/usr/bin/env bash
# Download and unpack the official Autopsy release ZIP (no Autopsy source build).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
CACHE="${BUILD_ROOT}/cache"
DIST_PARENT="${BUILD_ROOT}/autopsy-zip"
mkdir -p "${CACHE}" "${DIST_PARENT}"

ZIP_NAME="autopsy-${AUTOPSY_VERSION}.zip"
ZIP_PATH="${CACHE}/${ZIP_NAME}"
ZIP_URL="${AUTOPSY_ZIP_URL:-https://github.com/sleuthkit/autopsy/releases/download/autopsy-${AUTOPSY_VERSION}/autopsy-${AUTOPSY_VERSION}.zip}"

if [[ ! -f "${ZIP_PATH}" ]]; then
  log "Downloading official Autopsy ZIP: ${ZIP_URL}"
  curl -fsSL -o "${ZIP_PATH}.partial" "${ZIP_URL}"
  mv "${ZIP_PATH}.partial" "${ZIP_PATH}"
else
  log "Using cached ${ZIP_NAME}"
fi

log "Unpacking ${ZIP_NAME}"
rm -rf "${DIST_PARENT}"
mkdir -p "${DIST_PARENT}"
unzip -q "${ZIP_PATH}" -d "${DIST_PARENT}"

# Official zip usually unpacks to autopsy-<version>/ (sometimes nested).
# ZIP entries often lack Unix execute bits (bin/autopsy is rw-r--r--).
DIST_DIR=""
for candidate in \
  "${DIST_PARENT}/autopsy-${AUTOPSY_VERSION}" \
  "${DIST_PARENT}/autopsy" \
  "${DIST_PARENT}"/*
do
  if [[ -d "${candidate}" && -f "${candidate}/bin/autopsy" ]]; then
    DIST_DIR="${candidate}"
    break
  fi
done

if [[ -z "${DIST_DIR}" ]]; then
  # Fallback: directory that contains autopsy/modules (-quit avoids SIGPIPE under pipefail)
  DIST_DIR="$(find "${DIST_PARENT}" -maxdepth 2 -type d -name "autopsy-${AUTOPSY_VERSION}" -print -quit 2>/dev/null || true)"
fi
if [[ -z "${DIST_DIR}" || ! -d "${DIST_DIR}" ]]; then
  echo "ERROR: could not locate Autopsy dist root inside ${ZIP_NAME}" >&2
  find "${DIST_PARENT}" -maxdepth 3 -type d -print 2>/dev/null | sed -n '1,40p' || true
  exit 1
fi

if [[ ! -f "${DIST_DIR}/bin/autopsy" ]]; then
  echo "ERROR: ${DIST_DIR}/bin/autopsy missing after unpack" >&2
  ls -la "${DIST_DIR}/bin" || true
  exit 1
fi

# Official ZIP ships Unix launchers without +x; restore execute bits before use.
log "Restoring execute bits on Unix launchers (ZIP omits +x)"
shopt -s nullglob
for f in "${DIST_DIR}/bin/"*; do
  [[ -f "${f}" ]] || continue
  case "${f}" in
    *.exe|*.bat|*.cmd|*.dll) continue ;;
  esac
  chmod a+x "${f}" || true
done
# Solr unix bins that Autopsy expects executable
if [[ -d "${DIST_DIR}/autopsy/solr/bin" ]]; then
  for f in "${DIST_DIR}/autopsy/solr/bin/"*; do
    [[ -f "${f}" ]] || continue
    case "${f}" in
      *.exe|*.bat|*.cmd|*.dll) continue ;;
    esac
    chmod a+x "${f}" || true
  done
fi
shopt -u nullglob


if [[ ! -x "${DIST_DIR}/bin/autopsy" ]]; then
  echo "ERROR: ${DIST_DIR}/bin/autopsy still not executable after chmod" >&2
  ls -la "${DIST_DIR}/bin/autopsy" || true
  exit 1
fi

echo "${DIST_DIR}" > "${BUILD_ROOT}/autopsy_dist.txt"
log "Autopsy ZIP unpacked: ${DIST_DIR}"
