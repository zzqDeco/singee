#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Generate and verify 7-language i18n resources for Singee (macOS, iOS, Android).

Source of truth:
  tools/i18n/catalogs/apple_shared.json
  tools/i18n/catalogs/apple_mac.json
  tools/i18n/catalogs/apple_ios.json
  tools/i18n/catalogs/android.json

Outputs:
  apps/Singee/Resources/Localization/<lang>.lproj/{Localizable,InfoPlist}.strings
  native/apple/Sources/SingeeAssets/Resources/<lang>.lproj/Localizable.strings
  apps/SingeeAndroid/app/src/main/res/{values,values-en,values-zh,values-zh-rCN,values-zh-rTW,values-zh-rHK,values-ja,values-ko,values-fr,values-de}/strings.xml

Usage:
  python3 tools/i18n/generate_i18n.py [--verify] [--check-only]
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys
from typing import Any

ROOT_DIR = pathlib.Path(__file__).resolve().parents[2]
CATALOG_DIR = ROOT_DIR / "tools" / "i18n" / "catalogs"

APPLE_CATALOG_FILES = (
    CATALOG_DIR / "apple_shared.json",
    CATALOG_DIR / "apple_mac.json",
    CATALOG_DIR / "apple_ios.json",
)
ANDROID_CATALOG_FILE = CATALOG_DIR / "android.json"

REQUIRED_LANGS = ("zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de")

APPLE_APP_L10N_DIR = ROOT_DIR / "apps" / "Singee" / "Resources" / "Localization"
APPLE_SPM_L10N_DIR = (
    ROOT_DIR / "native" / "apple" / "Sources" / "SingeeAssets" / "Resources"
)
ANDROID_RES_DIR = ROOT_DIR / "apps" / "SingeeAndroid" / "app" / "src" / "main" / "res"

ANDROID_DIR_MAP: dict[str, tuple[str, ...]] = {
    "en": ("values", "values-en"),
    "zh-Hans": ("values-zh", "values-zh-rCN"),
    "zh-Hant": ("values-zh-rTW", "values-zh-rHK"),
    "ja": ("values-ja",),
    "ko": ("values-ko",),
    "fr": ("values-fr",),
    "de": ("values-de",),
}

PLACEHOLDER_RE = re.compile(r"\{(\d+)\}")
FORBIDDEN_PRINTF_RE = re.compile(
    r"%(?:\d+\$)?(?:@|lld|ld|lu|llu|d|i|u|f|F|g|G|e|E|s|x|X|o|c|\.\d+[fFgGeE])"
)
ANDROID_KEY_RE = re.compile(r"^[a-z][a-z0-9_]*$")

SWIFT_L10N_CALL_RE = re.compile(r"\b(?:SingeeL10n|L10n)\.(tr|fmt)\s*\(")
SWIFT_STRING_LIT_RE = re.compile(r'"([^"\\]*(?:\\.[^"\\]*)*)"')
KOTLIN_KEY_RE = re.compile(r"\bR\.string\.([a-z][a-z0-9_]*)\b")
CJK_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3000-\u303f\uff00-\uffef]")

APPLE_SCAN_DIRS = (
    ROOT_DIR / "apps" / "Singee" / "Sources",
    ROOT_DIR / "native" / "apple" / "Sources",
)
ANDROID_SCAN_DIR = (
    ROOT_DIR / "apps" / "SingeeAndroid" / "app" / "src" / "main" / "java"
)

# Files that legitimately contain native autonyms or hardware keyword tables.
CJK_ALLOW_FILES = {
    (ROOT_DIR / "native" / "apple" / "Sources" / "SingeeAssets" / "SingeeLocalization.swift").resolve(),
    (ROOT_DIR / "apps" / "SingeeAndroid" / "app" / "src" / "main" / "java" / "dev" / "singee" / "android" / "i18n" / "SingeeI18n.kt").resolve(),
}


def load_json_catalog(path: pathlib.Path, errors: list[str]) -> dict[str, Any]:
    if not path.is_file():
        errors.append(f"Missing catalog file: {path.relative_to(ROOT_DIR)}")
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f"Invalid JSON in {path.relative_to(ROOT_DIR)}: {exc}")
        return {}
    if not isinstance(data, dict):
        errors.append(f"Catalog root must be an object: {path.relative_to(ROOT_DIR)}")
        return {}
    return data


