# thinkwatt-mx: power management for the ThinkPad L14 Gen 6 AMD

A root service on the system bus (`bin/thinkwatt-mxd`, Python with PyGObject), two patched
kernel drivers built per release, and a KDE Plasma 6 applet. Its subject is one machine, the
reference ThinkPad (type 21S9, BIOS `R2UET33W`, Fedora Atomic with the OGC kernel): every
measurement in `docs/` was taken there. The units run installed copies, never the tree.

## Build & run

```bash
# the gates' venv, once and after each change to requirements.txt
/usr/bin/python3 -m venv --system-site-packages .venv
.venv/bin/pip install -r requirements.txt
# drivers for the running kernel into kmods/<release>/
kmods/build.sh
# copies, units, SELinux rule, policy, applet; no start
scripts/install.sh
# the fresh drivers and service
sudo systemctl restart thinkwatt-mx-kmods thinkwatt-mx
# every gate: width, lint, format, locale, fan test
scripts/check.sh
# the linters, width guard and locale gate refuse bad input
scripts/check.sh --self-test
```

- `kmods/build.sh` needs the kernel headers and the network.
- `scripts/install.sh` copies `bin/thinkwatt-mxd`, `bin/thinkwatt-mx-update`, `kmods/swap.sh`
  and every `kmods/<release>/` to `/usr/local/libexec/thinkwatt-mx/`: a change in the tree
  reaches the system only after it and a restart. It always restarts `plasmashell`.
- `scripts/check.sh` needs `gettext` and runs `shellcheck`, `shfmt`, `ruff` and `python3` from
  `.venv`; CI runs both check commands in a Fedora container on every push and pull request.
- `busctl` is the service's command line; the interface is `docs/dbus.md`.
- `sudo systemctl start thinkwatt-mx-update` runs what the applet's update button runs: the
  latest release, or the drivers for a new kernel (`docs/install.md`).

## Conventions

- This repo configures one machine, the reference ThinkPad, so its files carry that host's
  facts (model, firmware, kernel, measurements): this overrides the user-level rule that routes
  machine facts to auto-memory.
- Bash starts with `#!/usr/bin/env bash` and `set -euo pipefail`, Python with a module
  docstring; Bash and Python lines stop at 100 columns.
- Commands in `bin/` and `tools/` have no extension; other scripts keep theirs.
- Everything in the tree is English, including every line a script prints, except the Italian
  translations: `widget/po/it.po` and the `[it]` keys of `metadata.json`. A refusal goes to
  stderr as `FAIL:` and names the offending value.
- Applet strings are English `i18n` sources. After a string change, run
  `widget/build-locale.sh` and translate every new entry of `widget/po/it.po`, leaving `msgstr`
  empty only where Italian keeps the English text, and no `fuzzy` or `#~` entries.
- A design assumption that measurement disproved gets a row in `CHANGELOG.md`; open work goes
  to `ROADMAP.md`.
- A guard or a test case exists only for a state a host reaches.
- A script that guards something ships a `--self-test` that feeds it bad input and requires the
  refusal.

## Gotchas

- Only the kernel's drivers talk to the SMU: `amd_pmf` for the skin target and the limits,
  `amdgpu` for the GPU level and readings. A `ryzenadj` call concurrent with another SMU client
  (a second `ryzenadj`, or the firmware's AML on a power-source change) wedges the mailbox and
  takes the GPU down (`docs/smu.md`).
- Without the SELinux rule `scripts/install.sh` lays on
  `/usr/local/libexec/thinkwatt-mx/kmods(/.*)?`, the kernel refuses the patched modules:
  `thinkwatt-mx-kmods` fails with `FAIL: <file> refused to load`, `thinkwatt-mx` does not
  start, and no log line names the missing label.
- Both fan curve gates fail with `No module named 'gi'` when `.venv` was built from a `python3`
  without PyGObject, such as a version manager's shim: `tests/fan_curve.py` imports the
  service. Build it from `/usr/bin/python3`.
- The QML D-Bus module wraps every value: the applet reads through `plain()` and refreshes with
  `updateAll()`.
- A QML D-Bus map write crashes `plasmashell` when the property is missing from the service's
  introspection, as it is for `tuned-ppd`. The profile is written with `Properties.Set`,
  `(ssv)` and a `DBus.variant`.
- Inside `fullRepresentation` and `compactRepresentation`, an `Item` property shadows an outer
  id of the same name: no id may be named `state` or `scale`.
- A restart of `thinkwatt-mx` zeroes `Ceiling`, and so does a profile change away from
  `performance`; Fn+H back leaves it at 0. Put back the value in force: the last
  `Ceiling = <n>` line of `journalctl -u thinkwatt-mx`, the applet's `skinTarget`.
- A hand restart of `plasmashell` (`kquitapp6`, then `systemctl --user start`) can start as
  the shell still quits and leave the panel down: `scripts/install.sh --applet` restarts it.
- `tools/tp-bench-power` and `tools/tp-bench-soc` load the machine and lag the desktop; the
  protocol is in `docs/measurements.md`.

## Boundaries

- `scripts/install.sh`, `systemctl` on the units, `thinkwatt-mx-update.service`, the benches
  and any write to the service or to sysfs act on the running machine's kernel, fan and power
  limits: run them only on the owner's go. `scripts/check.sh` and the read-only
  `busctl get-property` and `ReadFigures` calls need none.

## Docs

- `docs/kernel.md`: what each patch adds and how `swap.sh` loads it, before touching `kmods/`.
- `docs/envelope.md` and `docs/lapmode.md`: before changing what the service writes, and why.
- `docs/fan.md`: the curve and its hysteresis, before touching the fan loop.
- `docs/firmware.md`: regenerating the LVFS image and its extraction, which git ignores.
