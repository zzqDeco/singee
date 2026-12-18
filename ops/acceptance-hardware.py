#!/usr/bin/env python3
"""Opt-in real-hardware audio acceptance harness (Phase 0 scaffold).

Refuses to run unless SINGEE_HARDWARE_ACCEPTANCE=1 is explicitly set by the
operator. Writes a mode-0600 JSON report under SINGEE_EVIDENCE_DIR (default:
`.runtime/`) without logging private filesystem paths, hostnames, user names,
raw audio, song titles, or other running application names.

Exit codes:
  0 - all required hardware scenarios verified and passed
  1 - refused (missing opt-in env) or at least one scenario failed
  2 - no failures, but one or more scenarios remain unverified
"""
from __future__ import annotations

import argparse
import json
import os
import platform
import secrets
import sys
import time
from pathlib import Path

OPT_IN_ENV = "SINGEE_HARDWARE_ACCEPTANCE"
EVIDENCE_DIR_ENV = "SINGEE_EVIDENCE_DIR"
HARNESS_NAME = "hardware-acceptance"

SCENARIOS: tuple[tuple[str, str], ...] = (
    ("macos-wired-headphones-latency", "macOS wired headphones low-latency monitoring round-trip"),
    ("macos-usb-mic-clock-drift", "macOS USB microphone + 3.5 mm headphone drift over sustained take"),
    ("macos-bluetooth-hfp-avoidance", "macOS Bluetooth warning and HFP profile avoidance"),
    ("macos-speaker-feedback-lock", "macOS built-in speaker feedback lock enforcement"),
    ("macos-tap-mode-hot-switch", "macOS Core Audio Process Tap unmuted vs mutedWhenTapped hot-switch"),
    ("macos-tap-crash-audio-recovery", "macOS Process Tap system audio recovery after process exit"),
    ("macos-tap-self-exclusion-silence", "macOS self-exclusion silence verification on bgm_raw.wav"),
    ("ios-headphone-unplug-interruption", "iOS headphone unplug and audio session interruption handling"),
)


def write_evidence_report(evidence_dir: Path, run_id: str, payload: dict) -> str:
    evidence_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    filename = f"{HARNESS_NAME}-{run_id}.json"
    path = evidence_dir / filename
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            json.dump(payload, handle, indent=2, sort_keys=True)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
    except Exception:
        try:
            path.unlink()
        except OSError:
            pass
        raise
    return filename


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="acceptance-hardware.py",
        description="Opt-in real-hardware audio acceptance harness for Singee.",
    )
    parser.parse_args(argv)

    if os.environ.get(OPT_IN_ENV) != "1":
        print(
            f"Refusing to run real-hardware acceptance without {OPT_IN_ENV}=1.",
            file=sys.stderr,
        )
        return 1

    run_id = secrets.token_hex(8)
    scenario_records = [
        {
            "id": scenario_id,
            "title": title,
            "status": "unverified",
            "reason": "Phase 0 scaffold: interactive real-hardware capture runner not yet implemented.",
        }
        for scenario_id, title in SCENARIOS
    ]
    unverified_ids = [record["id"] for record in scenario_records]

    report = {
        "schemaVersion": 1,
        "harness": HARNESS_NAME,
        "runId": run_id,
        "timestampNs": time.time_ns(),
        "status": "unverified",
        "host": {
            "os": sys.platform,
            "arch": platform.machine(),
        },
        "scenarios": scenario_records,
        "unverified": unverified_ids,
    }

    evidence_dir = Path(os.environ.get(EVIDENCE_DIR_ENV) or ".runtime")
    report_filename = write_evidence_report(evidence_dir, run_id, report)

    print(
        f"Hardware acceptance incomplete (runId={run_id}): "
        f"{len(unverified_ids)} scenario(s) unverified; "
        f"wrote mode-0600 report '{report_filename}' inside configured evidence directory."
    )
    return 2


if __name__ == "__main__":
    sys.exit(main())
