#!/usr/bin/env python3
"""Lists the app's texts that aren't translated yet.

Xcode doesn't add new texts to this project's string catalogs, so one that is forgotten stays English without a warning.

    python3 Scripts/check_translations.py

It prints each such text with the place that uses it, and ends with 1 if there are any. Nothing is changed. Texts that
read the same in every language are marked in the catalog with `shouldTranslate: false`, and with `extractionState:
manual`, or Xcode takes them for leftovers and removes them when it saves the catalog.
"""

import json
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "Trinote/Resources"

# A target's code, and the catalog that is copied into it.
TARGETS = {
    "Trinote": (["Trinote", "TrinoteShared", "TrinoteWidgetShared"], RESOURCES / "Localizable.xcstrings"),
    "TrinoteShare": (["TrinoteShare", "TrinoteShared"], ROOT / "TrinoteShare/Localizable.xcstrings"),
    "TrinoteWidgets": (["TrinoteWidgets", "TrinoteWidgetShared"], ROOT / "TrinoteWidgets/Localizable.xcstrings"),
}
# Pages of the app that ask `PageTexts.swift` for their texts.
PAGES = sorted(RESOURCES.glob("*.html")) + sorted((RESOURCES / "editor-vendor").glob("*.js")) + [RESOURCES / "vendor/mindmap-node-menu.js"]

problems = []


def problem(place, text, what):
    problems.append(f"{place}: {json.dumps(text, ensure_ascii=False)} {what}")


def catalog(path):
    return json.loads(path.read_text(encoding="utf-8"))["strings"]


def plain(text):
    """The text with one kind of placeholder: the quick extraction doesn't know which kind a value gets."""
    text = text.replace("%%", "\0")
    return re.sub(r"%(?:\d+\$)?(?:arg|@|[-0-9.]*(?:ll|l|h)?[a-zA-Z])", "%arg", text).replace("\0", "%%")


def values(localization):
    if "stringUnit" in localization:
        yield localization["stringUnit"]["value"]
    if "stringSet" in localization:
        yield from localization["stringSet"]["values"]
    for forms in localization.get("variations", {}).values():
        for form in forms.values():
            yield from values(form)


def swift_files(folders):
    return [path for folder in folders for path in sorted((ROOT / folder).rglob("*.swift")) if "node_modules" not in path.parts]


