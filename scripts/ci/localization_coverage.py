#!/usr/bin/env python3
"""Checks the String Catalogs (`*.xcstrings`) against the language list, and reports coverage.

The languages are listed in `scripts/l10n/languages.json`:

- A **shipped** language must have a translated, non-empty text for every entry of every
  catalog the Release app contains (`internalCatalogs` are reported, not required).
- A **planned** language is reported with its coverage, but may not appear in any catalog
  yet: Xcode builds every language a catalog contains, and a language that is only partly
  translated would show a mix of it and English. Translate it completely, then move it to
  `shipped` in the same change.
- Any other language in a catalog is an error.
- `pendingCatalogs` lists, per shipped language, catalogs it is not translated in yet, while
  a language is being added slice by slice. Such a catalog has none of the language (a
  catalog is translated whole, never half), and must leave the list once it is complete.
  The report shows them as gaps: those screens show English.

For every translation that exists, in any language, it also checks:

- **Placeholders**: the same format specifiers as the English text, by argument position
  (`%@`, `%lld`, `%1$@` …), so `String(format:)` never reads an argument as the wrong type.
  A plural form other than `other` may leave out an argument (a `one` or `zero` form often
  writes the number as a word), but may not add one.
- **Plural forms**: only the categories CLDR defines for the language (plus `zero`, which
  Apple honours in every language), always `other`, and the categories the language needs
  for integers (Russian and Polish need `one`, `few` and `many`, for example).
- **Tokens**: an App Shortcut phrase keeps `${applicationName}` and every other `${…}`
  parameter of the English phrase; Siri refuses a phrase without it.
- **State**: a translation is marked `translated`, not `new` or `needs_review`.

Usage:
  python3 scripts/ci/localization_coverage.py            check; exit 1 on an error
  python3 scripts/ci/localization_coverage.py --report   also print coverage per catalog
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CONFIG = ROOT / "scripts/l10n/languages.json"

# CLDR cardinal plural categories per language: (allowed, required for integers).
_ONE_OTHER = ({"one", "other"}, {"one", "other"})
PLURALS: dict[str, tuple[set[str], set[str]]] = {
    "en": _ONE_OTHER, "de": _ONE_OTHER, "nl": _ONE_OTHER, "tr": _ONE_OTHER, "hi": _ONE_OTHER,
    "es": ({"one", "many", "other"}, {"one", "other"}),
    "it": ({"one", "many", "other"}, {"one", "other"}),
    "fr": ({"one", "many", "other"}, {"one", "other"}),
    "pt-BR": ({"one", "many", "other"}, {"one", "other"}),
    "ru": ({"one", "few", "many", "other"}, {"one", "few", "many", "other"}),
    "pl": ({"one", "few", "many", "other"}, {"one", "few", "many", "other"}),
    "ar": ({"zero", "one", "two", "few", "many", "other"}, {"zero", "one", "two", "few", "many", "other"}),
    "ja": ({"other"}, {"other"}), "ko": ({"other"}, {"other"}),
    "zh-Hans": ({"other"}, {"other"}), "zh-Hant": ({"other"}, {"other"}),
}

SPECIFIER = re.compile(
    r"%(?:(\d+)\$)?[-+ #0']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGcCsSaAp%])")
TOKEN = re.compile(r"\$\{[^}]+\}")


def placeholders(text: str) -> dict[int, str]:
    """Argument position → specifier (length and conversion, `lld`, `@` …) of a format."""
    found: dict[int, str] = {}
    sequential = 0
    for match in SPECIFIER.finditer(text):
        position, length, conversion = match.groups()
        if conversion == "%":
            continue
        if position:
            index = int(position)
        else:
            sequential += 1
            index = sequential
        found[index] = (length or "") + conversion
    return found


def forms(localization: dict) -> dict[str, str] | None:
    """A localization's texts by form: `{"": text}`, or by plural category (device
    variations are flattened as `device/<name>[/<category>]`). None if it has no text."""
    if "stringUnit" in localization:
        return {"": localization["stringUnit"].get("value", "")}
    variations = localization.get("variations", {})
    out: dict[str, str] = {}
    for category, value in variations.get("plural", {}).items():
        out[category] = value.get("stringUnit", {}).get("value", "")
    for device, value in variations.get("device", {}).items():
        for name, text in (forms(value) or {}).items():
            out[f"device/{device}" + (f"/{name}" if name else "")] = text
    return out or None


def states(localization: dict) -> list[str]:
    if "stringUnit" in localization:
        return [localization["stringUnit"].get("state", "")]
    found: list[str] = []
    for value in localization.get("variations", {}).get("plural", {}).values():
        found.append(value.get("stringUnit", {}).get("state", ""))
    for value in localization.get("variations", {}).get("device", {}).values():
        found.extend(states(value))
    return found


def check_entry(catalog: str, key: str, entry: dict, languages: set[str]) -> list[str]:
    """Errors of one catalog entry, for every language it has."""
    errors: list[str] = []
    localizations = entry.get("localizations", {})
    source = forms(localizations["en"]) if "en" in localizations else {"": key}
    english_other = source.get("other", source.get("", key)) if source else key
    english_args = placeholders(english_other)
    english_tokens = sorted(TOKEN.findall(english_other))
    for language, localization in localizations.items():
        where = f"{catalog}: {key!r} [{language}]"
        if language not in languages:
            errors.append(f"{where}: language not in scripts/l10n/languages.json")
            continue
        texts = forms(localization)
        if not texts:
            errors.append(f"{where}: no text")
            continue
        for state in states(localization):
            if state != "translated":
                errors.append(f"{where}: state is {state!r}, not 'translated'")
        plural = [name for name in texts if name and not name.startswith("device/")]
        if plural:
            allowed, required = PLURALS.get(language, ({"one", "other"}, {"other"}))
            unknown = set(plural) - allowed - {"zero"}
            if unknown:
                errors.append(f"{where}: plural categories {sorted(unknown)} don't exist in this language")
            missing = required - set(plural)
            if missing:
                errors.append(f"{where}: plural categories {sorted(missing)} are missing")
        for name, text in texts.items():
            label = f"{where}{'/' + name if name else ''}"
            if not text.strip():
                errors.append(f"{label}: empty text")
                continue
            # The app is Dayline. The server and web client are OpenTodo.
            if text.count("OpenTodo") != english_other.count("OpenTodo") or (
                    "Dayline" in english_other and "Dayline" not in text):
                errors.append(f"{label}: product names differ from English")
            args = placeholders(text)
            device_only = name.startswith("device/") and name.count("/") == 1
            category = "" if device_only else name.rsplit("/", 1)[-1]
            if category in ("", "other"):
                if args != english_args:
                    errors.append(f"{label}: placeholders {args} differ from English {english_args}")
            elif any(english_args.get(position) != spec for position, spec in args.items()):
                errors.append(f"{label}: placeholders {args} aren't among English {english_args}")
            if sorted(TOKEN.findall(text)) != english_tokens and category in ("", "other"):
                errors.append(f"{label}: tokens {sorted(TOKEN.findall(text))} differ from English {english_tokens}")
    return errors


def catalog_paths(root: Path = ROOT) -> list[Path]:
    """The committed catalogs (git), or every catalog under the source folders."""
    try:
        listed = subprocess.run(["git", "-c", f"safe.directory={root}", "ls-files", "*.xcstrings"],
                                cwd=root, capture_output=True, text=True, check=True).stdout.split()
        if listed:
            return sorted(root / path for path in listed)
    except (OSError, subprocess.CalledProcessError):
        pass
    return sorted(path for path in root.rglob("*.xcstrings") if ".build" not in path.parts)


def analyse(catalogs: dict[str, dict], config: dict) -> tuple[list[str], dict[str, dict[str, tuple[int, int]]]]:
    """Errors, and coverage `catalog → language → (translated, total)`."""
    shipped, planned = config["shipped"], config.get("planned", [])
    internal = set(config.get("internalCatalogs", []))
    pending = {language: set(names) for language, names in config.get("pendingCatalogs", {}).items()}
    languages = set(shipped) | set(planned)
    errors: list[str] = []
    coverage: dict[str, dict[str, tuple[int, int]]] = {}
    for name, data in sorted(catalogs.items()):
        if data.get("sourceLanguage") != config["sourceLanguage"]:
            errors.append(f"{name}: source language is {data.get('sourceLanguage')!r}")
        entries = {key: entry for key, entry in data.get("strings", {}).items()
                   if entry.get("shouldTranslate") is not False}
        counts = {language: 0 for language in [*shipped, *planned]}
        for key, entry in entries.items():
            errors.extend(check_entry(name, key, entry, languages))
            localizations = entry.get("localizations", {})
            for language in counts:
                if language == config["sourceLanguage"] and language not in localizations:
                    counts[language] += 1  # the key is the English text
                elif language in localizations and forms(localizations[language]):
                    counts[language] += 1
        coverage[name] = {language: (count, len(entries)) for language, count in counts.items()}
        for language in shipped:
            if name in pending.get(language, set()):
                if counts[language] == len(entries) and entries:
                    errors.append(f"{name}: {language} is complete here; remove the catalog from its"
                                  " pendingCatalogs in scripts/l10n/languages.json")
                elif counts[language]:
                    errors.append(f"{name}: {language} is pending here but has {counts[language]} of"
                                  f" {len(entries)} translations; translate the whole catalog")
                continue
            if name not in internal and counts[language] < len(entries):
                missing = [key for key, entry in entries.items()
                           if language not in entry.get("localizations", {})
                           and language != config["sourceLanguage"]]
                errors.append(f"{name}: shipped language {language} misses {len(entries) - counts[language]}"
                              f" of {len(entries)}: {missing[:5]}{' …' if len(missing) > 5 else ''}")
        for language in planned:
            if counts[language]:
                errors.append(f"{name}: planned language {language} has {counts[language]} translations;"
                              " move it to shipped once it is complete in every catalog")
    return errors, coverage


def report(coverage: dict[str, dict[str, tuple[int, int]]], config: dict) -> str:
    languages = [*config["shipped"], *config.get("planned", [])]
    internal = set(config.get("internalCatalogs", []))
    lines = ["catalog".ljust(72) + " ".join(language.rjust(7) for language in languages)]
    totals = {language: [0, 0] for language in languages}
    for name, row in coverage.items():
        cells = []
        for language in languages:
            done, total = row[language]
            if name not in internal:
                totals[language][0] += done
                totals[language][1] += total
            cells.append((f"{100 * done // total}%" if total else "-").rjust(7))
        lines.append((name + (" (internal)" if name in internal else "")).ljust(72) + " ".join(cells))
    lines.append("Release app strings".ljust(72) + " ".join(
        f"{done}/{total}".rjust(7) if language in config["shipped"] else f"{100 * done // max(total, 1)}%".rjust(7)
        for language, (done, total) in totals.items()))
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    config = json.loads(CONFIG.read_text(encoding="utf-8"))
    catalogs = {str(path.relative_to(ROOT)): json.loads(path.read_text(encoding="utf-8"))
                for path in catalog_paths()}
    errors, coverage = analyse(catalogs, config)
    if "--report" in argv:
        print(report(coverage, config))
    if errors:
        print(f"String Catalog problems ({len(errors)}):", *errors, sep="\n  ")
        return 1
    for language, names in sorted(config.get("pendingCatalogs", {}).items()):
        if names:
            print(f"{language} is not translated yet in {len(names)} catalogs; they show English.")
    pending = " outside pendingCatalogs" if any(config.get("pendingCatalogs", {}).values()) else ""
    print(f"String Catalogs: {len(catalogs)} checked, shipped languages {', '.join(config['shipped'])}"
          f" complete{pending}.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
