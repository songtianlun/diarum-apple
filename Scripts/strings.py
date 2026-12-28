#!/usr/bin/env python3
"""Checks that every Chinese string in the app has an English translation.

    python3 Scripts/strings.py
"""
import json
import pathlib
import re
import sys

root = pathlib.Path(__file__).parent.parent / "Diarum"
catalog = json.loads((root / "Localizable.xcstrings").read_text())["strings"]


def literals(source):
    """String literals of Swift source, with interpolations as "\\0"."""
    i = 0
    while i < len(source):
        if source.startswith("//", i):
            i = source.find("\n", i)
            if i < 0:
                return
        elif source[i] == '"':
            text, i = "", i + 1
            while source[i] != '"':
                if source.startswith("\\(", i):
                    depth, i = 1, i + 2
                    while depth:
                        depth += {"(": 1, ")": -1}.get(source[i], 0)
                        i += 1
                    text += "\0"
                else:
                    text += source[i]
                    i += 1
            yield text
        i += 1


known = {re.sub(r"%(lld|@)", "\0", key) for key in catalog}
used = {text for file in root.rglob("*.swift") for text in literals(file.read_text()) if re.search("[\u4e00-\u9fff]", text)}
missing = sorted(used - known)
unused = sorted(known - used)
for title, items in (("missing", missing), ("unused", unused)):
    for item in items:
        print(f"{title}: {item!r}")
sys.exit(bool(missing or unused))
