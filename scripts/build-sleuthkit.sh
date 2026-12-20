#!/usr/bin/env bash
# Clone, patch, and source-build Sleuth Kit (native + Java bindings).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
ARCH="${ARCH:-$(detect_arch)}"
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
SRC_DIR="${BUILD_ROOT}/src"
SK_DIR="${SRC_DIR}/sleuthkit"

mkdir -p "${SRC_DIR}"

if [[ ! -d "${SK_DIR}/.git" ]]; then
  log "Cloning Sleuth Kit ${SLEUTHKIT_TAG}"
  git clone --depth 1 --branch "${SLEUTHKIT_TAG}" "${SLEUTHKIT_REPO}" "${SK_DIR}"
else
  log "Reusing existing Sleuth Kit checkout at ${SK_DIR}"
fi

cd "${SK_DIR}"

# Apply aarch64 NATIVELIBS packaging fix (idempotent).
apply_aarch64_jni_packaging() {
  local build_xml="bindings/java/build.xml"
  local unix_xml="bindings/java/build-unix.xml"

  if ! grep -q 'name="aarch64"' "${build_xml}"; then
    log "Patching ${build_xml} for aarch64 NATIVELIBS dirs"
    python3 - "${build_xml}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
needle = '<property name="i686" location="${build}/NATIVELIBS/i686"/>'
insert = needle + '\n\t<property name="aarch64" location="${build}/NATIVELIBS/aarch64"/>'
if needle not in text:
    raise SystemExit("Could not find i686 property in build.xml")
text = text.replace(needle, insert, 1)
mkdir_needle = '''\t\t<mkdir dir="${i686}"/>
\t\t<mkdir dir="${i686}/win"/>
\t\t<mkdir dir="${i686}/linux"/>'''
mkdir_insert = mkdir_needle + '''
\t\t<mkdir dir="${aarch64}"/>
\t\t<mkdir dir="${aarch64}/win"/>
\t\t<mkdir dir="${aarch64}/mac"/>
\t\t<mkdir dir="${aarch64}/linux"/>'''
if mkdir_needle not in text:
    raise SystemExit("Could not find i686 mkdir block in build.xml")
text = text.replace(mkdir_needle, mkdir_insert, 1)
path.write_text(text)
print("build.xml patched")
PY
  else
    log "build.xml already has aarch64 property"
  fi

  if ! grep -q 'aarch64}/linux/libtsk_jni' "${unix_xml}"; then
    log "Patching ${unix_xml} to copy JNI into aarch64/linux"
    python3 - "${unix_xml}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
needle = '\t\t<!-- x86 -->\n\t\t<copy file="${jni.so}" tofile="${x86}/linux/libtsk_jni.so" overwrite="true"/>'
insert = '''\t\t<!-- aarch64 (os.arch on Linux ARM64 JVMs) -->
\t\t<mkdir dir="${aarch64}/linux"/>
\t\t<copy file="${jni.so}" tofile="${aarch64}/linux/libtsk_jni.so" overwrite="true"/>
\t\t<!-- x86 -->
\t\t<copy file="${jni.so}" tofile="${x86}/linux/libtsk_jni.so" overwrite="true"/>'''
if needle not in text:
    # Fall back: insert after amd64 copy line
    amd = '\t\t<copy file="${jni.so}" tofile="${amd64}/linux/libtsk_jni.so" overwrite="true"/>'
    if amd not in text:
        raise SystemExit("Could not find copy targets in build-unix.xml")
    text = text.replace(
        amd,
        amd + '\n\t\t<!-- aarch64 (os.arch on Linux ARM64 JVMs) -->\n'
             '\t\t<mkdir dir="${aarch64}/linux"/>\n'
             '\t\t<copy file="${jni.so}" tofile="${aarch64}/linux/libtsk_jni.so" overwrite="true"/>',
        1,
    )
else:
    text = text.replace(needle, insert, 1)
path.write_text(text)
print("build-unix.xml patched")
PY
  else
    log "build-unix.xml already copies to aarch64/linux"
  fi
}

apply_aarch64_jni_packaging

# Also keep a reference patch file applied when possible (best-effort).
if [[ -f "${REPO_ROOT}/patches/sleuthkit/0001-copy-linux-jni-to-aarch64.patch" ]]; then
  log "Reference patch present under patches/sleuthkit/ (applied via script edits above)"
