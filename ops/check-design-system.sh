#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v python3 >/dev/null 2>&1; then
  printf 'check-design-system: python3 is required\n' >&2
  exit 2
fi

SINGEE_DESIGN_ROOT="${ROOT_DIR}" exec python3 - "$@" <<'PY'
from __future__ import annotations

import json
import os
import pathlib
import re
import sys
from dataclasses import dataclass

RULES_ORDER = [
    "DS000",
    "DS001",
    "DS002",
    "DS003",
    "DS004",
    "DS005",
    "DS006",
    "DS007",
    "DS008",
    "DS009",
    "DS010",
    "L10N001",
]

ALLOWED_SPACING_VALUES = {0.0, 2.0, 4.0, 8.0, 12.0, 16.0, 24.0, 32.0}

SWIFT_RULE_SPECS: list[tuple[str, re.Pattern[str], str]] = [
    (
        "DS001",
        re.compile(r"\bcornerRadius:\s*[0-9]+(?:\.[0-9]+)?|\.cornerRadius\(\s*[0-9]+(?:\.[0-9]+)?"),
        "literal cornerRadius is forbidden; use SingeeRadius tokens",
    ),
    (
        "DS002",
        re.compile(r"(?:\.font\(\s*|Font)\.system\(\s*size:"),
        "literal .font(.system(size:)) / Font.system(size:) is forbidden; use singeeTextStyle(_:) or semantic text styles",
    ),
    (
        "DS003",
        re.compile(r"\bspacing:\s*([0-9]+(?:\.[0-9]+)?)"),
        "non-token spacing literal '{value}'; use SingeeSpacing (0, 2, 4, 8, 12, 16, 24, 32)",
    ),
    (
        "DS004",
        re.compile(r"\.padding\(\s*(?:\.[a-z]+\s*,\s*)?([0-9]+(?:\.[0-9]+)?)"),
        "non-token padding literal '{value}'; use SingeeSpacing (0, 2, 4, 8, 12, 16, 24, 32)",
    ),
    (
        "DS005",
        re.compile(r"(?:\bColor|(?<![\w.]))\.(?:white|black)\.opacity\("),
        "hardcoded white/black .opacity(...) is forbidden; use SingeeColor or SingeeOpacity tokens",
    ),
    (
        "DS006",
        re.compile(r"\bColor\(\s*(?:red:|white:|hue:|\.sRGB\b|\.displayP3\b)|(?<![\w])\.purple\b"),
        "hardcoded Color(red:/white:/hue:/.sRGB/.displayP3) or raw .purple is forbidden; use SingeeColor tokens",
    ),
    (
        "DS007",
        re.compile(r"\bSingeePalette\.|\bstudioCard\(|\bstudioInset\("),
        "deprecated design API (SingeePalette / studioCard / studioInset); use SingeeColor / singeeStageSurface",
    ),
    (
        "DS008",
        re.compile(r"\.tint\(\s*(?:SingeePalette\.(?:vocalAccent|bgmAccent)|SingeeColor\.(?:vocal|bgm))\b"),
        "track color (.vocal/.bgm) must not be used in .tint(...); use semantic accent or .borderedProminent",
    ),
    (
        "DS009",
        re.compile(r"\.borderedProminent\b"),
        "'.borderedProminent' is forbidden outside DesignSystem/; use '.buttonStyle(.singeePrimary)' for AA contrast",
    ),
]

DS_ALLOW_RE = re.compile(r"\bds-allow\b(?!-)(.*)$")
DS_ALLOW_REASON_RE = re.compile(r"^\s*:\s*(.*)$")
SHELL_FILE_RE = re.compile(r"(?:SettingsView|ProjectList.*|ProjectRow|ModelPackSheet)\.swift$")
STAGE_TOKEN_RE = re.compile(r"\bSingeeColor\.stage\w*\b|\.singeeStageSurface\s*\(")


@dataclass(frozen=True)
class Violation:
    file: str
    line: int
    rule: str
    message: str


def usage() -> str:
    return (
        "Usage: ops/check-design-system.sh [--report | --strict] [--json] [--root DIR] [PATH ...]\n"
        "\n"
        "Options:\n"
        "  --report      Report violations and exit 0 (default)\n"
        "  --strict      Exit 1 if any violation is found\n"
        "  --json        Emit machine-readable JSON summary to stdout\n"
        "  --root DIR    Override repository root directory\n"
        "  -h, --help    Show this help message and exit 0\n"
        "\n"
        "Optional PATH arguments restrict scanning to the given files or directories.\n"
    )


