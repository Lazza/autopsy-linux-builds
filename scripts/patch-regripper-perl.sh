#!/usr/bin/env bash
# Autopsy 4.23.1 starts RegRipper with /usr/bin/perl or /usr/local/bin/perl.
# Recompile ExtractRegistry so Linux searches PATH first and can use the
# interpreter shipped in the AppImage.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

load_versions
BUILD_ROOT="${BUILD_ROOT:?BUILD_ROOT must be set}"
APPDIR="${APPDIR:?APPDIR must be set}"

require_cmd curl
require_cmd javac
require_cmd jar
require_cmd python3

RR_JAR="${APPDIR}/autopsy/modules/org-sleuthkit-autopsy-recentactivity.jar"
if [[ ! -f "${RR_JAR}" ]]; then
  echo "ERROR: missing ${RR_JAR}" >&2
  exit 1
fi

WORKDIR="${BUILD_ROOT}/regripper-perl-patch"
rm -rf "${WORKDIR}"
mkdir -p "${WORKDIR}/src/org/sleuthkit/autopsy/recentactivity" "${WORKDIR}/classes"

SRC_URL="https://raw.githubusercontent.com/sleuthkit/autopsy/autopsy-${AUTOPSY_VERSION}/RecentActivity/src/org/sleuthkit/autopsy/recentactivity/ExtractRegistry.java"
SRC="${WORKDIR}/src/org/sleuthkit/autopsy/recentactivity/ExtractRegistry.java"
log "Downloading ExtractRegistry.java for Autopsy ${AUTOPSY_VERSION}"
curl -fsSL -o "${SRC}" "${SRC_URL}"

python3 - "${SRC}" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()
old = """            String perl;
            File usrBin = new File("/usr/bin/perl");
            File usrLocalBin = new File("/usr/local/bin/perl");
            if (usrBin.canExecute() && usrBin.exists() && !usrBin.isDirectory()) {
                perl = "/usr/bin/perl";
            } else if (usrLocalBin.canExecute() && usrLocalBin.exists() && !usrLocalBin.isDirectory()) {
                perl = "/usr/local/bin/perl";
            } else {
                throw new IngestModuleException("perl not found in your system");
            }
"""
new = """            String perl = null;
            String pathEnv = System.getenv("PATH");
            if (pathEnv != null) {
                for (String dirName : pathEnv.split(File.pathSeparator)) {
                    File candidate = new File(dirName, "perl");
                    if (candidate.canExecute() && candidate.exists() && !candidate.isDirectory()) {
                        perl = candidate.getAbsolutePath();
                        break;
                    }
                }
            }
            if (perl == null) {
                File usrBin = new File("/usr/bin/perl");
                File usrLocalBin = new File("/usr/local/bin/perl");
                if (usrBin.canExecute() && usrBin.exists() && !usrBin.isDirectory()) {
                    perl = "/usr/bin/perl";
                } else if (usrLocalBin.canExecute() && usrLocalBin.exists() && !usrLocalBin.isDirectory()) {
                    perl = "/usr/local/bin/perl";
                } else {
                    throw new IngestModuleException("perl not found in your system");
                }
            }
"""
if old not in text:
    raise SystemExit("ERROR: ExtractRegistry.java no longer contains the expected Perl lookup")
path.write_text(text.replace(old, new, 1))
print("Patched ExtractRegistry Perl lookup to search PATH first")
PY

# Compile against the jars already unpacked into the AppDir.
CP="$(find "${APPDIR}" -name '*.jar' -print | paste -sd: -)"
if [[ -z "${CP}" ]]; then
  echo "ERROR: no jars found under ${APPDIR} for ExtractRegistry compile" >&2
  exit 1
fi
javac --release 17 -proc:none -cp "${CP}" -d "${WORKDIR}/classes" "${SRC}"

# Keep the unsigned Recent Activity jar in sync, including inner classes.
(
  cd "${WORKDIR}/classes"
  jar uf "${RR_JAR}" \
    org/sleuthkit/autopsy/recentactivity/ExtractRegistry.class \
    org/sleuthkit/autopsy/recentactivity/ExtractRegistry\$OSInfo.class \
    org/sleuthkit/autopsy/recentactivity/ExtractRegistry\$RegOutputFiles.class
)

if ! javap -classpath "${RR_JAR}" -c org.sleuthkit.autopsy.recentactivity.ExtractRegistry | grep -q 'String PATH'; then
  echo "ERROR: patched ExtractRegistry does not search PATH for perl" >&2
  exit 1
fi
log "Patched Recent Activity to launch perl from PATH"