fi

export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-${OPENJDK_MAJOR:-21}-openjdk-$(dpkg --print-architecture)}"
export PATH="${JAVA_HOME}/bin:${PATH}"
log "Compiling Sleuth Kit with $(javac -version 2>&1) (expect class major ${OPENJDK_CLASS_MAJOR:-65})"

if [[ ! -f Makefile ]]; then
  log "Bootstrapping and configuring Sleuth Kit"
  if [[ -x ./bootstrap ]]; then
    ./bootstrap
  elif [[ -x ./autogen.sh ]]; then
    ./autogen.sh
  else
    autoreconf -fi
  fi
  ./configure --prefix=/usr/local --enable-java
fi

# Build libtsk + JNI only. Top-level `make` also enters case-uco/java and runs
# the NetBeans default target (tests), which needs Ant's junit task and is
# unnecessary for the AppImage. Build case-uco separately with `ant jar`.
log "Building Sleuth Kit natives (tsk + bindings/java JNI)"
make -j"$(nproc)" -C tsk
make -j"$(nproc)" -C bindings/java
make install -C tsk
# Install JNI lib if the bindings Makefile provides install
make install -C bindings/java 2>/dev/null || true
ldconfig || true

log "Building Sleuth Kit Java bindings jar"
(
  cd bindings/java
  ant -q clean dist
)

SK_JAR="bindings/java/dist/sleuthkit-${SLEUTHKIT_VERSION}.jar"
if [[ ! -f "${SK_JAR}" ]]; then
  echo "Missing ${SK_JAR}" >&2
  exit 1
fi

# Verify JNI landed under the expected NATIVELIBS path for this arch.
case "${ARCH}" in
  amd64) jni_path="NATIVELIBS/amd64/linux/libtsk_jni.so" ;;
  arm64) jni_path="NATIVELIBS/aarch64/linux/libtsk_jni.so" ;;
esac

if ! jar tf "${SK_JAR}" | grep -q "${jni_path}"; then
  echo "ERROR: ${SK_JAR} is missing ${jni_path}" >&2
  jar tf "${SK_JAR}" | grep NATIVELIBS || true
  exit 1
fi
log "Found ${jni_path} inside ${SK_JAR}"

check_jar_class_major "${SK_JAR}" "${OPENJDK_CLASS_MAJOR:-65}"

log "Building Sleuth Kit case-uco Java module (jar only; skip tests)"
(
  cd case-uco/java
  # NetBeans "default" runs tests and needs Ant junit; we only need the jar.
  ant -q clean
  ant -q jar
)

CASEUCO_JAR=""
for candidate in \
  "case-uco/java/dist/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar" \
  "case-uco/java/dist/SleuthkitCaseUco.jar" \
  "case-uco/java/dist/"*.jar
do
  if [[ -f "${candidate}" ]]; then
    CASEUCO_JAR="${candidate}"
    break
  fi
done

# NetBeans ant may write to build/ or dist with different names; locate it.
if [[ -z "${CASEUCO_JAR}" ]]; then
  CASEUCO_JAR="$(find case-uco/java \( -name "sleuthkit-caseuco*.jar" -o -name "*caseuco*.jar" \) -print -quit 2>/dev/null || true)"
fi

if [[ -z "${CASEUCO_JAR}" || ! -f "${CASEUCO_JAR}" ]]; then
  echo "ERROR: could not locate case-uco jar after build" >&2
  find case-uco/java -name "*.jar" 2>/dev/null || true
  exit 1
fi

# Normalize name for Autopsy Core expectations.
mkdir -p "${BUILD_ROOT}/jars"
cp -f "${SK_JAR}" "${BUILD_ROOT}/jars/sleuthkit-${SLEUTHKIT_VERSION}.jar"
cp -f "${CASEUCO_JAR}" "${BUILD_ROOT}/jars/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar"

# case-uco often ships older bytecode; accept 52/61/65.
check_jar_class_major "${BUILD_ROOT}/jars/sleuthkit-caseuco-${SLEUTHKIT_VERSION}.jar" "52,61,65"

export TSK_HOME="${SK_DIR}"
echo "${TSK_HOME}" > "${BUILD_ROOT}/tsk_home.txt"

log "Sleuth Kit build complete. TSK_HOME=${TSK_HOME}"
