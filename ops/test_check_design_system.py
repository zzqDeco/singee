#!/usr/bin/env python3
"""Unit tests for ops/check-design-system.sh."""
from __future__ import annotations

import json
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

OPS_DIR = Path(__file__).resolve().parent
SCRIPT = OPS_DIR / "check-design-system.sh"
LINE_FORMAT_RE = re.compile(r"^.+:\d+: (?:DS0(?:0[0-9]|10)|L10N001) .+$")


def run_gate(*args: str, cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["bash", str(SCRIPT), *args],
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        check=False,
    )


def run_json(*args: str, cwd: Path | None = None) -> tuple[subprocess.CompletedProcess[str], dict]:
    res = run_gate("--json", *args, cwd=cwd)
    return res, json.loads(res.stdout)


def write_text(path: Path, content: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    return path


class CheckDesignSystemRulesTests(unittest.TestCase):
    def _scan_swift(self, code: str, rel_path: str = "apps/Singee/Sources/Shared/Feature.swift") -> dict:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_text(root / rel_path, code)
            res, data = run_json("--root", str(root))
            self.assertEqual(res.returncode, 0, res.stderr)
            return data

    def test_ds001_corner_radius_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "let a = RoundedRectangle(cornerRadius: 12)\n"
            "let b = RoundedRectangle(cornerRadius: 4.5)\n"
            "let c = RoundedRectangle(cornerRadius:0)\n"
            "let d = view.cornerRadius(8)\n"
        )
        self.assertEqual(bad["counts"]["DS001"], 4)
        self.assertEqual([v["line"] for v in bad["violations"]], [1, 2, 3, 4])

        good = self._scan_swift(
            "let a = RoundedRectangle(cornerRadius: SingeeRadius.medium)\n"
            "let b = Capsule()\n"
            "let c = RoundedRectangle(cornerRadius: .zero)\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds002_system_font_size_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "Text(\"hi\").font(.system(size: 14))\n"
            "Text(\"hi\").font( .system( size: 11, weight: .bold))\n"
            "let f = Font.system(size: 10, weight: .medium)\n"
        )
        self.assertEqual(bad["counts"]["DS002"], 3)

        good = self._scan_swift(
            "Text(\"hi\").singeeTextStyle(.body)\n"
            "Text(\"hi\").font(.headline)\n"
            "Text(\"hi\").font(.system(.body, design: .rounded))\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds003_spacing_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "VStack(spacing: 6) {}\n"
            "HStack(spacing: 10) {}\n"
            "VStack(spacing: 14.5) {}\n"
            "HStack(spacing: 20) {}\n"
        )
        self.assertEqual(bad["counts"]["DS003"], 4)

        good = self._scan_swift(
            "VStack(spacing: 0) {}\n"
            "VStack(spacing: 2) {}\n"
            "VStack(spacing: 4) {}\n"
            "VStack(spacing: 8) {}\n"
            "VStack(spacing: 12) {}\n"
            "VStack(spacing: 16) {}\n"
            "VStack(spacing: 24) {}\n"
            "VStack(spacing: 32) {}\n"
            "VStack(spacing: 4.0) {}\n"
            "VStack(spacing: SingeeSpacing.m) {}\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds004_padding_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "v.padding(6)\n"
            "v.padding(.horizontal, 10)\n"
            "v.padding(.vertical, 5.5)\n"
            "v.padding(.top, 18)\n"
        )
        self.assertEqual(bad["counts"]["DS004"], 4)

        good = self._scan_swift(
            "v.padding(0)\n"
            "v.padding(2)\n"
            "v.padding(4)\n"
            "v.padding(8)\n"
            "v.padding(12)\n"
            "v.padding(16)\n"
            "v.padding(24)\n"
            "v.padding(32)\n"
            "v.padding(.horizontal, 12)\n"
            "v.padding(.vertical, 8.0)\n"
            "v.padding(SingeeSpacing.l)\n"
            "v.padding(.horizontal, SingeeSpacing.m)\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds005_color_white_black_opacity_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "let a = Color.white.opacity(0.1)\n"
            "let b = Color.black.opacity(0.2)\n"
            "let c = Text(\"x\").foregroundStyle(.white.opacity(0.9))\n"
            "let d = view.shadow(color: .black.opacity(0.4), radius: 2)\n"
        )
        self.assertEqual(bad["counts"]["DS005"], 4)

        good = self._scan_swift(
            "let a = SingeeColor.stageBorder\n"
            "let b = Color.primary.opacity(SingeeOpacity.subtle)\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds006_color_red_initializer_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "let a = Color(red: 0.1, green: 0.2, blue: 0.3)\n"
            "let b = Color( red: 1, green: 0, blue: 0)\n"
            "let c = Color(white: 0.2)\n"
            "let d = Color(hue: 0.5, saturation: 0.4, brightness: 0.8)\n"
            "let e = Color(.sRGB, white: 0.5)\n"
            "let f = Color(.displayP3, red: 1, green: 0, blue: 0)\n"
            "let g = Text(\"x\").foregroundStyle(.purple)\n"
        )
        self.assertEqual(bad["counts"]["DS006"], 7)

        good = self._scan_swift(
            "let a = SingeeColor.brand\n"
            "let b = Color.red\n"
            "let c = Color(nsColor: .windowBackgroundColor)\n"
            "let d = Color(uiColor: .systemBackground)\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds007_deprecated_api_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "let a = SingeePalette.vocalAccent\n"
            "v.studioCard()\n"
            "v.studioInset(cornerRadius: SingeeRadius.medium)\n"
        )
        self.assertEqual(bad["counts"]["DS007"], 3)

        good = self._scan_swift(
            "let a = SingeeColor.vocal\n"
            "v.singeeStageSurface(.card)\n"
            "v.singeeStageSurface(.inset)\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds008_track_color_tint_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "v.tint(SingeeColor.vocal)\n"
            "v.tint(SingeeColor.bgm)\n"
            "v.tint(SingeePalette.vocalAccent)\n"
            "v.tint(SingeePalette.bgmAccent)\n"
            "v.tint(\n"
            "    SingeeColor.vocal\n"
            ")\n"
        )
        self.assertEqual(bad["counts"]["DS008"], 5)
        self.assertEqual(bad["counts"]["DS007"], 2)

        good = self._scan_swift(
            "v.tint(SingeeColor.brand)\n"
            "v.tint(SingeeColor.vocalText)\n"
            "v.tint(SingeeColor.bgmText)\n"
            "v.foregroundStyle(SingeeColor.vocal)\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds009_bordered_prominent_positive_and_negative(self) -> None:
        bad = self._scan_swift(
            "Button(\"Save\") {}\n"
            "    .buttonStyle(.borderedProminent)\n"
            "Button(\"Go\") {}.buttonStyle( .borderedProminent )\n"
        )
        self.assertEqual(bad["counts"]["DS009"], 2)
        self.assertEqual([v["line"] for v in bad["violations"]], [2, 3])

        good = self._scan_swift(
            "Button(\"Save\") {}\n"
            "    .buttonStyle(.singeePrimary)\n"
            "Button(\"Cancel\") {}\n"
            "    .buttonStyle(.bordered)\n"
            "let note = \"do not use .borderedProminent\"\n"
        )
        self.assertEqual(good["total"], 0)

    def test_ds010_shell_stage_boundary(self) -> None:
        bad = self._scan_swift(
            "let bg = SingeeColor.stageCanvas\n"
            "let card = Text(\"x\").singeeStageSurface(.card)\n",
            rel_path="apps/Singee/Sources/Shared/Mac/MacSettingsView.swift",
        )
        self.assertEqual(bad["counts"]["DS010"], 2)

        stage_ok = self._scan_swift(
            "let bg = SingeeColor.stageCanvas\n"
            "let card = Text(\"x\").singeeStageSurface(.card)\n",
            rel_path="apps/Singee/Sources/Shared/Mac/RecordView.swift",
        )
        self.assertEqual(stage_ok["total"], 0)


class WaiversAndExclusionsTests(unittest.TestCase):
    def test_waiver_with_reason_exempts_line(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_text(
                root / "apps/Singee/Sources/Shared/Knob.swift",
                "let r = RoundedRectangle(cornerRadius: 6) // ds-allow: custom rotary knob\n"
                "let f = Text(\"x\").font(.system(size: 9)) // ds-allow: dial tick mark\n",
            )
            res, data = run_json("--root", str(root), "--strict")
            self.assertEqual(res.returncode, 0, res.stdout)
            self.assertEqual(data["total"], 0)
            self.assertEqual(data["counts"]["DS000"], 0)

    def test_waiver_without_reason_reports_ds000_and_does_not_waive(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_text(
                root / "apps/Singee/Sources/Shared/BadWaiver.swift",
                "let a = RoundedRectangle(cornerRadius: 6) // ds-allow:\n"
                "let b = RoundedRectangle(cornerRadius: 7) // ds-allow:    \n"
                "let c = RoundedRectangle(cornerRadius: 9) // ds-allow\n"
                "let d = RoundedRectangle(cornerRadius: SingeeRadius.small) // ds-allow-note not a waiver\n",
            )
            res, data = run_json("--root", str(root), "--strict")
            self.assertEqual(res.returncode, 1)
            self.assertEqual(data["counts"]["DS000"], 3)
            self.assertEqual(data["counts"]["DS001"], 3)

    def test_comments_and_strings_ignored_but_interpolation_scanned(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_text(
                root / "apps/Singee/Sources/Shared/StringsAndComments.swift",
                "// cornerRadius: 12\n"
                "/* Color.white.opacity(0.2) */\n"
                "let s = \"Color(red: 1, green: 0, blue: 0)\"\n"
                "let m = \"\"\"\n"
                "  spacing: 10\n"
                "\"\"\"\n"
                "let interp = \"\\(Color.black.opacity(0.5))\"\n",
            )
            res, data = run_json("--root", str(root))
            self.assertEqual(res.returncode, 0)
            self.assertEqual(data["total"], 1)
            self.assertEqual(data["counts"]["DS005"], 1)
            self.assertEqual(data["violations"][0]["line"], 7)

    def test_exclusions_apply_in_repo_scan_and_explicit_paths(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad_code = "let r = RoundedRectangle(cornerRadius: 12)\n"
            excluded = [
                root / "apps/Singee/Sources/Shared/DesignSystem/Tokens/Colors.swift",
                root / "apps/Singee/Sources/Shared/DesignSystem/Components/Button.swift",
                root / "apps/Singee/Sources/Shared/DesignSystem/Feedback/Toast.swift",
                root / "apps/Singee/Sources/Shared/DesignSystem/DesignSystemGallery.swift",
            ]
            for path in excluded:
                write_text(path, bad_code)

            included = write_text(
                root / "apps/Singee/Sources/Shared/DesignSystem/StudioControls.swift",
                bad_code,
            )

            res, data = run_json("--root", str(root))
            self.assertEqual(res.returncode, 0)
            self.assertEqual(data["files_scanned"]["swift"], 1)
            self.assertEqual(data["total"], 1)
            self.assertTrue(data["violations"][0]["file"].endswith("StudioControls.swift"))

            res_explicit, data_explicit = run_json(
                "--root",
                str(root),
                "--strict",
                *[str(p) for p in excluded],
            )
            self.assertEqual(res_explicit.returncode, 0)
            self.assertEqual(data_explicit["files_scanned"]["swift"], 0)
            self.assertEqual(data_explicit["total"], 0)

            res_inc, data_inc = run_json("--root", str(root), "--strict", str(included))
            self.assertEqual(res_inc.returncode, 1)
            self.assertEqual(data_inc["total"], 1)


class LocalizationRuleTests(unittest.TestCase):
    def test_l10n001_duplicates_comments_and_waiver(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            strings_path = root / "apps/Singee/Resources/Localization/en.lproj/Localizable.strings"
            write_text(
                strings_path,
                '/* Header comment with "quotes" = "fake"; */\n'
                '"common.cancel" = "Cancel";\n'
                '/*\n'
                '  Multiline comment\n'
                '  "ignored.a" = "Cancel";\n'
                '*/\n'
                '"action.save" = "Save \\"Draft\\"";\n'
                '"action.cancel_dup" = "Cancel";\n'
                '"action.cancel_waived" = "Cancel"; // ds-allow: intentional distinct context\n'
                '"action.cancel_bad_waiver" = "Cancel"; // ds-allow:\n',
            )
            # Non-English strings must be ignored during directory/repo scans
            write_text(
                root / "apps/Singee/Resources/Localization/zh-Hans.lproj/Localizable.strings",
                '"common.cancel" = "取消";\n'
                '"other.cancel" = "取消";\n',
            )

            res, data = run_json("--root", str(root))
            self.assertEqual(res.returncode, 0)
            self.assertEqual(data["files_scanned"]["l10n"], 1)
            self.assertEqual(data["counts"]["L10N001"], 2)
            self.assertEqual(data["counts"]["DS000"], 1)
            l10n_lines = [v["line"] for v in data["violations"] if v["rule"] == "L10N001"]
            self.assertEqual(l10n_lines, [8, 10])
            ds000_lines = [v["line"] for v in data["violations"] if v["rule"] == "DS000"]
            self.assertEqual(ds000_lines, [10])

    def test_l10n001_unique_values_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            strings_path = root / "apps/Singee/Resources/Localization/en.lproj/Localizable.strings"
            write_text(
                strings_path,
                '/* Unique strings */\n'
                '"common.cancel" = "Cancel";\n'
                '"common.done" = "Done";\n'
                '"common.save" = "Save";\n',
            )
            res, data = run_json("--root", str(root), "--strict")
            self.assertEqual(res.returncode, 0)
            self.assertEqual(data["total"], 0)

    def test_explicit_localizable_strings_fixture_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fixture = write_text(
                Path(tmp) / "Localizable.strings",
                '/* fixture */\n'
                '"a" = "Hello";\n'
                '"b" = "Hello";\n',
            )
            res, data = run_json("--strict", str(fixture))
            self.assertEqual(res.returncode, 1)
            self.assertEqual(data["counts"]["L10N001"], 1)
            self.assertEqual(data["violations"][0]["line"], 3)

    def test_malformed_localizable_strings_reports_ds000(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fixture = write_text(
                Path(tmp) / "Localizable.strings",
                '"ok" = "Valid";\n'
                '"missing_semicolon" = "Oops"\n'
                'stray_token\n',
            )
            res, data = run_json("--strict", str(fixture))
            self.assertEqual(res.returncode, 1)
            self.assertGreaterEqual(data["counts"]["DS000"], 2)


class CliBehaviorTests(unittest.TestCase):
    def test_report_vs_strict_exit_codes_and_text_output(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_text(
                root / "apps/Singee/Sources/Shared/View.swift",
                "let r = RoundedRectangle(cornerRadius: 10)\n",
            )
            rep_default = run_gate("--root", str(root))
            self.assertEqual(rep_default.returncode, 0)
            lines = rep_default.stdout.splitlines()
            self.assertRegex(lines[0], LINE_FORMAT_RE)
            self.assertIn("DS001    1", rep_default.stdout)
            self.assertIn("TOTAL    1", rep_default.stdout)

            rep_explicit = run_gate("--report", "--root", str(root))
            self.assertEqual(rep_explicit.returncode, 0)

            strict_fail = run_gate("--strict", "--root", str(root))
            self.assertEqual(strict_fail.returncode, 1)

            write_text(
                root / "apps/Singee/Sources/Shared/View.swift",
                "let r = RoundedRectangle(cornerRadius: SingeeRadius.medium)\n",
            )
            strict_pass = run_gate("--strict", "--root", str(root))
            self.assertEqual(strict_pass.returncode, 0)
            self.assertIn("TOTAL    0", strict_pass.stdout)

    def test_path_args_restrict_scan(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clean = write_text(
                root / "apps/Singee/Sources/Shared/Clean.swift",
                "let r = RoundedRectangle(cornerRadius: SingeeRadius.small)\n",
            )
            write_text(
                root / "apps/Singee/Sources/Shared/Dirty.swift",
                "let r = RoundedRectangle(cornerRadius: 15)\n",
            )
            res, data = run_json("--root", str(root), "--strict", str(clean))
            self.assertEqual(res.returncode, 0)
            self.assertEqual(data["files_scanned"]["swift"], 1)
            self.assertEqual(data["total"], 0)

    def test_invalid_option_and_missing_path_exit_2(self) -> None:
        bad_opt = run_gate("--not-a-flag")
        self.assertEqual(bad_opt.returncode, 2)

        missing_path = run_gate("/nonexistent/singee-design-gate-path")
        self.assertEqual(missing_path.returncode, 2)


if __name__ == "__main__":
    unittest.main()