def parse_args(argv: list[str]) -> tuple[bool, bool, pathlib.Path, list[str]]:
    strict = False
    json_output = False
    root_override: str | None = None
    paths: list[str] = []

    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--":
            paths.extend(argv[i + 1 :])
            break
        if arg in ("-h", "--help"):
            sys.stdout.write(usage())
            sys.exit(0)
        if arg == "--report":
            strict = False
        elif arg == "--strict":
            strict = True
        elif arg == "--json":
            json_output = True
        elif arg == "--root":
            i += 1
            if i >= len(argv):
                print("check-design-system: --root requires an argument", file=sys.stderr)
                sys.exit(2)
            root_override = argv[i]
        elif arg.startswith("--root="):
            root_override = arg.split("=", 1)[1]
        elif arg.startswith("-"):
            print(f"check-design-system: unknown option: {arg}", file=sys.stderr)
            sys.exit(2)
        else:
            paths.append(arg)
        i += 1

    env_root = os.environ.get("SINGEE_DESIGN_ROOT") or str(pathlib.Path.cwd())
    root_dir = pathlib.Path(root_override or env_root).resolve()
    if not root_dir.is_dir():
        print(f"check-design-system: root directory not found: {root_dir}", file=sys.stderr)
        sys.exit(2)

    return strict, json_output, root_dir, paths


def is_excluded_swift_path(path: pathlib.Path) -> bool:
    posix = "/" + path.as_posix().lstrip("/")
    if "/DesignSystem/Tokens/" in posix:
        return True
    if "/DesignSystem/Components/" in posix:
        return True
    if "/DesignSystem/Feedback/" in posix:
        return True
    if posix.endswith("/DesignSystem/DesignSystemGallery.swift"):
        return True
    return False


def format_display_path(path: pathlib.Path, root_dir: pathlib.Path, cwd: pathlib.Path) -> str:
    for base in (root_dir, cwd):
        try:
            return path.relative_to(base).as_posix()
        except ValueError:
            continue
    return path.as_posix()


def inspect_ds_allow(comment_body: str, line_no: int, waived_lines: set[int], invalid_waivers: list[int]) -> None:
    match = DS_ALLOW_RE.search(comment_body)
    if not match:
        return
    tail = match.group(1)
    reason_match = DS_ALLOW_REASON_RE.match(tail)
    if reason_match and reason_match.group(1).strip():
        waived_lines.add(line_no)
    else:
        invalid_waivers.append(line_no)