def validate_entry(
    source_label: str,
    key: str,
    entry: Any,
    errors: list[str],
    *,
    is_android: bool = False,
) -> dict[str, str] | None:
    if is_android and not ANDROID_KEY_RE.match(key):
        errors.append(f"{source_label}: invalid Android resource key '{key}'")
    if not isinstance(entry, dict):
        errors.append(f"{source_label}: key '{key}' must map to a language object")
        return None

    missing = [lang for lang in REQUIRED_LANGS if lang not in entry]
    extra = [lang for lang in entry.keys() if lang not in REQUIRED_LANGS]
    if missing:
        errors.append(f"{source_label}: key '{key}' missing languages: {', '.join(missing)}")
    if extra:
        errors.append(f"{source_label}: key '{key}' has unknown language keys: {', '.join(extra)}")
    if missing or extra:
        return None

    cleaned: dict[str, str] = {}
    placeholder_sets: dict[str, set[int]] = {}
    for lang in REQUIRED_LANGS:
        val = entry[lang]
        if not isinstance(val, str) or not val.strip():
            errors.append(f"{source_label}: key '{key}'[{lang}] must be a non-empty string")
            return None
        if FORBIDDEN_PRINTF_RE.search(val):
            errors.append(
                f"{source_label}: key '{key}'[{lang}] uses printf specifier instead of {{0}}/{{1}}: {val!r}"
            )
        indices = {int(m.group(1)) for m in PLACEHOLDER_RE.finditer(val)}
        placeholder_sets[lang] = indices
        cleaned[lang] = val

    baseline = placeholder_sets["en"]
    if baseline and baseline != set(range(max(baseline) + 1)):
        errors.append(
            f"{source_label}: key '{key}'[en] placeholders must be contiguous from {{0}}, got {sorted(baseline)}"
        )
    for lang in REQUIRED_LANGS:
        if placeholder_sets[lang] != baseline:
            errors.append(
                f"{source_label}: key '{key}' placeholder mismatch: en={sorted(baseline)} vs {lang}={sorted(placeholder_sets[lang])}"
            )
    return cleaned


def merge_apple_catalogs(
    errors: list[str],
) -> tuple[dict[str, dict[str, str]], dict[str, dict[str, str]]]:
    strings: dict[str, dict[str, str]] = {}
    infoplist: dict[str, dict[str, str]] = {}
    key_origin: dict[str, str] = {}

    for path in APPLE_CATALOG_FILES:
        rel = str(path.relative_to(ROOT_DIR))
        raw = load_json_catalog(path, errors)
        for key, value in raw.items():
            if key == "_infoplist":
                if not isinstance(value, dict):
                    errors.append(f"{rel}: '_infoplist' must be an object")
                    continue
                for plist_key, plist_entry in value.items():
                    if plist_key in infoplist:
                        errors.append(f"{rel}: duplicate _infoplist key '{plist_key}'")
                        continue
                    validated = validate_entry(f"{rel}:_infoplist", plist_key, plist_entry, errors)
                    if validated is not None:
                        infoplist[plist_key] = validated
                continue
            if key.startswith("_"):
                continue
            if key in strings:
                errors.append(
                    f"{rel}: duplicate Apple key '{key}' (already defined in {key_origin[key]})"
                )
                continue
            validated = validate_entry(rel, key, value, errors)
            if validated is not None:
                strings[key] = validated
                key_origin[key] = rel

    return strings, infoplist


def load_android_catalog(errors: list[str]) -> dict[str, dict[str, str]]:
    rel = str(ANDROID_CATALOG_FILE.relative_to(ROOT_DIR))
    raw = load_json_catalog(ANDROID_CATALOG_FILE, errors)
    strings: dict[str, dict[str, str]] = {}
    for key, value in raw.items():
        if key.startswith("_"):
            continue
        validated = validate_entry(rel, key, value, errors, is_android=True)
        if validated is not None:
            strings[key] = validated
    return strings


def escape_apple_strings(value: str) -> str:
    return (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\r", "\\r")
        .replace("\n", "\\n")
        .replace("\t", "\\t")
    )


def render_apple_strings(entries: dict[str, dict[str, str]], lang: str) -> str:
    lines = [
        "/* Generated by tools/i18n/generate_i18n.py — do not edit by hand. */",
        "",
    ]
    for key in sorted(entries.keys()):
        val = escape_apple_strings(entries[key][lang])
        lines.append(f'"{escape_apple_strings(key)}" = "{val}";')
    lines.append("")
    return "\n".join(lines)


