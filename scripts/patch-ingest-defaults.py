#!/usr/bin/env python3
"""Default-disable Windows-only ingest modules in the shipped Autopsy core jar.

Autopsy enables every loaded ingest module unless its display name is in
IngestJobSettings.DEFAULT_DISABLED_MODULES. The Linux AppImage cannot start
Android Analyzer (aLEAPP), iOS Analyzer (iLEAPP), or YARA Analyzer. Add those
exact display names to the shipped set. The module factories stay registered,
so the modules remain visible. Saved user ingest settings are not touched.
"""
from __future__ import annotations

import struct
import sys
import zipfile
from pathlib import Path

CLASS_ENTRY = "org/sleuthkit/autopsy/ingest/IngestJobSettings.class"
EXTRA_NAMES = (
    "Android Analyzer (aLEAPP)",
    "iOS Analyzer (iLEAPP)",
    "YARA Analyzer",
)
# Prefix of <clinit> that builds the original three-name array, ending just
# before Stream.of. Replaced as a unit so later instructions only shift.
ORIGINAL_PREFIX = bytes.fromhex(
    "06"  # iconst_3
    "bd000a"  # anewarray java/lang/String
    "59"  # dup
    "03"  # iconst_0
    "1301ef"  # ldc_w Plaso (#495)
    "53"  # aastore
    "59"
    "04"  # iconst_1
    "1301f1"  # ldc_w Keyword Search (#497)
    "53"
    "59"
    "05"  # iconst_2
    "b801f3"  # invokestatic MalwareScanIngestModuleFactory.getDisplayName (#499)
    "53"
)
INSERT_AT = 22  # Stream.of in the original clinit
LINE_SHIFT_FROM = 22


def u2(data: bytes, i: int) -> tuple[int, int]:
    return struct.unpack_from(">H", data, i)[0], i + 2


def u4(data: bytes, i: int) -> tuple[int, int]:
    return struct.unpack_from(">I", data, i)[0], i + 4


def parse_cp(data: bytes) -> tuple[int, list, int]:
    cp_count, i = u2(data, 8)
    cp: list = [None] * cp_count
    idx = 1
    while idx < cp_count:
        tag = data[i]
        i += 1
        if tag == 1:
            ln, i = u2(data, i)
            cp[idx] = ("Utf8", data[i : i + ln])
            i += ln
        elif tag in (7, 8, 16, 19, 20):
            cp[idx] = (tag, struct.unpack_from(">H", data, i)[0])
            i += 2
        elif tag in (3, 4, 9, 10, 11, 12, 17, 18):
            cp[idx] = (tag, data[i : i + 4])
            i += 4
        elif tag in (5, 6):
            cp[idx] = (tag, data[i : i + 8])
            i += 8
            idx += 1
        elif tag == 15:
            cp[idx] = (tag, data[i : i + 3])
            i += 3
        else:
            raise SystemExit(f"unsupported constant pool tag {tag}")
        idx += 1
    return cp_count, cp, i


def utf8(cp: list, index: int) -> str:
    entry = cp[index]
    if not entry or entry[0] != "Utf8":
        raise SystemExit(f"constant {index} is not Utf8")
    return entry[1].decode()


def string_value(cp: list, index: int) -> str | None:
    entry = cp[index] if index < len(cp) else None
    if not entry or entry[0] != 8:
        return None
    return utf8(cp, entry[1])


def append_string(cp: list, value: str) -> int:
    encoded = value.encode()
    cp.append(("Utf8", encoded))
    utf_index = len(cp) - 1
    cp.append((8, utf_index))
    return len(cp) - 1


def encode_cp(cp: list) -> bytes:
    out = bytearray(struct.pack(">H", len(cp)))
    idx = 1
    while idx < len(cp):
        entry = cp[idx]
        if entry is None:
            idx += 1
            continue
        tag = entry[0]
        out.append(tag if isinstance(tag, int) else 1)
        if tag == "Utf8":
            out += struct.pack(">H", len(entry[1]))
            out += entry[1]
        elif tag in (7, 8, 16, 19, 20):
            out += struct.pack(">H", entry[1])
        elif tag in (3, 4, 9, 10, 11, 12, 15, 17, 18):
            out += entry[1]
        elif tag in (5, 6):
            out += entry[1]
            idx += 1
        else:
            raise SystemExit(f"cannot encode constant pool tag {tag}")
        idx += 1
    return bytes(out)