def preprocess_swift(source: str) -> tuple[str, set[int], list[int]]:
    """Strip Swift comments and string contents while preserving newlines and collecting ds-allow waivers."""
    out: list[str] = []
    waived_lines: set[int] = set()
    invalid_waivers: list[int] = []
    n = len(source)
    i = 0
    line_no = 1

    # Stack entries: ("interp", paren_depth, str_kind, hashes)
    # str_kind in {"single", "multi"}
    interp_stack: list[tuple[int, str, int]] = []

    def skip_line_comment(start: int) -> int:
        end = start + 2
        while end < n and source[end] != "\n":
            end += 1
        body = source[start + 2 : end]
        inspect_ds_allow(body, line_no, waived_lines, invalid_waivers)
        out.extend(" " for _ in range(start, end))
        return end

    def skip_block_comment(start: int) -> int:
        nonlocal line_no
        depth = 1
        out.extend((" ", " "))
        pos = start + 2
        while pos < n and depth > 0:
            ch = source[pos]
            nxt = source[pos + 1] if pos + 1 < n else ""
            if ch == "/" and nxt == "*":
                depth += 1
                out.extend((" ", " "))
                pos += 2
            elif ch == "*" and nxt == "/":
                depth -= 1
                out.extend((" ", " "))
                pos += 2
            else:
                if ch == "\n":
                    out.append("\n")
                    line_no += 1
                else:
                    out.append(" ")
                pos += 1
        return pos

    def scan_string(start: int, hashes: int) -> int:
        nonlocal line_no
        # start points at the opening '"' (after any '#' characters).
        is_multi = source.startswith('"""', start)
        if is_multi:
            out.extend(('"', '"', '"'))
            pos = start + 3
        else:
            out.append('"')
            pos = start + 1

        escape_seq = "\\" + ("#" * hashes)
        closing_quote = ('"""' if is_multi else '"') + ("#" * hashes)

        while pos < n:
            if source.startswith(closing_quote, pos):
                out.extend(list(closing_quote))
                return pos + len(closing_quote)

            if source.startswith(escape_seq, pos):
                after_esc = pos + len(escape_seq)
                if after_esc < n and source[after_esc] == "(":
                    # String interpolation \(...)
                    out.extend(" " for _ in range(len(escape_seq)))
                    out.append("(")
                    interp_stack.append((1, "multi" if is_multi else "single", hashes))
                    return after_esc + 1
                if after_esc < n:
                    if source[after_esc] == "\n":
                        out.extend(" " for _ in range(len(escape_seq)))
                        out.append("\n")
                        line_no += 1
                    else:
                        out.extend(" " for _ in range(len(escape_seq) + 1))
                    pos = after_esc + 1
                    continue

            ch = source[pos]
            if ch == "\n":
                out.append("\n")
                line_no += 1
                if not is_multi:
                    return pos + 1
            else:
                out.append(" ")
            pos += 1
        return pos

    def resume_string(pos: int, kind: str, hashes: int) -> int:
        nonlocal line_no
        is_multi = kind == "multi"
        escape_seq = "\\" + ("#" * hashes)
        closing_quote = ('"""' if is_multi else '"') + ("#" * hashes)
        while pos < n:
            if source.startswith(closing_quote, pos):
                out.extend(list(closing_quote))
                return pos + len(closing_quote)
            if source.startswith(escape_seq, pos):
                after_esc = pos + len(escape_seq)
                if after_esc < n and source[after_esc] == "(":
                    out.extend(" " for _ in range(len(escape_seq)))
                    out.append("(")
                    interp_stack.append((1, kind, hashes))
                    return after_esc + 1
                if after_esc < n:
                    if source[after_esc] == "\n":
                        out.extend(" " for _ in range(len(escape_seq)))
                        out.append("\n")
                        line_no += 1
                    else:
                        out.extend(" " for _ in range(len(escape_seq) + 1))
                    pos = after_esc + 1
                    continue
            ch = source[pos]
            if ch == "\n":
                out.append("\n")
                line_no += 1
                if not is_multi:
                    return pos + 1
            else:
                out.append(" ")
            pos += 1
        return pos

    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        if ch == "/" and nxt == "/":
            i = skip_line_comment(i)
            continue
        if ch == "/" and nxt == "*":
            i = skip_block_comment(i)
            continue

        if interp_stack:
            depth, kind, hashes = interp_stack[-1]
            if ch == "(":
                interp_stack[-1] = (depth + 1, kind, hashes)
                out.append(ch)
                i += 1
                continue
            if ch == ")":
                depth -= 1
                out.append(ch)
                i += 1
                if depth == 0:
                    interp_stack.pop()
                    i = resume_string(i, kind, hashes)
                else:
                    interp_stack[-1] = (depth, kind, hashes)
                continue

        if ch == "#":
            k = i
            while k < n and source[k] == "#":
                k += 1
            if k < n and source[k] == '"':
                hashes = k - i
                out.extend("#" * hashes)
                i = scan_string(k, hashes)
                continue

        if ch == '"':
            i = scan_string(i, 0)
            continue

        out.append(ch)
        if ch == "\n":
            line_no += 1
        i += 1

    return "".join(out), waived_lines, invalid_waivers


def scan_swift_file(path: pathlib.Path, display_path: str) -> list[Violation]:
    source = path.read_text(encoding="utf-8")
    cleaned, waived_lines, invalid_waivers = preprocess_swift(source)
    violations: list[Violation] = []

    for ln in invalid_waivers:
        violations.append(
            Violation(
                file=display_path,
                line=ln,
                rule="DS000",
                message="ds-allow waiver requires a non-empty reason ('// ds-allow: <reason>')",
            )
        )

    for rule, pattern, msg_template in SWIFT_RULE_SPECS:
        for match in pattern.finditer(cleaned):
            start_line = cleaned.count("\n", 0, match.start()) + 1
            end_line = cleaned.count("\n", 0, match.end()) + 1
            if start_line in waived_lines or end_line in waived_lines:
                continue

            if rule in ("DS003", "DS004"):
                val_str = match.group(1)
                try:
                    val = float(val_str)
                except ValueError:
                    continue
                if val in ALLOWED_SPACING_VALUES:
                    continue
                message = msg_template.format(value=val_str)
            else:
                message = msg_template

            violations.append(
                Violation(
                    file=display_path,
                    line=start_line,
                    rule=rule,
                    message=message,
                )
            )

    if SHELL_FILE_RE.search(path.name):
        for match in STAGE_TOKEN_RE.finditer(cleaned):
            start_line = cleaned.count("\n", 0, match.start()) + 1
            end_line = cleaned.count("\n", 0, match.end()) + 1
            if start_line in waived_lines or end_line in waived_lines:
                continue
            violations.append(
                Violation(
                    file=display_path,
                    line=start_line,
                    rule="DS010",
                    message="stage surface/color token is forbidden in shell view; use native system surfaces",
                )
            )

    return violations


