#!/usr/bin/env python3
"""
Validates PiCode/Localizable.xcstrings completeness, JSON validity, zh-Hans
translations, and printf/Swift format specifier parity against Xcode's emitted
`.stringsdata` files.

Usage:
    python3 Tools/SmokeTest/verify-localization.py
    python3 Tools/SmokeTest/verify-localization.py --stringsdata-dir <path>
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import re
import sys

SPECIFIER_RE = re.compile(
    r"%(?:(?P<pos>\d+)\$)?(?P<flags>[-+#0 ]*)(?P<width>\d*|\*)?(?:\.(?P<prec>\d*|\*))?(?P<len>hh|h|ll|l|q|L|z|t|j)?(?P<conv>[@dDiIuUxXoOeEfFgGcCsSpaA%])"
)


def extract_positional_specifiers(text: str) -> tuple[dict[int, str], str | None]:
    """Map 1-based argument position to normalized conversion specifier.

    Detects mixed positional/non-positional usage or conflicting types on the same slot.
    """
    slots: dict[int, str] = {}
    implicit_index = 1
    saw_explicit = False
    saw_implicit = False
    for match in SPECIFIER_RE.finditer(text):
        conv = match.group("conv")
        if conv == "%":
            continue
        length = match.group("len") or ""
        spec = f"%{length}{conv}"
        pos_str = match.group("pos")
        if pos_str is not None:
            saw_explicit = True
            pos = int(pos_str)
        else:
            saw_implicit = True
            pos = implicit_index
            implicit_index += 1
        if pos in slots and slots[pos] != spec:
            return slots, f"conflicting specifier types at position {pos}: {slots[pos]} vs {spec}"
        slots[pos] = spec
    if saw_explicit and saw_implicit:
        return slots, "mixed positional and non-positional format specifiers"
    return slots, None


def find_default_stringsdata_dir() -> str | None:
    candidates = glob.glob(
        os.path.expanduser(
            "~/Library/Developer/Xcode/DerivedData/PiCode-*/Build/Intermediates.noindex/PiCode.build/Debug/PiCode.build/Objects-normal/*"
        )
    )
    if not candidates:
        return None
    candidates.sort(key=os.path.getmtime, reverse=True)
    return candidates[0]


def collect_stringsdata_keys(stringsdata_dir: str) -> dict[str, list[str]]:
    keys: dict[str, list[str]] = {}
    for path in sorted(glob.glob(os.path.join(stringsdata_dir, "*.stringsdata"))):
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        source = os.path.basename(data.get("source", path))
        for table_name, entries in data.get("tables", {}).items():
            if table_name != "Localizable":
                continue
            for entry in entries:
                key = entry["key"]
                keys.setdefault(key, [])
                if source not in keys[key]:
                    keys[key].append(source)
    return keys


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--xcstrings", default="PiCode/Localizable.xcstrings")
    parser.add_argument("--stringsdata-dir", default=None)
    parser.add_argument(
        "--allow-no-stringsdata",
        action="store_true",
        help="Allow validating xcstrings structure/specifiers without compiler .stringsdata files",
    )
    parser.add_argument(
        "--piecore",
        action="store_true",
        help="Validate Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings without compiler stringsdata",
    )
    parser.add_argument("--dump-keys", default=None, help="Optional JSON output of extracted keys")
    args = parser.parse_args()

    if args.piecore:
        args.xcstrings = "Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings"
        args.allow_no_stringsdata = True
        stringsdata_dir = None
    else:
        stringsdata_dir = args.stringsdata_dir or find_default_stringsdata_dir()
    extracted: dict[str, list[str]] = {}
    if args.stringsdata_dir and not os.path.isdir(args.stringsdata_dir):
        print(f"FAIL: --stringsdata-dir does not exist: {args.stringsdata_dir}", file=sys.stderr)
        return 1
    if stringsdata_dir and os.path.isdir(stringsdata_dir):
        extracted = collect_stringsdata_keys(stringsdata_dir)
        if not extracted and not args.allow_no_stringsdata:
            print(f"FAIL: no .stringsdata Localizable keys found in {stringsdata_dir}", file=sys.stderr)
            return 1
        if args.dump_keys:
            with open(args.dump_keys, "w", encoding="utf-8") as f:
                json.dump(extracted, f, ensure_ascii=False, indent=2, sort_keys=True)
            print(f"Dumped {len(extracted)} extracted keys to {args.dump_keys}")
    elif not args.allow_no_stringsdata:
        print(
            "FAIL: no DerivedData .stringsdata directory found. Run an Xcode Debug build first or pass --stringsdata-dir (or --allow-no-stringsdata).",
            file=sys.stderr,
        )
        return 1

    if not os.path.isfile(args.xcstrings):
        print(f"FAIL: {args.xcstrings} not found", file=sys.stderr)
        return 1

    with open(args.xcstrings, "r", encoding="utf-8") as f:
        catalog = json.load(f)

    errors: list[str] = []
    if catalog.get("sourceLanguage") != "en":
        errors.append(f"sourceLanguage must be 'en', got {catalog.get('sourceLanguage')!r}")

    strings = catalog.get("strings", {})
    if not isinstance(strings, dict) or not strings:
        errors.append("catalog 'strings' dictionary is empty")

    missing = [k for k in sorted(extracted) if k not in strings]
    for k in missing:
        errors.append(f"missing key in xcstrings: {k!r} (from {', '.join(extracted[k])})")

    translated_count = 0
    untranslated_skipped = 0

    def iter_zh_units(loc_obj: dict) -> list[dict]:
        if "stringUnit" in loc_obj:
            return [loc_obj["stringUnit"]]
        units: list[dict] = []
        variations = loc_obj.get("variations")
        if isinstance(variations, dict):
            for category_map in variations.values():
                if isinstance(category_map, dict):
                    for variant in category_map.values():
                        if isinstance(variant, dict):
                            units.extend(iter_zh_units(variant))
        return units

    for key, entry in sorted(strings.items()):
        if entry.get("shouldTranslate") is False:
            untranslated_skipped += 1
            continue
        loc = entry.get("localizations", {}).get("zh-Hans", {})
        units = iter_zh_units(loc)
        if not units:
            errors.append(f"missing or untranslated zh-Hans for key: {key!r}")
            continue
        src_slots, src_err = extract_positional_specifiers(key)
        if src_err:
            errors.append(f"invalid source specifiers for {key!r}: {src_err}")
            continue

        all_valid = True
        for unit in units:
            state = unit.get("state")
            value = unit.get("value")
            if state != "translated" or not isinstance(value, str) or not value.strip():
                errors.append(f"missing or untranslated zh-Hans for key: {key!r}")
                all_valid = False
                break
            dst_slots, dst_err = extract_positional_specifiers(value)
            if dst_err:
                errors.append(f"invalid zh-Hans specifiers for {key!r}: {dst_err} ({value!r})")
                all_valid = False
                break
            if dst_slots != src_slots and not (len(units) > 1 and set(dst_slots.items()).issubset(set(src_slots.items()))):
                errors.append(
                    f"format specifier mismatch for {key!r}: en={src_slots} vs zh-Hans={dst_slots} ({value!r})"
                )
                all_valid = False
                break
        if all_valid:
            translated_count += 1

    if errors:
        print(f"FAIL: {len(errors)} localization validation error(s):", file=sys.stderr)
        for err in errors[:50]:
            print(f"  - {err}", file=sys.stderr)
        if len(errors) > 50:
            print(f"  ... and {len(errors) - 50} more", file=sys.stderr)
        return 1

    print(
        f"OK: {len(strings)} keys in {args.xcstrings} "
        f"({translated_count} translated zh-Hans, {untranslated_skipped} shouldTranslate=false; "
        f"{len(extracted)} extracted compiler keys covered, 0 format specifier mismatches)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
