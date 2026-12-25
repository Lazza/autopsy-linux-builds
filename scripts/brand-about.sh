#!/usr/bin/env bash
# Add the Linux AppImage About credit by patching LBL_Copyright in the
# unsigned Core module jar. The text is extracted from that jar, the credit
# line is inserted before the closing </div>, and the updated properties are
# written back. Autopsy's About window reads Bundle.properties from the Core
# jar, so a separate branding override is not used.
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

log "Patching About window credit in ${CORE_JAR}"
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
    '<br> Linux AppImage by: Andrea Lazzarotto '
    '<a style\\="color: \\#1E2A60;" href\\="https://andrealazzarotto.com">'
    "https://andrealazzarotto.com</a>"
)
sponsored_break = "<br><br> Sponsored by:"
sponsored_single = "<br> Sponsored by:"
credit_marker = "Linux AppImage by: Andrea Lazzarotto"
required_members = (
    bundle_dir + "Bundle.properties",
    bundle_dir + "Bundle.properties-MERGED",
)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def is_copyright_bundle(member: str) -> bool:
    if not member.startswith(bundle_dir):
        return False
    name = member[len(bundle_dir) :]
    return name == "Bundle.properties" or name == "Bundle.properties-MERGED" or (
        name.startswith("Bundle_") and name.endswith(".properties")
    )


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


def strip_existing_credit(value: str) -> str:
    start = value.find("<br><br> " + credit_marker)
    if start < 0:
        start = value.find("<br> " + credit_marker)
    if start < 0:
        start = value.find(credit_marker)
    if start < 0:
        return value
    end = value.find("</a>", start)
    if end < 0:
        raise SystemExit("ERROR: existing About credit has no closing </a>")
    return value[:start] + value[end + len("</a>") :]


def insert_credit(value: str, member: str) -> str:
    value = value.replace(sponsored_break, sponsored_single)
    if credit_html in value and ("<br><br> " + credit_marker) not in value:
        if not value.rstrip().endswith("</div>"):
            raise SystemExit(f"ERROR: {member} LBL_Copyright already branded but does not end with </div>")
        return value
    if credit_marker in value:
        value = strip_existing_credit(value)
    idx = value.rfind("</div>")
    if idx < 0:
        raise SystemExit(f"ERROR: {member} LBL_Copyright has no closing </div>")
    updated = value[:idx] + credit_html + value[idx:]
    if credit_html not in updated:
        raise SystemExit(f"ERROR: failed to insert About credit into {member}")
    if not updated.endswith("</div>"):
        raise SystemExit(f"ERROR: {member} LBL_Copyright lost its closing </div>")
    if value[:idx] not in updated:
        raise SystemExit(f"ERROR: original About HTML from {member} was not preserved")
    return updated


def patch_bundle(text: str, member: str) -> str | None:
    raw_lines = text.splitlines(keepends=True)
    found = False
    for start, end, logical in logical_lines(text):
        if property_key(logical) != "LBL_Copyright":
            continue
        found = True
        updated = insert_credit(property_value(logical), member)
        newline = "\n"
        if raw_lines[end].endswith("\r\n"):
            newline = "\r\n"
        elif raw_lines[end].endswith("\r"):
            newline = "\r"
        raw_lines[start : end + 1] = ["LBL_Copyright=" + updated + newline]
        break
    if not found:
        return None
    patched = "".join(raw_lines)
    if credit_html not in patched:
        raise SystemExit(f"ERROR: {member} is missing the About credit after patching")
    return patched


before_names: list[str]
with zipfile.ZipFile(core_jar) as zf:
    before_names = zf.namelist()
    missing = [name for name in required_members if name not in before_names]
    if missing:
        raise SystemExit(f"ERROR: {core_jar} is missing {', '.join(missing)}")

    patched_members: dict[str, bytes] = {}
    for member in before_names:
        if not is_copyright_bundle(member):
            continue
        text = zf.read(member).decode("latin1")
        patched = patch_bundle(text, member)
        if patched is None:
            continue
        patched_members[member] = patched.encode("latin1")
        print(f"Patched LBL_Copyright in {member}")

    for member in required_members:
        if member not in patched_members:
            raise SystemExit(f"ERROR: {member} has no LBL_Copyright to patch")

    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as out:
        for info in zf.infolist():
            data = patched_members.get(info.filename, zf.read(info.filename))
            out.writestr(info, data)

core_jar.write_bytes(buffer.getvalue())

if brand_jar.exists():
    brand_jar.unlink()
    print(f"Removed unused branding override {brand_jar}")

with zipfile.ZipFile(core_jar) as zf:
    after_names = zf.namelist()
    if after_names != before_names:
        raise SystemExit("ERROR: Core jar member list changed while patching About credit")
    for member in patched_members:
        text = zf.read(member).decode("latin1")
        if credit_html not in text or "</div>" not in text:
            raise SystemExit(f"ERROR: {member} is missing the patched About credit")
        if "<br><br> " + credit_marker in text:
            raise SystemExit(f"ERROR: {member} still uses a double break before the About credit")
        if sponsored_break in text:
            raise SystemExit(f"ERROR: {member} still uses a double break before Sponsored by")
        if "org/sleuthkit/autopsy/corecomponents/AboutWindowPanel.class" not in after_names:
            raise SystemExit("ERROR: Core jar lost AboutWindowPanel.class")

print(f"Patched {core_jar}")
print("Core jar sha256:", sha256(core_jar))
PY

log "About window credit patch complete"
