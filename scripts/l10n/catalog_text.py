#!/usr/bin/env python3
"""Adds translations to String Catalogs (`*.xcstrings`) without reformatting them.

The committed catalogs mix two JSON styles (Xcode's `"key" : value` and the plain
`"key": value`), sometimes in one file. Loading a catalog and dumping it again would
rewrite every line. This module instead finds, by position, the `localizations` object
of each entry and inserts the new language there as text, in the separator style of the
lines around it and in sorted position (Xcode keeps language keys sorted), so a diff
shows only the added language.

Translations come as a JSON file `{key: value}` for one catalog and language. A value is
a string, or for a pluralized entry an object of plural categories (`{"other": "…"}`;
languages without a singular form such as zh, ja, ko need only `other`). Each added
text is written with state `translated`.

Usage:
  python3 scripts/l10n/catalog_text.py apply <catalog> <language> <translations.json>
  python3 scripts/l10n/catalog_text.py export <catalog> [language ...]   (English and given
      languages per key, for translators; JSON on stdout)
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path


class Span:
    """A JSON value's position in the text: `start` and `end` (exclusive) offsets, and for
    an object its members as `(key, key_start, value_span)`."""

    def __init__(self, start: int, end: int, members: list[tuple[str, int, "Span"]] | None = None):
        self.start, self.end, self.members = start, end, members

    def member(self, key: str) -> "Span | None":
        for name, _, value in self.members or []:
            if name == key:
                return value
        return None


_WS = re.compile(r"\s*")
_NUMBER = re.compile(r"-?\d+(\.\d+)?([eE][-+]?\d+)?")


def _skip(text: str, i: int) -> int:
    return _WS.match(text, i).end()


def _string(text: str, i: int) -> tuple[str, int]:
    end = i + 1
    while text[end] != '"':
        end += 2 if text[end] == "\\" else 1
    return json.loads(text[i:end + 1]), end + 1


def parse(text: str, i: int = 0) -> Span:
    """The span of the JSON value at `i` (whitespace before it skipped)."""
    i = _skip(text, i)
    c = text[i]
    if c == "{":
        members, j = [], _skip(text, i + 1)
        if text[j] == "}":
            return Span(i, j + 1, members)
        while True:
            key_start = j
            key, j = _string(text, j)
            j = _skip(text, j)
            assert text[j] == ":", f"expected ':' at {j}"
            value = parse(text, j + 1)
            members.append((key, key_start, value))
            j = _skip(text, value.end)
            if text[j] == ",":
                j = _skip(text, j + 1)
                continue
            assert text[j] == "}", f"expected '}}' at {j}"
            return Span(i, j + 1, members)
    if c == "[":
        j = _skip(text, i + 1)
        if text[j] == "]":
            return Span(i, j + 1)
        while True:
            value = parse(text, j)
            j = _skip(text, value.end)
            if text[j] == ",":
                j += 1
                continue
            return Span(i, j + 1)
    if c == '"':
        _, j = _string(text, i)
        return Span(i, j)
    for literal in ("true", "false", "null"):
        if text.startswith(literal, i):
            return Span(i, i + len(literal))
    match = _NUMBER.match(text, i)
    assert match, f"unexpected character at {i}"
    return Span(i, match.end())


def _line_indent(text: str, offset: int) -> str:
    line_start = text.rfind("\n", 0, offset) + 1
    return text[line_start:offset]


def _render(value: object, indent: str, separator: str) -> str:
    """`value` as JSON in the catalog's layout: two spaces per level, `separator` between
    a key and its value."""
    if isinstance(value, dict):
        inner = indent + "  "
        items = [f'{inner}{json.dumps(k, ensure_ascii=False)}{separator}{_render(v, inner, separator)}'
                 for k, v in value.items()]
        return "{\n" + ",\n".join(items) + "\n" + indent + "}"
    return json.dumps(value, ensure_ascii=False)


def localization(value: str | dict[str, str]) -> dict:
    """The catalog object for one language's text: a string unit, or plural variations."""
    if isinstance(value, str):
        return {"stringUnit": {"state": "translated", "value": value}}
    order = ["zero", "one", "two", "few", "many", "other"]
    plural = {category: {"stringUnit": {"state": "translated", "value": value[category]}}
              for category in sorted(value, key=order.index)}
    return {"variations": {"plural": plural}}


def apply(text: str, language: str, translations: dict[str, str | dict[str, str]],
          replace: bool = False) -> tuple[str, list[str]]:
    """`text` with `language` added to each entry named in `translations`. Returns the new
    text and the keys that were not in the catalog. An entry that already has the language
    is left alone unless `replace`."""
    root = parse(text)
    strings = root.member("strings")
    assert strings is not None and strings.members is not None
    known = {name for name, _, _ in strings.members}
    missing = [key for key in translations if key not in known]
    edits: list[tuple[int, int, str]] = []
    for name, _, entry in strings.members:
        if name not in translations:
            continue
        locs = entry.member("localizations")
        assert locs is not None and locs.members, f"{name!r} has no localizations"
        first_key_start = locs.members[0][1]
        indent = _line_indent(text, first_key_start)
        after_key = text[first_key_start:locs.members[0][2].start]
        separator = " : " if " :" in after_key else ": "
        rendered = _render(localization(translations[name]), indent, separator)
        block = f'{json.dumps(language, ensure_ascii=False)}{separator}{rendered}'
        existing = locs.member(language)
        if existing is not None:
            if replace:
                key_start = next(k for n, k, _ in locs.members if n == language)
                edits.append((key_start, existing.end, block))
            continue
        later = [(k, s) for n, k, s in locs.members if n > language]
        if later:
            position = later[0][0]
            edits.append((position, position, block + ",\n" + indent))
        else:
            last = locs.members[-1][2]
            edits.append((last.end, last.end, ",\n" + indent + block))
    for start, end, new in sorted(edits, reverse=True):
        text = text[:start] + new + text[end:]
    json.loads(text)  # still valid JSON
    return text, missing


def export(text: str, languages: list[str]) -> dict:
    data = json.loads(text)
    out = {}
    for key, entry in data["strings"].items():
        if entry.get("shouldTranslate") is False:
            continue
        locs = entry.get("localizations", {})
        row = {}
        for lang in ["en", *languages]:
            loc = locs.get(lang)
            if not loc:
                continue
            if "stringUnit" in loc:
                row[lang] = loc["stringUnit"]["value"]
            elif "variations" in loc:
                row[lang] = {c: v["stringUnit"]["value"]
                             for c, v in loc["variations"].get("plural", {}).items()}
        if entry.get("comment"):
            row["comment"] = entry["comment"]
        out[key] = row
    return out


def main(argv: list[str]) -> int:
    if len(argv) >= 2 and argv[0] == "export":
        print(json.dumps(export(Path(argv[1]).read_text(encoding="utf-8"), argv[2:]),
                         ensure_ascii=False, indent=1))
        return 0
    if len(argv) in (4, 5) and argv[0] == "apply":
        path = Path(argv[1])
        translations = json.loads(Path(argv[3]).read_text(encoding="utf-8"))
        text, missing = apply(path.read_text(encoding="utf-8"), argv[2], translations,
                              replace=len(argv) == 5 and argv[4] == "--replace")
        if missing:
            print("not in the catalog:", *missing, sep="\n  ", file=sys.stderr)
            return 1
        path.write_text(text, encoding="utf-8")
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