def ldc_w(index: int) -> bytes:
    if index > 0xFFFF:
        raise SystemExit("constant pool index does not fit ldc_w")
    return bytes([0x13]) + struct.pack(">H", index)


def replacement_prefix(name_indexes: list[int]) -> bytes:
    # Keep the original three defaults, then add the Linux-disabled modules.
    parts = [
        bytes([0x10, 6]),  # bipush 6
        bytes.fromhex("bd000a"),  # anewarray java/lang/String
        bytes([0x59, 0x03]),  # dup, iconst_0
        ldc_w(495),  # Plaso, index unchanged because new constants are appended
        bytes([0x53, 0x59, 0x04]),
        ldc_w(497),
        bytes([0x53, 0x59, 0x05]),
        bytes.fromhex("b801f3"),
        bytes([0x53]),
    ]
    for slot, index in enumerate(name_indexes, start=3):
        parts.append(bytes([0x59, 0x03 + slot]))  # dup, iconst_3..iconst_5
        parts.append(ldc_w(index))
        parts.append(bytes([0x53]))
    return b"".join(parts)


def shift_line_table(body: bytes, delta: int, malware_pc: int, stream_pc: int) -> bytes:
    count, i = u2(body, 0)
    out = bytearray(struct.pack(">H", count))
    for _ in range(count):
        pc, i = u2(body, i)
        line, i = u2(body, i)
        if pc == 18:
            pc = malware_pc
        elif pc >= LINE_SHIFT_FROM:
            pc += delta
            if pc == stream_pc - delta:
                pc = stream_pc
        out += struct.pack(">HH", pc, line)
    if i != len(body):
        raise SystemExit("LineNumberTable length mismatch")
    return bytes(out)


