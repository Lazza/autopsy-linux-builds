#!/usr/bin/env bash
# Add the Linux AppImage About credit through a NetBeans branding bundle.
# The original Core module jar is left unchanged. LBL_Copyright is extracted
# from that jar, the credit line is inserted before the closing </div>, and
# the branded properties are packed as modules/locale/org-sleuthkit-autopsy-core_autopsy.jar.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

APPDIR="${APPDIR:?APPDIR must be set}"

require_cmd python3

CORE_JAR="${APPDIR}/autopsy/modules/org-sleuthkit-autopsy-core.jar"
BRAND_JAR="${APPDIR}/autopsy/modules/locale/org-sleuthkit-autopsy-core_autopsy.jar"

if [[ ! -f "${CORE_JAR}" ]]; then
  echo "ERROR: missing ${CORE_JAR}" >&2
  exit 1
fi

mkdir -p "$(dirname "${BRAND_JAR}")"

log "Branding About window credit from ${CORE_JAR}"
python3 - "${CORE_JAR}" "${BRAND_JAR}" <<'PY'
import hashlib
import io
import sys
import zipfile
from pathlib import Path

core_jar = Path(sys.argv[1])
brand_jar = Path(sys.argv[2])
bundle_dir = "org/sleuthkit/autopsy/corecomponents/"
credit_href = "https://andrealazzarotto.com"
credit_html = (
    '<br><br> Linux AppImage by: Andrea Lazzarotto '
    '<a style\\="color: \\#1E2A60;" href\\="https://andrealazzarotto.com">'
    "www.andrealazzarotto.com</a>"
)
credit_marker = "Linux AppImage by: Andrea Lazzarotto"


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def branded_name(member: str) -> str | None:
    prefix = bundle_dir + "Bundle"
    if not member.startswith(prefix) or not member.endswith(".properties"):
        return None
    suffix = member[len(prefix) : -len(".properties")]
    if suffix == "":
        return bundle_dir + "Bundle_autopsy.properties"
    if suffix.startswith("_") and suffix[1:] and "_" not in suffix[1:]:
        return bundle_dir + "Bundle_autopsy" + suffix + ".properties"
    return None


def logical_lines(text: str):
    raw_lines = text.splitlines(keepends=True)
    i = 0
    while i < len(raw_lines):
        start = i
        line = raw_lines[i]
        stripped = line.rstrip("\r\n")
        while stripped.endswith("\\") and not stripped.endswith("\\\\") and i + 1 < len(raw_lines):
            i += 1
            stripped = stripped[:-1] + raw_lines[i].rstrip("\r\n").lstrip()
        yield start, i, stripped
        i += 1


def property_key(logical: str) -> str | None:
    if not logical or logical.lstrip().startswith(("#", "!")):
        return None
    body = logical.lstrip()
    for sep in ("=", ":"):
        if sep in body:
            key = body.split(sep, 1)[0].strip()
            return key or None
    key = body.split(None, 1)[0].strip()
    return key or None


def property_value(logical: str) -> str:
    body = logical.lstrip()
    for sep in ("=", ":"):
        if sep in body:
            return body.split(sep, 1)[1]
    parts = body.split(None, 1)
    return parts[1] if len(parts) == 2 else ""


def insert_credit(value: str, member: str) -> str:
    if credit_marker in value and credit_href in value:
        if not value.rstrip().endswith("</div>"):
            raise SystemExit(f"ERROR: {member} LBL_Copyright already branded but does not end with </div>")
        return value
    idx = value.rfind("</div>")
    if idx < 0:
        raise SystemExit(f"ERROR: {member} LBL_Copyright has no closing </div>")
    updated = value[:idx] + credit_html + value[idx:]
    if credit_href not in updated or credit_marker not in updated:
        raise SystemExit(f"ERROR: failed to insert About credit into {member}")
    if not updated.endswith("</div>"):
        raise SystemExit(f"ERROR: {member} LBL_Copyright lost its closing </div>")
    if value[:idx] not in updated:
        raise SystemExit(f"ERROR: original About HTML from {member} was not preserved")
    return updated


before = sha256(core_jar)
branded_files: dict[str, str] = {}

with zipfile.ZipFile(core_jar) as zf:
    members = [
        name
        for name in zf.namelist()
        if branded_name(name) is not None
    ]
    if bundle_dir + "Bundle.properties" not in members:
        raise SystemExit(f"ERROR: {core_jar} is missing {bundle_dir}Bundle.properties")

    for member in sorted(members):
        text = zf.read(member).decode("latin1")
        found = None
        for _start, _end, logical in logical_lines(text):
            if property_key(logical) == "LBL_Copyright":
                found = property_value(logical)
                break
        if found is None:
            continue
        updated = insert_credit(found, member)
        out_name = branded_name(member)
        branded_files[out_name] = (
            "# Generated from "
            + member
            + " in org-sleuthkit-autopsy-core.jar\n"
            + "LBL_Copyright="
            + updated
            + "\n"
        )
        print(f"Extracted LBL_Copyright from {member} -> {out_name}")

if bundle_dir + "Bundle_autopsy.properties" not in branded_files:
    raise SystemExit("ERROR: default Bundle.properties has no LBL_Copyright")

buffer = io.BytesIO()
with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_DEFLATED) as out:
    for name, content in branded_files.items():
        out.writestr(name, content.encode("latin1"))
brand_jar.write_bytes(buffer.getvalue())

after = sha256(core_jar)
if after != before:
    raise SystemExit("ERROR: org-sleuthkit-autopsy-core.jar changed during About branding")

with zipfile.ZipFile(brand_jar) as zf:
    packed = zf.read(bundle_dir + "Bundle_autopsy.properties").decode("latin1")
if credit_href not in packed or credit_marker not in packed or "</div>" not in packed:
    raise SystemExit(f"ERROR: {brand_jar} is missing the branded About credit")

print(f"Wrote {brand_jar}")
print("Core jar unchanged:", before)
PY

log "About window branding complete"