def scan_localizable_strings(path: pathlib.Path, display_path: str) -> list[Violation]:
    source = path.read_text(encoding="utf-8")
    n = len(source)
    i = 0
    line_no = 1
    waived_lines: set[int] = set()
    invalid_waivers: list[int] = []
    entries: list[tuple[int, str, str, int]] = []  # (key_line, key, value, end_line)

    def skip_ws_and_comments(pos: int) -> int:
        nonlocal line_no
        while pos < n:
            ch = source[pos]
            nxt = source[pos + 1] if pos + 1 < n else ""
            if ch in (" ", "\t", "\r"):
                pos += 1
            elif ch == "\n":
                line_no += 1
                pos += 1
            elif ch == "/" and nxt == "/":
                end = pos + 2
                while end < n and source[end] != "\n":
                    end += 1
                inspect_ds_allow(source[pos + 2 : end], line_no, waived_lines, invalid_waivers)
                pos = end
            elif ch == "/" and nxt == "*":
                pos += 2
                while pos < n:
                    if source[pos] == "*" and pos + 1 < n and source[pos + 1] == "/":
                        pos += 2
                        break
                    if source[pos] == "\n":
                        line_no += 1
                    pos += 1
            else:
                break
        return pos

    syntax_errors: list[tuple[int, str]] = []

    def skip_to_recovery(pos: int) -> int:
        nonlocal line_no
        while pos < n and source[pos] not in (";", "\n"):
            pos += 1
        if pos < n:
            if source[pos] == "\n":
                line_no += 1
            pos += 1
        return pos

    def read_quoted(pos: int) -> tuple[str, int, bool]:
        nonlocal line_no
        chars: list[str] = []
        pos += 1  # skip opening '"'
        while pos < n:
            ch = source[pos]
            if ch == "\\":
                if pos + 1 < n:
                    esc = source[pos + 1]
                    if esc == "n":
                        chars.append("\n")
                    elif esc == "r":
                        chars.append("\r")
                    elif esc == "t":
                        chars.append("\t")
                    elif esc == '"':
                        chars.append('"')
                    elif esc == "\\":
                        chars.append("\\")
                    else:
                        chars.append("\\" + esc)
                    pos += 2
                    continue
            if ch == '"':
                return "".join(chars), pos + 1, True
            if ch == "\n":
                line_no += 1
            chars.append(ch)
            pos += 1
        return "".join(chars), pos, False

    while i < n:
        i = skip_ws_and_comments(i)
        if i >= n:
            break
        if source[i] == '"':
            key_line = line_no
            key, i, key_closed = read_quoted(i)
            if not key_closed:
                syntax_errors.append((key_line, "malformed .strings entry: unterminated key string"))
                break
            i = skip_ws_and_comments(i)
            if i < n and source[i] == "=":
                i += 1
                i = skip_ws_and_comments(i)
                if i < n and source[i] == '"':
                    value, i, val_closed = read_quoted(i)
                    if not val_closed:
                        syntax_errors.append((key_line, f'malformed .strings entry for "{key}": unterminated value string'))
                        break
                    i = skip_ws_and_comments(i)
                    if i < n and source[i] == ";":
                        i += 1
                        # Check for a trailing // ds-allow comment on the same line after ';'
                        j = i
                        while j < n and source[j] in (" ", "\t", "\r"):
                            j += 1
                        if j + 1 < n and source[j] == "/" and source[j + 1] == "/":
                            end = j + 2
                            while end < n and source[end] != "\n":
                                end += 1
                            inspect_ds_allow(source[j + 2 : end], line_no, waived_lines, invalid_waivers)
                            i = end
                        entries.append((key_line, key, value, line_no))
                        continue
                    syntax_errors.append((key_line, f'malformed .strings entry for "{key}": missing trailing semicolon'))
                    if line_no == key_line:
                        i = skip_to_recovery(i)
                    continue
                syntax_errors.append((key_line, f'malformed .strings entry for "{key}": expected quoted value after "="'))
                i = skip_to_recovery(i)
                continue
            syntax_errors.append((key_line, f'malformed .strings entry for "{key}": expected "=" after key'))
            i = skip_to_recovery(i)
            continue
        syntax_errors.append((line_no, f"malformed .strings syntax: unexpected token '{source[i]}'"))
        i = skip_to_recovery(i)

    violations: list[Violation] = []
    for ln, err_msg in syntax_errors:
        violations.append(
            Violation(
                file=display_path,
                line=ln,
                rule="DS000",
                message=err_msg,
            )
        )
    for ln in invalid_waivers:
        violations.append(
            Violation(
                file=display_path,
                line=ln,
                rule="DS000",
                message="ds-allow waiver requires a non-empty reason ('// ds-allow: <reason>')",
            )
        )

    seen_values: dict[str, tuple[int, str]] = {}
    for key_line, key, value, end_line in entries:
        if value not in seen_values:
            seen_values[value] = (key_line, key)
            continue
        if key_line in waived_lines or end_line in waived_lines:
            continue
        first_line, first_key = seen_values[value]
        violations.append(
            Violation(
                file=display_path,
                line=key_line,
                rule="L10N001",
                message=(
                    f'duplicate English value "{value}" on key "{key}" '
                    f'(already defined for "{first_key}" at line {first_line})'
                ),
            )
        )

    return violations


