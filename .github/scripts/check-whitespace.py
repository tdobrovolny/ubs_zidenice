#!/usr/bin/env python3
"""Check or normalize line endings and trailing whitespace in text files."""

import argparse
from codecs import BOM_UTF16_BE, BOM_UTF16_LE
from pathlib import Path


def normalize(content: bytes, markdown: bool) -> bytes:
    lines = content.replace(b"\r\n", b"\n").replace(b"\r", b"\n").split(b"\n")
    for index, line in enumerate(lines):
        trimmed = line.rstrip()
        if markdown and trimmed and line.endswith(b"  "):
            trimmed += b"  "
        lines[index] = trimmed

    text = b"\n".join(lines).rstrip(b"\n")
    return text + b"\n" if text else b""


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fix", action="store_true", help="rewrite files in place")
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args()

    failed = False
    for path in args.files:
        try:
            content = path.read_bytes()
            if b"\0" in content or content.startswith((BOM_UTF16_LE, BOM_UTF16_BE)):
                continue
            normalized = normalize(content, path.suffix.lower() == ".md")
            if normalized == content:
                continue
            if args.fix:
                path.write_bytes(normalized)
                print(f"{path}: normalized whitespace")
            else:
                print(f"{path}: expected LF, a single final newline, and no extra trailing whitespace")
                failed = True
        except OSError as error:
            print(error)
            failed = True

    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
