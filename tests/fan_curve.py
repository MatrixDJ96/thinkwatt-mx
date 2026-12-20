#!/usr/bin/env python3
"""Replay the service's own fan level decision over temperature sequences, without touching
the fan.

Usage: tests/fan_curve.py [--self-test]
  (no argument)  run the cases against the service's current decision
  --self-test    run them against the superseded condition and require a case to break

Exit status: 0 every case passed, or --self-test saw the breakage it looks for; 1 otherwise.
"""

import importlib.machinery
import importlib.util
import os
import sys

# --- The service under test ---

SERVICE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin", "thinkwatt-mxd")


# Imported, not copied, so a change to the curve reaches the test. No bytecode cache: the
# service is a command in bin/, not a package.
def load_service():
    sys.dont_write_bytecode = True

    loader = importlib.machinery.SourceFileLoader("thinkwatt_mxd", SERVICE)
    spec = importlib.util.spec_from_loader("thinkwatt_mxd", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)

    return module


service = load_service()

# --- Decisions ---


# The old rule: any change waited until the temperature was HYSTERESIS below the next band,
# which held the fan down near each threshold (79 C from idle stayed at level 0).
def superseded_decide(forced, t, current):
    up = service.wanted(forced, t)
    down = service.wanted(forced, t + service.HYSTERESIS)

    if up != current and (current is None or down == up):
        return up

    return None


# The level the service settles on after the given temperatures, from a cold start.
def settles_at(forced, *temperatures):
    level = None

    for t in temperatures:
        new = service.decide(forced, t, level)
        if new is not None:
            level = new

    return level


# --- Cases ---

# (name, expected level, FanLevel, temperatures in order)
CASES = (
    ("jump from 45 to 85 goes straight to full speed", "full-speed", "curve", 45, 85),
    ("full speed enters at 80", "full-speed", "curve", 45, 80),
    ("79 stops at level 7", "7", "curve", 45, 79),
    ("no dead band at 70", "4", "curve", 45, 70),
    ("no dead band at 76", "6", "curve", 45, 76),
    ("full speed holds at 78", "full-speed", "curve", 85, 78),
    ("full speed is left at 77", "7", "curve", 85, 77),
    ("level 5 holds at 69", "5", "curve", 71, 69),
    ("level 5 is left at 68", "4", "curve", 71, 68),
    ("no oscillation around 71", "5", "curve", 71, 70, 71, 70, 71),
    ("descent in steps, not in one jump", "2", "curve", 85, 76, 73, 70, 67, 64, 60),
    ("a two-band fall keeps the hysteresis", "5", "curve", 74, 70, 71),
    ("forced level applies at once", "2", "2", 70),
    ("thermal floor overrides a forced level", "full-speed", "2", 60, 90),
    ("thermal floor holds at 85", "full-speed", "2", 90, 85),
    ("thermal floor is left below 85", "2", "2", 90, 84),
    ("forced max applies at once", "full-speed", "max", 40),
)


# --- Main ---


def main(argv):
    self_test = argv[1:] == ["--self-test"]

    if self_test:
        service.decide = superseded_decide

    failures = 0

    for name, want, forced, *temperatures in CASES:
        got = settles_at(forced, *temperatures)

        if got == want:
            service.log(f"OK:   {name}")
        else:
            service.log(f"FAIL: {name}: expected {want}, got {got}")
            failures += 1

    if self_test:
        if failures:
            service.log(f"OK:   self-test, the superseded condition breaks {failures} cases")
            return 0

        service.log("FAIL: self-test, the superseded condition breaks nothing: the test is blind")
        return 1

    if failures:
        service.log(f"FAIL: {failures} cases")
        return 1

    service.log(f"OK: fan curve, {len(CASES)} cases")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
