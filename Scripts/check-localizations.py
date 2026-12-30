#!/usr/bin/env python3
"""Validate the checked-in Tablet catalog and proposed App Store copy."""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LOCALES = {"de", "es", "fr", "ja", "zh-Hans"}
STORES = {"de-DE", "es-ES", "fr-FR", "ja", "zh-Hans"}
FORMAT = re.compile(r"%((\d+)\$)?(@|lld|d|lf|f)")


def placeholders(value):
    # A translated sentence may reorder arguments with positional format specifiers,
    # but must preserve the source's type and position for each argument.
    result = []
    for index, match in enumerate(FORMAT.finditer(value), 1):
        result.append((int(match[2] or index), match[3]))
    return sorted(result)


def main():
    project = (ROOT / "Tablet.xcodeproj/project.xcproj").read_text()
    regions = project.split('"supported": [', 1)[1].split("]", 1)[0]
    assert LOCALES <= set(re.findall(r'"([^"]+)"', regions))
    total = 0
    for target in ("Tablet", "TabletQuickLook"):
        catalog = json.loads((ROOT / target / "Localizable.xcstrings").read_text())
        assert catalog["sourceLanguage"] == "en"
        total += len(catalog["strings"])
        for key, entry in catalog["strings"].items():
            assert set(entry["localizations"]) == LOCALES, f"Missing locale: {key}"
            for locale, data in entry["localizations"].items():
                unit = data["stringUnit"]
                assert unit["state"] == "translated" and unit["value"].strip(), (key, locale)
                assert placeholders(key) == placeholders(unit["value"]), (key, locale)
                # Preserve exact technical syntax and links in these presentation wrappers.
                for token in ("SELECT", "WITH", "VALUES", "PRAGMA", "EXPLAIN", "-wal", "-shm", "table_info", "mcpServers", "claude mcp add", "https://ajevans.dev/tablet/privacy/"):
                    if token in key:
                        assert token in unit["value"], (key, locale, token)
        if target == "Tablet":
            # All explicitly localized SQL error wrappers must have entries in the catalog.
            wrapper = (ROOT / "Tablet/Model/DisplayError.swift").read_text()
            for source in re.findall(r'String\(localized: "([^"\n]+)"\)', wrapper):
                key = re.sub(r"\\\([^)]*\)", "%@", source)
                assert key in catalog["strings"], key
    metadata = ROOT / "docs/app-store/localizations"
    assert {p.stem for p in metadata.glob("*.md") if p.stem != "README"} == STORES
    for locale in STORES:
        copy = (metadata / (locale + ".md")).read_text()
        fields = re.findall(r"^\*\*[^\n]+?\*\*\s*(.+)$", copy, re.M)
        assert len(fields) == 4, locale
        name, subtitle, promotional, keywords = fields
        assert len(name) <= 30 and len(subtitle) <= 30 and len(promotional) <= 170, locale
        assert len(keywords.encode("utf-8")) <= 100, locale
        description = copy.split("## ", 1)[1]
        assert len(description) <= 4000, locale
        for token in ["SQLite", "SQL", "amount > 100", "NULL", "CSV", "TSV", "JSON", "Core Data", "SwiftData"]:
            assert token in copy, (locale, token)
    print(f"{total} keys × {len(LOCALES)} languages and {len(STORES)} store listings validated.")


if __name__ == "__main__":
    main()
