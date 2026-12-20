# Contributing

Issues and pull requests are welcome. Security problems are reported privately, as described in
[`SECURITY.md`](SECURITY.md).

## Reporting a bug

Use the bug report form. It asks for the machine type, the BIOS and EC versions, the kernel
release and the service log, which most problems need.

## Setting up

The gates need `gettext` and PyGObject in the system `python3` (`python3-gobject` on Fedora).
`shellcheck`, `shfmt` and `ruff` come from a venv in the repository, pinned in
`requirements.txt`. Build it from the system interpreter, which sees PyGObject; a `python3`
from another manager does not:

```bash
/usr/bin/python3 -m venv --system-site-packages .venv
.venv/bin/pip install -r requirements.txt
```

After a change to `requirements.txt`, run the `pip` line again. Run every gate, then prove that
the linters, the width guard and the locale gate reject bad input:

```bash
scripts/check.sh
scripts/check.sh --self-test
```

The gates cover line width, `shellcheck`, `shfmt`, `ruff`, the applet's translations and the
fan curve test. CI runs both commands on every push and pull request.

## Testing a change

The installed copies run, not the repository. After a change, install and restart:

```bash
kmods/build.sh
scripts/install.sh
sudo systemctl restart thinkwatt-mx-kmods thinkwatt-mx
```

Then check the service as a `wheel` user, in the `performance` profile:

```bash
S=io.github.matrixdj96.ThinkwattMX
P=/io/github/matrixdj96/ThinkwattMX
busctl set-property $S $P $S Ceiling u 47
busctl call $S $P $S ReadLimits
busctl set-property $S $P $S Ceiling u 0
busctl call $S $P $S ReadLimits
```

`ReadLimits` should show `stt_apu` at 47 while the target is set, and at 37 after the release.
Two writes must be refused:

```bash
busctl set-property $S $P $S FanLevel s 9
sudo -u nobody busctl set-property $S $P $S FanLevel s 4
```

The first returns `Error.InvalidValue`, the second `Error.NotAuthorized`. To see the target
written again in the log after a battery event, set it and simulate one:

```bash
busctl set-property $S $P $S Ceiling u 47
echo change | sudo tee /sys/class/power_supply/BAT0/uevent
```

To run the applet in a window without restarting `plasmashell`:

```bash
plasmawindowed io.github.matrixdj96.thinkwattmx
```

## Pull requests

- Follow the conventions in [`AGENTS.md`](AGENTS.md). The file is written for coding agents and
  applies to people as well.
- Keep one commit per change, with a subject in the style of the history.
- A release tag names the `metadata.json` Version of its commit (`v1.3.0` is
  `Bumped package version to 1.3.0`): the updater compares the two.
- Nothing may talk to the SMU except through the kernel's drivers, `amd_pmf` and `amdgpu`
  ([`docs/smu.md`](docs/smu.md)).