def convert_android_value(value: str) -> tuple[str, bool]:
    """Escape a catalog string for Android strings.xml.

    Returns (xml_inner_text, needs_formatted_false).
    """
    has_placeholders = bool(PLACEHOLDER_RE.search(value))
    needs_formatted_false = False

    if has_placeholders:
        # Escape literal '%' before replacing {i} -> %{i+1}$s so String.format preserves '%'.
        escaped_pct = value.replace("%", "%%")
        converted = PLACEHOLDER_RE.sub(lambda m: f"%{int(m.group(1)) + 1}$s", escaped_pct)
    else:
        converted = value
        if "%" in converted:
            needs_formatted_false = True

    # Order matters: XML entities first, then Android string escapes.
    converted = (
        converted.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
    )
    converted = (
        converted.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("'", "\\'")
        .replace("\r", "")
        .replace("\n", "\\n")
        .replace("\t", "\\t")
    )
    if converted.startswith("@") or converted.startswith("?"):
        converted = "\\" + converted
    return converted, needs_formatted_false


def render_android_xml(entries: dict[str, dict[str, str]], lang: str) -> str:
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        "<!-- Generated by tools/i18n/generate_i18n.py — do not edit by hand. -->",
        "<resources>",
    ]
    if "app_name" not in entries:
        lines.append('    <string name="app_name" translatable="false">Singee</string>')
    for key in sorted(entries.keys()):
        xml_val, needs_formatted_false = convert_android_value(entries[key][lang])
        attrs = f'name="{key}"'
        if needs_formatted_false:
            attrs += ' formatted="false"'
        lines.append(f"    <string {attrs}>{xml_val}</string>")
    lines.append("</resources>")
    lines.append("")
    return "\n".join(lines)


def write_or_check(path: pathlib.Path, content: str, *, check_only: bool, errors: list[str]) -> bool:
    if check_only:
        if not path.is_file():
            errors.append(f"Missing generated file: {path.relative_to(ROOT_DIR)}")
            return False
        actual = path.read_text(encoding="utf-8")
        if actual != content:
            errors.append(f"Out-of-date generated file: {path.relative_to(ROOT_DIR)}")
            return False
        return True
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_file() and path.read_text(encoding="utf-8") == content:
        return False
    path.write_text(content, encoding="utf-8")
    return True


def extract_string_literals_with_lines(source: str, *, is_swift: bool) -> list[tuple[int, str, str]]:
    """Extract string literals from Swift or Kotlin source while ignoring comments.

    Returns list of (1-based line_number, literal_content, raw_source_line).
    """
    lines = source.splitlines()
    results: list[tuple[int, str, str]] = []
    i = 0
    n = len(source)
    line_no = 1

    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        if ch == "\n":
            line_no += 1
            i += 1
            continue

        # Line comment
        if ch == "/" and nxt == "/":
            while i < n and source[i] != "\n":
                i += 1
            continue

        # Block comment (supports nesting in both Swift and Kotlin)
        if ch == "/" and nxt == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if source[i] == "\n":
                    line_no += 1
                    i += 1
                elif source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            continue

        # Triple-quoted multiline string literal
        if source.startswith('"""', i):
            start_line = line_no
            i += 3
            buf: list[str] = []
            while i < n and not source.startswith('"""', i):
                if source[i] == "\n":
                    line_no += 1
                buf.append(source[i])
                i += 1
            if source.startswith('"""', i):
                i += 3
            raw_line = lines[start_line - 1] if start_line - 1 < len(lines) else ""
            results.append((start_line, "".join(buf), raw_line))
            continue

        # Standard double-quoted string literal
        if ch == '"':
            start_line = line_no
            i += 1
            buf = []
            while i < n:
                c = source[i]
                if c == "\\" and i + 1 < n:
                    # Handle Swift interpolation \(...) cleanly without mistaking inner quotes.
                    if is_swift and source[i + 1] == "(":
                        buf.append("\\(")
                        i += 2
                        paren_depth = 1
                        while i < n and paren_depth > 0:
                            ic = source[i]
                            if ic == "\n":
                                line_no += 1
                            elif ic == "(":
                                paren_depth += 1
                            elif ic == ")":
                                paren_depth -= 1
                            elif ic == '"':
                                # Nested string inside interpolation: scan it and collect it too!
                                nested_line = line_no
                                i += 1
                                nbuf: list[str] = []
                                while i < n:
                                    nc = source[i]
                                    if nc == "\\" and i + 1 < n:
                                        nbuf.append(nc)
                                        nbuf.append(source[i + 1])
                                        i += 2
                                        continue
                                    if nc == '"':
                                        i += 1
                                        break
                                    if nc == "\n":
                                        line_no += 1
                                    nbuf.append(nc)
                                    i += 1
                                nraw = lines[nested_line - 1] if nested_line - 1 < len(lines) else ""
                                results.append((nested_line, "".join(nbuf), nraw))
                                continue
                            i += 1
                        continue
                    buf.append(c)
                    buf.append(source[i + 1])
                    i += 2
                    continue
                if c == '"':
                    i += 1
                    break
                if c == "\n":
                    line_no += 1
                buf.append(c)
                i += 1
            raw_line = lines[start_line - 1] if start_line - 1 < len(lines) else ""
            results.append((start_line, "".join(buf), raw_line))
            continue

        i += 1

    return results