def texts_in_code(folders):
    """Each text with its place and, where the key isn't the text itself, the English text."""
    with tempfile.TemporaryDirectory() as folder:
        subprocess.run(
            ["xcrun", "xcstringstool", "extract", "--modern-localizable-strings", "--SwiftUI", "--omit-empty-stringsdata",
             "--output-directory", folder, *map(str, swift_files(folders))],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        for path in sorted(Path(folder).glob("*.stringsdata")):
            data = json.loads(path.read_text(encoding="utf-8"))
            place = Path(data["source"]).resolve().relative_to(ROOT)
            for rows in data["tables"].values():
                for row in rows:
                    english = row.get("value")
                    if english and plain(english) == plain(row["key"]):
                        english = None
                    yield f"{place}:{row['location']['startingLine'] + 1}", row["key"], english
    # What the Shortcuts app shows for an action.
    for path in swift_files(folders):
        source = path.read_text(encoding="utf-8")
        for match in re.finditer(r'\bSummary\("((?:[^"\\]|\\.)*)"', source):
            key = re.sub(r"\\\(\\\.\$(\w+)\)", r"${\1}", match[1])
            yield f"{path.relative_to(ROOT)}:{source.count(chr(10), 0, match.start()) + 1}", key, None


def fault(entry, languages, english=None):
    """What an entry lacks, or None."""
    if not entry.get("shouldTranslate", True):
        return None
    localizations = entry.get("localizations", {})
    missing = [language for language in languages if not any(values(localizations.get(language, {})))]
    if missing:
        return "isn't translated into " + ", ".join(missing)
    if english and english not in values(localizations.get("en", {})):
        return f"reads {json.dumps(english, ensure_ascii=False)} in the code, but not in the catalog"
    return None


def check_target(folders, path, languages):
    strings = catalog(path)
    known = {}
    for key, entry in strings.items():
        known.setdefault(plain(key), []).append((key, entry))
    for place, key, english in texts_in_code(folders):
        found = known.get(plain(key), [])
        # One of them is the text's own. The others only have other kinds of values in the same places.
        faults = [(name, fault(entry, languages, english)) for name, entry in found]
        if not found:
            problem(place, key, f"is not in {path.relative_to(ROOT)}")
        elif all(what for _, what in faults):
            problem(place, *faults[0])
    return strings


def check_placeholders(path, strings):
    kinds = lambda text: sorted(re.findall(r"\$\{\w+\}|%(?:\d+\$)?(@|(?:ll)?d|[\d.]*f)", text.replace("%%", "")))
    for key, entry in strings.items():
        for language, localization in entry.get("localizations", {}).items():
            # A plural form may leave the number out ("the attachment"), so only plain texts are compared.
            if "stringUnit" in localization and kinds(localization["stringUnit"]["value"]) != kinds(key):
                problem(path.relative_to(ROOT), key, f"has other placeholders in {language}")


def check_pages():
    listed = (ROOT / "Trinote/Core/Utilities/PageTexts.swift").read_text(encoding="utf-8")
    for path in PAGES:
        source = path.read_text(encoding="utf-8")
        for match in re.finditer(r"(?<![\w.$])(?:trinoteText|text)\((['\"])((?:(?!\1)[^\\\n]|\\.)+)\1\)", source):
            text = re.sub(r"\\(.)", r"\1", match[2])
            if json.dumps(text, ensure_ascii=False) not in listed:
                problem(f"{path.relative_to(ROOT)}:{source.count(chr(10), 0, match.start()) + 1}", text, "is not in PageTexts.swift")


def check_siri(languages):
    path = RESOURCES / "AppShortcuts.xcstrings"
    strings = catalog(path)
    for source_path in swift_files(["Trinote"]):
        source = source_path.read_text(encoding="utf-8")
        for match in re.finditer(r"\bphrases:\s*\[(.*?)\n\s*\]", source, re.S):
            place = f"{source_path.relative_to(ROOT)}:{source.count(chr(10), 0, match.start()) + 1}"
            phrases = [phrase.replace("\\(.applicationName)", "${applicationName}") for phrase in re.findall(r'"((?:[^"\\]|\\.)*)"', match[1])]
            entry = strings.get(phrases[0])
            if not entry or list(values(entry["localizations"]["en"])) != phrases:
                problem(place, phrases[0], f"and its other phrases differ from {path.relative_to(ROOT)}")
                continue
            if what := fault(entry, languages):
                problem(place, phrases[0], what)
            for language, localization in entry["localizations"].items():
                if any("${applicationName}" not in phrase for phrase in values(localization)):
                    problem(place, phrases[0], f"has a phrase without the app's name in {language}")


def check_permissions(languages):
    path = RESOURCES / "InfoPlist.xcstrings"
    strings = catalog(path)
    for key, text in plistlib.loads((RESOURCES / "Info.plist").read_bytes()).items():
        if not key.endswith("UsageDescription"):
            continue
        what = fault(strings[key], languages, text) if key in strings else f"is not in {path.relative_to(ROOT)}"
        if what:
            problem("Trinote/Resources/Info.plist", key, what)


def main():
    regions = re.search(r"knownRegions:\n((?:\s+- .+\n)+)", (ROOT / "project.yml").read_text(encoding="utf-8"))[1]
    languages = [line.strip("- \n") for line in regions.splitlines() if line.strip("- \n") != "en"]
    for folders, path in TARGETS.values():
        check_placeholders(path, check_target(folders, path, languages))
    check_pages()
    check_siri(languages)
    check_permissions(languages)
    for line in dict.fromkeys(problems):
        print(line)
    print(f"{len(dict.fromkeys(problems))} to fix" if problems else f"Every text is translated into {len(languages)} languages.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
