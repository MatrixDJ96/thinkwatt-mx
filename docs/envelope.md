# The power envelope

In the `performance` profile, under full load, the stock machine holds 22.00 W. The hottest
core settles at 67.6 °C, thirty degrees below its limit, and the fan stays at level 3. Neither
the silicon nor the cooling stops it. The limit that binds is STAPM (Skin Temperature Aware
Power Management).

## The skin temperature target

STAPM is not a fixed number. The SMU recomputes it continuously from a skin temperature target
and lowers it as the chassis warms.

The target is the one input that moves STAPM. The firmware sets it to 37 °C in `performance`.
ThinkWatt MX writes a higher one through the patched `amd_pmf` attribute `stt_skin_temp_apu`
([`kernel.md`](kernel.md)). The power then settles wherever the chassis reaches the new target.

`skin_temp` in `metrics` regularly reads above `stt_apu`. This is normal: the target is where
the SMU starts removing power, not a temperature the skin cannot exceed.

## Results

Measured under `stress-ng --cpu 16 --cpu-method matrixprod`, 150 s per run
([`measurements.md`](measurements.md)):

|                 | stock    | target 47, fan curve | target 47, fan `max` |
| --------------- | -------- | -------------------- | -------------------- |
| sustained power | 22.00 W  | 33.00 W              | 33.00 W              |
| all-core clock  | 3149 MHz | 3818 MHz             | 3834 MHz             |
| hottest core    | 67.6 °C  | 76–79 °C             | 72.0 °C              |
| skin            | 42.4 °C  | 44.1 °C              | 43.0 °C              |
| fan             | 2477 rpm | 3205–4830 rpm        | 4800 rpm             |

The raised target gives 21% more sustained clock for 11 W. Its cost is the skin temperature,
about 2 °C higher. Running the fan at full speed lowers the core temperature but adds no power.

## Why 33 W

With the target at 47 °C the limits read STAPM 43 W, PPT fast 43 W and PPT slow 33 W. The
sustained power stops exactly on PPT slow, which the skin target does not move.

PPT slow can be raised, but that breaks the control loop. A run with PPT slow at 35 W and the
target at 55 °C held 35 W, while the skin rose from 39.9 to 47.3 °C in 180 s and was still
rising. At a target the skin never reaches, the SMU never cuts power. At 47 °C the skin
settles, and 33 W is where it settles. ThinkWatt MX therefore changes the target only.

## The firmware tables

The DSDT holds `STTS`, twenty tables of twelve SMU parameters. `DSTT(n)` sends one table to the
SMU through ALIB. Parameter `0x22` is the skin target; `0x2E`, `0x06` and `0x07` are the STT
minimum, PPT fast and PPT slow. The STT minimum is the floor the SMU can lower STAPM to. Each
value measured on this machine is one of these entries:

| tables | skin      | STT min | PPT fast | PPT slow | used for                |
| ------ | --------- | ------- | -------- | -------- | ----------------------- |
| 6, 16  | 28 °C     | 10 W    | 10 W     | 10 W     | low-power               |
| 3, 13  | 31 °C     | 14 W    | 30 W     | 25 W     | lap mode in performance |
| 8, 18  | 37 °C     | 22 W    | 43 W     | 33 W     | performance             |
| 7, 17  | 31, 33 °C | 14 W    | 30 W     | 25 W     | balanced                |
| 4, 14  | not sent  | 6 W     | 6 W      | 6 W      | emergency               |

`DSTT` skips a zero entry, so tables 4 and 14 leave the skin target as it was. STAPM is in no
table: the SMU moves it with the skin temperature. In `performance` it read 22 W once the skin
passed the 37 °C target and 25.9 W right after a lap mode clear; with a raised target it rises
to PPT fast, 43 W.

Fn+H, Fn+M and Fn+L run `_Q6D`, `_Q6E` and `_Q6F`, which send PSC modes 7, 5 and 3; with lap
mode off, `DCSE` maps every one to the `balanced` table 7/17. Left alone, Fn+H and Fn+M kept
`platform_profile` at `performance` on PPT slow 25 W, and Fn+L left it `custom` (measured
2026-11-11). The patched `amd_pmf` now takes the three keys from the firmware and the service
asks `tuned-ppd` for the profile each sets ([`kernel.md`](kernel.md)): within a second of a key
the profile's table lands, PPT slow 33, 25 or 10 W, and KDE and the applet follow, also for two
keys inside one second (measured 2026-11-11).

## The firmware takes the target back

The firmware sends a table again on several events: a profile change, a power-source change, a
battery change and a lap mode change. Two EC queries send one without an event the service
sees, at times that are not known ([`../ROADMAP.md`](../ROADMAP.md)):

- `_Q3E` calls `DSTT` when EC register `MAXP` reads `0`;
- `_Q40`, a thermal status change, sends one through `DYTC`: the emergency table, 4 or 14,
  while EC field `TSL1` has any of the bits `0x77` set and `CICF` is not `0x0C` (with `CICF` at
  `0x0C` it sends none), and the current mode's table otherwise.

The patched `amd_pmf` sees every run of `DSTT`, whatever calls it, and counts it in
`stt_tables` ([`kernel.md`](kernel.md)). The service writes the target again after each table
and after each event it can see ([`dbus.md`](dbus.md#events)). The emergency table's 6 W limits
stay in force: the service writes only the skin target.

Writing `0` to `stt_skin_temp_apu` puts back the target of the latest table the override went
over ([`kernel.md`](kernel.md)).