def collect_targets(
    root_dir: pathlib.Path,
    cwd: pathlib.Path,
    paths: list[str],
) -> tuple[list[pathlib.Path], list[pathlib.Path]]:
    swift_set: set[pathlib.Path] = set()
    l10n_set: set[pathlib.Path] = set()

    if not paths:
        shared_dir = root_dir / "apps/Singee/Sources/Shared"
        if shared_dir.is_dir():
            for p in shared_dir.rglob("*.swift"):
                if p.is_file() and not is_excluded_swift_path(p):
                    swift_set.add(p.resolve())
        en_strings = root_dir / "apps/Singee/Resources/Localization/en.lproj/Localizable.strings"
        if en_strings.is_file():
            l10n_set.add(en_strings.resolve())
        return sorted(swift_set), sorted(l10n_set)

    for raw in paths:
        candidate = pathlib.Path(raw)
        if candidate.is_absolute():
            resolved = candidate
        elif (cwd / candidate).exists():
            resolved = cwd / candidate
        elif (root_dir / candidate).exists():
            resolved = root_dir / candidate
        else:
            print(f"check-design-system: path not found: {raw}", file=sys.stderr)
            sys.exit(2)

        if not resolved.exists():
            print(f"check-design-system: path not found: {raw}", file=sys.stderr)
            sys.exit(2)

        resolved = resolved.resolve()
        if resolved.is_file():
            if resolved.suffix == ".swift":
                if not is_excluded_swift_path(resolved):
                    swift_set.add(resolved)
            elif resolved.name == "Localizable.strings" or resolved.suffix == ".strings":
                parent_name = resolved.parent.name
                if parent_name == "en.lproj" or not parent_name.endswith(".lproj"):
                    l10n_set.add(resolved)
        elif resolved.is_dir():
            for p in resolved.rglob("*.swift"):
                if p.is_file() and not is_excluded_swift_path(p):
                    swift_set.add(p.resolve())
            for p in resolved.rglob("Localizable.strings"):
                if p.is_file() and p.parent.name == "en.lproj":
                    l10n_set.add(p.resolve())

    return sorted(swift_set), sorted(l10n_set)


def main() -> int:
    strict, json_output, root_dir, paths = parse_args(sys.argv[1:])
    cwd = pathlib.Path.cwd().resolve()
    swift_files, l10n_files = collect_targets(root_dir, cwd, paths)

    violations: list[Violation] = []
    for p in swift_files:
        violations.extend(scan_swift_file(p, format_display_path(p, root_dir, cwd)))
    for p in l10n_files:
        violations.extend(scan_localizable_strings(p, format_display_path(p, root_dir, cwd)))

    violations.sort(key=lambda v: (v.file, v.line, v.rule, v.message))

    counts = {rule: 0 for rule in RULES_ORDER}
    for v in violations:
        counts[v.rule] = counts.get(v.rule, 0) + 1

    mode = "strict" if strict else "report"
    total = len(violations)

    if json_output:
        payload = {
            "mode": mode,
            "files_scanned": {
                "swift": len(swift_files),
                "l10n": len(l10n_files),
            },
            "total": total,
            "counts": counts,
            "violations": [
                {
                    "file": v.file,
                    "line": v.line,
                    "rule": v.rule,
                    "message": v.message,
                }
                for v in violations
            ],
        }
        print(json.dumps(payload, indent=2))
    else:
        for v in violations:
            print(f"{v.file}:{v.line}: {v.rule} {v.message}")

        print("")
        print(f"Design System Gate Summary (mode={mode})")
        print("=" * 60)
        print(f"Files scanned: swift={len(swift_files)}, l10n={len(l10n_files)}")
        for rule in RULES_ORDER:
            print(f"  {rule:<8} {counts[rule]}")
        print("-" * 60)
        print(f"  TOTAL    {total}")

    if strict and total > 0:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
