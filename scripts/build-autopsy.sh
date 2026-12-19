#!/usr/bin/env bash
# Clone and source-build Autopsy; produce the release zip layout.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
ARCH="${ARCH:-$(detect_arch)}"
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
SRC_DIR="${BUILD_ROOT}/src"
AU_DIR="${SRC_DIR}/autopsy"

if [[ -f "${BUILD_ROOT}/tsk_home.txt" ]]; then
  TSK_HOME="$(cat "${BUILD_ROOT}/tsk_home.txt")"
fi
export TSK_HOME="${TSK_HOME:?TSK_HOME must be set}"

export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-17-openjdk-$(dpkg --print-architecture)}"
export PATH="${JAVA_HOME}/bin:${PATH}"

mkdir -p "${SRC_DIR}"

if [[ ! -d "${AU_DIR}/.git" ]]; then
  log "Cloning Autopsy ${AUTOPSY_TAG}"
  git clone --depth 1 --branch "${AUTOPSY_TAG}" "${AUTOPSY_REPO}" "${AU_DIR}"
else
  log "Reusing existing Autopsy checkout at ${AU_DIR}"
fi

cd "${AU_DIR}"

# Install source-built Sleuth Kit jars where Autopsy Core expects them.
EXT_DIR="${AU_DIR}/Core/release/modules/ext"
mkdir -p "${EXT_DIR}"
cp -f "${BUILD_ROOT}/jars/sleuthkit-${SLEUTHKIT_VERSION}.jar" \
  "${EXT_DIR}/sleuthkit-${SLEUTHKIT_VERSION}.jar"
cp -f "${BUILD_ROOT}/jars/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar" \
  "${EXT_DIR}/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar"
log "Installed Sleuth Kit jars into ${EXT_DIR}"

# On arm64, rewrite CoreLibs ivy.xml so OpenJFX classifier jars match aarch64.
# Autopsy upstream only requests linux/mac/win; linux is x86_64.
if [[ "${ARCH}" == "arm64" ]]; then
  IVY_XML="${AU_DIR}/CoreLibs/ivy.xml"
  if grep -q 'e:classifier="linux"' "${IVY_XML}" && ! grep -q 'linux-aarch64' "${IVY_XML}"; then
    log "Patching CoreLibs/ivy.xml to use linux-aarch64 OpenJFX classifiers"
    sed -i 's/e:classifier="linux"/e:classifier="linux-aarch64"/g' "${IVY_XML}"
  fi
fi

log "Building Autopsy (ant build-zip)"
# Non-interactive: set version and release type on the command line.
ant -Dbuild.type=RELEASE -Dapp.version="${AUTOPSY_VERSION}" build-zip

DIST_DIR="${AU_DIR}/dist/autopsy-${AUTOPSY_VERSION}"
if [[ ! -d "${DIST_DIR}" ]]; then
  # Fallback: find the versioned directory
  DIST_DIR="$(find "${AU_DIR}/dist" -maxdepth 1 -type d -name "autopsy-*" | head -1 || true)"
fi
if [[ -z "${DIST_DIR}" || ! -d "${DIST_DIR}" ]]; then
  echo "ERROR: Autopsy dist directory not found under ${AU_DIR}/dist" >&2
  ls -la "${AU_DIR}/dist" || true
  exit 1
fi

# Ensure Sleuth Kit jar inside the dist matches our source-built jar
# (unix_setup would normally copy it; we do it here for packaging).
mkdir -p "${DIST_DIR}/autopsy/modules/ext"
cp -f "${BUILD_ROOT}/jars/sleuthkit-${SLEUTHKIT_VERSION}.jar" \
  "${DIST_DIR}/autopsy/modules/ext/sleuthkit-${SLEUTHKIT_VERSION}.jar"
cp -f "${BUILD_ROOT}/jars/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar" \
  "${DIST_DIR}/autopsy/modules/ext/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar"

# Make launchers and Solr scripts executable
chmod a+x "${DIST_DIR}/bin/autopsy" || true
chmod -R a+x "${DIST_DIR}/autopsy/solr/bin" 2>/dev/null || true
chmod a+x "${DIST_DIR}/autopsy/markmckinnon/"* 2>/dev/null || true

# Verify Autopsy module jars are Java 17 bytecode (major 61).
log "Checking Autopsy module class-file versions"
mapfile -t MODULE_JARS < <(find "${DIST_DIR}/autopsy/modules" -maxdepth 1 -name "org-sleuthkit-autopsy-*.jar" 2>/dev/null || true)
if [[ ${#MODULE_JARS[@]} -eq 0 ]]; then
  mapfile -t MODULE_JARS < <(find "${DIST_DIR}" -name "org-sleuthkit-autopsy-core.jar" 2>/dev/null || true)
fi
if [[ ${#MODULE_JARS[@]} -eq 0 ]]; then
  echo "ERROR: no Autopsy module jars found to check" >&2
  find "${DIST_DIR}" -name "*.jar" | head -50
  exit 1
fi
for jar in "${MODULE_JARS[@]}"; do
  check_jar_class_major "${jar}" 61
done

# Double-check Sleuth Kit jar inside dist.
check_jar_class_major "${DIST_DIR}/autopsy/modules/ext/sleuthkit-${SLEUTHKIT_VERSION}.jar" 61

echo "${DIST_DIR}" > "${BUILD_ROOT}/autopsy_dist.txt"
log "Autopsy build complete: ${DIST_DIR}"