def strip_swift_comments_preserve_lines(source: str) -> str:
    """Replace Swift // and nested /* */ comments with spaces while keeping newlines and strings intact."""
    out: list[str] = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            while i < n and source[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if ch == "/" and nxt == "*":
            depth = 1
            out.extend((" ", " "))
            i += 2
            while i < n and depth > 0:
                if source[i] == "\n":
                    out.append("\n")
                    i += 1
                elif source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    out.extend((" ", " "))
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    out.extend((" ", " "))
                    i += 2
                else:
                    out.append(" ")
                    i += 1
            continue
        if source.startswith('"""', i):
            out.extend(('"', '"', '"'))
            i += 3
            while i < n and not source.startswith('"""', i):
                out.append(source[i])
                i += 1
            if source.startswith('"""', i):
                out.extend(('"', '"', '"'))
                i += 3
            continue
        if ch == '"':
            out.append('"')
            i += 1
            while i < n:
                c = source[i]
                if c == "\\" and i + 1 < n:
                    out.append(c)
                    out.append(source[i + 1])
                    i += 2
                    continue
                out.append(c)
                i += 1
                if c == '"':
                    break
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def split_top_level_swift_args(arg_body: str) -> list[str]:
    """Split a Swift argument list at top-level commas, respecting quotes and nested brackets."""
    parts: list[str] = []
    cur: list[str] = []
    depth = 0
    i = 0
    n = len(arg_body)
    while i < n:
        ch = arg_body[i]
        if ch == '"':
            cur.append(ch)
            i += 1
            while i < n:
                c = arg_body[i]
                if c == "\\" and i + 1 < n:
                    cur.append(c)
                    cur.append(arg_body[i + 1])
                    if arg_body[i + 1] == "(":
                        # Balanced interpolation inside string literal
                        i += 2
                        interp_depth = 1
                        while i < n and interp_depth > 0:
                            ic = arg_body[i]
                            cur.append(ic)
                            if ic == '"':
                                i += 1
                                while i < n:
                                    nc = arg_body[i]
                                    cur.append(nc)
                                    if nc == "\\" and i + 1 < n:
                                        cur.append(arg_body[i + 1])
                                        i += 2
                                        continue
                                    i += 1
                                    if nc == '"':
                                        break
                                continue
                            if ic == "(":
                                interp_depth += 1
                            elif ic == ")":
                                interp_depth -= 1
                            i += 1
                        continue
                    i += 2
                    continue
                cur.append(c)
                i += 1
                if c == '"':
                    break
            continue
        if ch in "([{":
            depth += 1
            cur.append(ch)
        elif ch in ")]}":
            depth = max(0, depth - 1)
            cur.append(ch)
        elif ch == "," and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
        i += 1
    tail = "".join(cur).strip()
    if tail:
        parts.append(tail)
    return parts


def extract_swift_l10n_calls(source: str) -> list[tuple[str, int, str, list[str]]]:
    """Extract (fn_name, line_no, key_expr, extra_args) for every SingeeL10n/L10n tr/fmt call."""
    cleaned = strip_swift_comments_preserve_lines(source)
    calls: list[tuple[str, int, str, list[str]]] = []
    n = len(cleaned)
    for match in SWIFT_L10N_CALL_RE.finditer(cleaned):
        fn_name = match.group(1)
        line_no = cleaned.count("\n", 0, match.start()) + 1
        i = match.end()
        depth = 1
        while i < n and depth > 0:
            ch = cleaned[i]
            if ch == '"':
                i += 1
                while i < n:
                    c = cleaned[i]
                    if c == "\\" and i + 1 < n:
                        if cleaned[i + 1] == "(":
                            i += 2
                            interp_depth = 1
                            while i < n and interp_depth > 0:
                                ic = cleaned[i]
                                if ic == '"':
                                    i += 1
                                    while i < n:
                                        nc = cleaned[i]
                                        if nc == "\\" and i + 1 < n:
                                            i += 2
                                            continue
                                        i += 1
                                        if nc == '"':
                                            break
                                    continue
                                if ic == "(":
                                    interp_depth += 1
                                elif ic == ")":
                                    interp_depth -= 1
                                i += 1
                            continue
                        i += 2
                        continue
                    i += 1
                    if c == '"':
                        break
                continue
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            i += 1
        arg_body = cleaned[match.end() : max(match.end(), i - 1)]
        args = split_top_level_swift_args(arg_body)
        if not args:
            continue
        calls.append((fn_name, line_no, args[0], args[1:]))
    return calls


def verify_sources(
    apple_strings: dict[str, dict[str, str]],
    android_keys: set[str],
    errors: list[str],
    warnings: list[str],
) -> tuple[int, int]:
    apple_keys = set(apple_strings.keys())
    referenced_apple: set[str] = set()
    referenced_android: set[str] = set()

    # 1. Verify Apple Swift files
    for scan_dir in APPLE_SCAN_DIRS:
        if not scan_dir.is_dir():
            continue
        for swift_file in sorted(scan_dir.rglob("*.swift")):
            content = swift_file.read_text(encoding="utf-8")
            rel = swift_file.relative_to(ROOT_DIR)
            rel_posix = "/" + rel.as_posix()

            for fn_name, ln, key_expr, extra_args in extract_swift_l10n_calls(content):
                for lit_match in SWIFT_STRING_LIT_RE.finditer(key_expr):
                    key = lit_match.group(1)
                    if r"\(" in key:
                        prefix = key.split(r"\(", 1)[0]
                        if prefix:
                            for candidate in apple_keys:
                                if candidate.startswith(prefix):
                                    referenced_apple.add(candidate)
                        continue
                    referenced_apple.add(key)
                    if key not in apple_keys:
                        errors.append(f"{rel}:{ln}: missing Apple i18n key '{key}'")
                        continue
                    if "/Shared/iOS/" in rel_posix and key.startswith("mac."):
                        errors.append(
                            f"{rel}:{ln}: cross-platform i18n key leak ('{key}' used inside iOS code)"
                        )
                    elif "/Shared/Mac/" in rel_posix and key.startswith("ios."):
                        errors.append(
                            f"{rel}:{ln}: cross-platform i18n key leak ('{key}' used inside macOS code)"
                        )

                    en_val = apple_strings[key]["en"]
                    placeholders = {int(m.group(1)) for m in PLACEHOLDER_RE.finditer(en_val)}
                    expected_count = (max(placeholders) + 1) if placeholders else 0
                    if fn_name == "tr":
                        if expected_count > 0:
                            errors.append(
                                f"{rel}:{ln}: key '{key}' expects {expected_count} format arg(s); use L10n.fmt instead of L10n.tr"
                            )
                    elif fn_name == "fmt":
                        positional_args = [
                            arg for arg in extra_args if not re.match(r"^languageCode\s*:", arg)
                        ]
                        if expected_count != len(positional_args):
                            errors.append(
                                f"{rel}:{ln}: L10n.fmt('{key}') expects {expected_count} arg(s) for en={en_val!r}, got {len(positional_args)}"
                            )

            if swift_file.resolve() not in CJK_ALLOW_FILES:
                for ln, lit, raw_line in extract_string_literals_with_lines(content, is_swift=True):
                    if "i18n-ignore" in raw_line:
                        continue
                    if CJK_RE.search(lit):
                        errors.append(
                            f"{rel}:{ln}: hardcoded CJK string literal found: {lit!r}"
                        )

    # 2. Verify Android Kotlin files
    if ANDROID_SCAN_DIR.is_dir():
        for kt_file in sorted(ANDROID_SCAN_DIR.rglob("*.kt")):
            content = kt_file.read_text(encoding="utf-8")
            rel = kt_file.relative_to(ROOT_DIR)

            for match in KOTLIN_KEY_RE.finditer(content):
                key = match.group(1)
                referenced_android.add(key)
                if key != "app_name" and key not in android_keys:
                    ln = content.count("\n", 0, match.start()) + 1
                    errors.append(f"{rel}:{ln}: missing Android i18n key 'R.string.{key}'")

            if kt_file.resolve() not in CJK_ALLOW_FILES:
                for ln, lit, raw_line in extract_string_literals_with_lines(content, is_swift=False):
                    if "i18n-ignore" in raw_line:
                        continue
                    if CJK_RE.search(lit):
                        errors.append(
                            f"{rel}:{ln}: hardcoded CJK string literal found: {lit!r}"
                        )

    unused_apple = sorted(apple_keys - referenced_apple - {"common.language.system"})
    if unused_apple:
        warnings.append(
            f"Unused Apple catalog keys ({len(unused_apple)}): "
            + ", ".join(unused_apple[:10])
            + (" ..." if len(unused_apple) > 10 else "")
        )

    unused_android = sorted(android_keys - referenced_android - {"app_name", "common_language_system"})
    if unused_android:
        warnings.append(
            f"Unused Android catalog keys ({len(unused_android)}): "
            + ", ".join(unused_android[:10])
            + (" ..." if len(unused_android) > 10 else "")
        )

    return len(referenced_apple), len(referenced_android)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate and verify Singee 7-language i18n assets.")
    parser.add_argument(
        "--verify",
        action="store_true",
        help="Validate key resolution and assert zero hardcoded CJK UI literals across Swift and Kotlin.",
    )
    parser.add_argument(
        "--check-only",
        action="store_true",
        help="Check whether generated files on disk are up to date without writing.",
    )
    args = parser.parse_args()

    errors: list[str] = []
    warnings: list[str] = []

    apple_strings, apple_infoplist = merge_apple_catalogs(errors)
    android_strings = load_android_catalog(errors)

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        print(f"\ni18n generation failed with {len(errors)} error(s).", file=sys.stderr)
        return 1

    written = 0
    for lang in REQUIRED_LANGS:
        localizable_body = render_apple_strings(apple_strings, lang)
        if write_or_check(
            APPLE_APP_L10N_DIR / f"{lang}.lproj" / "Localizable.strings",
            localizable_body,
            check_only=args.check_only,
            errors=errors,
        ):
            written += 1
        if write_or_check(
            APPLE_SPM_L10N_DIR / f"{lang}.lproj" / "Localizable.strings",
            localizable_body,
            check_only=args.check_only,
            errors=errors,
        ):
            written += 1
        if apple_infoplist:
            infoplist_body = render_apple_strings(apple_infoplist, lang)
            if write_or_check(
                APPLE_APP_L10N_DIR / f"{lang}.lproj" / "InfoPlist.strings",
                infoplist_body,
                check_only=args.check_only,
                errors=errors,
            ):
                written += 1

        android_xml = render_android_xml(android_strings, lang)
        for folder in ANDROID_DIR_MAP[lang]:
            if write_or_check(
                ANDROID_RES_DIR / folder / "strings.xml",
                android_xml,
                check_only=args.check_only,
                errors=errors,
            ):
                written += 1

    ref_apple = 0
    ref_android = 0
    if args.verify:
        ref_apple, ref_android = verify_sources(
            apple_strings,
            set(android_strings.keys()),
            errors,
            warnings,
        )

    for warn in warnings:
        print(f"WARN: {warn}", file=sys.stderr)

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        print(f"\ni18n verification failed with {len(errors)} error(s).", file=sys.stderr)
        return 1

    mode = "checked" if args.check_only else f"updated {written} file(s)"
    print(
        f"OK: i18n {mode} | apple_keys={len(apple_strings)} (infoplist={len(apple_infoplist)}) "
        f"| android_keys={len(android_strings)} | langs={','.join(REQUIRED_LANGS)}"
        + (f" | verified refs: apple={ref_apple}, android={ref_android}" if args.verify else "")
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