def patch_class(data: bytes) -> bytes:
    if data[:4] != b"\xca\xfe\xba\xbe":
        raise SystemExit("not a class file")
    cp_count, cp, after_cp = parse_cp(data)
    if cp_count != 682:
        # A previous patch appends constants. Detect the finished state below.
        pass
    existing = {string_value(cp, n) for n in range(len(cp)) if string_value(cp, n)}
    if all(name in existing for name in EXTRA_NAMES):
        raise SystemExit("already patched")

    if string_value(cp, 495) != "Plaso" or string_value(cp, 497) != "Keyword Search":
        raise SystemExit("unexpected IngestJobSettings constant pool")

    name_indexes = [append_string(cp, name) for name in EXTRA_NAMES]
    new_prefix = replacement_prefix(name_indexes)
    delta = len(new_prefix) - len(ORIGINAL_PREFIX)
    if delta <= 0:
        raise SystemExit("patched prefix did not grow")

    # Walk the class to the <clinit> Code attribute and rewrite it.
    i = after_cp
    i += 6
    ifc, i = u2(data, i)
    i += 2 * ifc

    def skip_members(i: int, count: int) -> int:
        for _ in range(count):
            i += 6
            ac, i = u2(data, i)
            for _a in range(ac):
                i += 2
                ln, i = u4(data, i)
                i += ln
        return i

    fields, i = u2(data, i)
    i = skip_members(i, fields)
    methods, i = u2(data, i)
    method_start = i

    # Rebuild from the original bytes, substituting the constant pool and clinit.
    # Find clinit by scanning methods.
    found = False
    scan = method_start
    clinit_code_attr = None  # (attr_header_offset, attr_len, body)
    for _ in range(methods):
        scan += 2
        name_i, scan = u2(data, scan)
        desc_i, scan = u2(data, scan)
        ac, scan = u2(data, scan)
        is_clinit = utf8(cp, name_i) == "<clinit>" and utf8(cp, desc_i) == "()V"
        for _a in range(ac):
            attr_at = scan
            an, scan = u2(data, scan)
            ln, scan = u4(data, scan)
            if is_clinit and utf8(cp, an) == "Code":
                clinit_code_attr = (attr_at, ln, data[scan : scan + ln])
                found = True
            scan += ln
    if not found or clinit_code_attr is None:
        raise SystemExit("IngestJobSettings.<clinit> Code attribute not found")

    attr_at, attr_len, body = clinit_code_attr
    max_stack, j = u2(body, 0)
    max_locals, j = u2(body, j)
    code_len, j = u4(body, j)
    code = body[j : j + code_len]
    j += code_len
    if code[: len(ORIGINAL_PREFIX)] != ORIGINAL_PREFIX:
        raise SystemExit("IngestJobSettings.<clinit> no longer matches the expected default set")
    if code[INSERT_AT : INSERT_AT + 3] != bytes.fromhex("b801f8"):
        raise SystemExit("unexpected instruction after the default module array")

    new_code = new_prefix + code[INSERT_AT:]
    malware_pc = 19
    stream_pc = len(new_prefix)

    exc_count, j = u2(body, j)
    if exc_count:
        raise SystemExit("unexpected exception table in <clinit>")
    sub_count, j = u2(body, j)
    new_subs = bytearray()
    for _ in range(sub_count):
        sn, j = u2(body, j)
        sl, j = u4(body, j)
        sub = body[j : j + sl]
        j += sl
        if utf8(cp, sn) == "LineNumberTable":
            sub = shift_line_table(sub, delta, malware_pc, stream_pc)
        elif utf8(cp, sn) in ("StackMapTable", "LocalVariableTable", "LocalVariableTypeTable"):
            raise SystemExit(f"unexpected {utf8(cp, sn)} in <clinit>")
        new_subs += struct.pack(">H", sn)
        new_subs += struct.pack(">I", len(sub))
        new_subs += sub
    if j != len(body):
        raise SystemExit("<clinit> Code attribute length mismatch")

    new_body = bytearray()
    new_body += struct.pack(">HH", max_stack, max_locals)
    new_body += struct.pack(">I", len(new_code))
    new_body += new_code
    new_body += struct.pack(">H", 0)
    new_body += struct.pack(">H", sub_count)
    new_body += new_subs

    new_cp = encode_cp(cp)
    # Original class layout: magic+version (8) + cp + remainder after cp.
    # Replace cp, then rewrite the Code attribute length and body in the remainder.
    remainder = bytearray(data[after_cp:])
    # Attribute offsets were measured in the original file. Convert to remainder offset.
    rem_attr = attr_at - after_cp
    # attr_at points at the name index; length is at attr_at+2, body follows.
    if data[attr_at : attr_at + 2] != remainder[rem_attr : rem_attr + 2]:
        raise SystemExit("Code attribute offset drifted")
    old_attr_total = 6 + attr_len
    new_attr = bytearray(remainder[rem_attr : rem_attr + 2])
    new_attr += struct.pack(">I", len(new_body))
    new_attr += new_body
    remainder[rem_attr : rem_attr + old_attr_total] = new_attr
    return data[:8] + new_cp + bytes(remainder)


def patch_jar(jar_path: Path) -> None:
    with zipfile.ZipFile(jar_path, "r") as src:
        try:
            original = src.read(CLASS_ENTRY)
        except KeyError as exc:
            raise SystemExit(f"{jar_path} is missing {CLASS_ENTRY}") from exc
        patched = patch_class(original)
        tmp = jar_path.with_suffix(".jar.tmp")
        with zipfile.ZipFile(tmp, "w") as dst:
            for info in src.infolist():
                payload = patched if info.filename == CLASS_ENTRY else src.read(info.filename)
                dst.writestr(info, payload)
    tmp.replace(jar_path)


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} autopsy/modules/org-sleuthkit-autopsy-core.jar")
    jar_path = Path(sys.argv[1])
    if not jar_path.is_file():
        raise SystemExit(f"missing {jar_path}")
    patch_jar(jar_path)
    print(f"Patched DEFAULT_DISABLED_MODULES in {jar_path}")


if __name__ == "__main__":
    main()
