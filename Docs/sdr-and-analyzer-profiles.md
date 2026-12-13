# HackRF One, tinySA Ultra+ and the LBE-1421 GPSDO

Every front end gets a capability profile (`ReceiverProfile` in
`SIGINTProfiles`), and the measurement engine works out each uncertainty from
that profile. This page covers three more pieces of hardware: the HackRF One
(an I/Q SDR), the tinySA Ultra+ ZS407 (a spectrum analyzer that gives power
sweeps, not I/Q) and the Leo Bodnar LBE-1421 (a GPS-disciplined reference).

**None of them has a driver yet.** The profiles let you plan measurements and
check settings now. The drivers are listed in [future features](future-features.md).

The code is in `SDRProfiles.swift`, `SweepCapability.swift` and
`GPSDODevices.swift`. `ReceiverProfile.builtInLibrary` now lists the RSPduo,
the HackRF One, the amateur radio profiles and the tinySA, in that order.

## HackRF One (`greatscottgadgets-hackrf-one`)

| Figure | Value | Source |
|--------|-------|--------|
| Coverage | 1 MHz to 6 GHz | GSG HackRF One docs |
| Sample rate | 2 to 20 MS/s complex; use 8 MS/s or more | GSG docs, "Sampling Rate and Baseband Filters" |
| ADC | 8 bits (MAX5864), about 50 dB quantization-limited range | GSG docs |
| Usable bandwidth | 75% of the sample rate | libhackrf sets the baseband filter to at most 75% |
| Gain | RF amp 0 or about 11 dB, IF 0 to 40 dB (8 dB steps), baseband 0 to 62 dB (2 dB steps), no AGC | GSG docs, "Setting Gain Controls for RX" |
| Maximum input | -5 dBm with the RF amp on | GSG docs |
| Reference | 25 MHz crystal, about 25 ppm (not published; see below) | schematic and crystal datasheet |
| Clock input | 10 MHz, SMA, high impedance, 0 V to 3.0-3.3 V square wave | GSG docs, "External Clock Interface" |

The app is receive only. The profile describes the receive path, and a future
driver must never start transmit.

Great Scott Gadgets don't publish a frequency accuracy. The schematic's main
crystal is an Abracon ABM8-25.000MHZ-10-D1G-T: 10 ppm tolerance plus 15 ppm
over temperature, so the profile uses 25 ppm and lists it in
`uncertainValues`. At 1 GHz that is about 41 kHz of possible difference
between two captures, which is why the HackRF benefits most from a GPSDO. With
the LBE-1421 locked, the same figure is about 0.03 Hz.

It is a zero-IF receiver, so expect a DC spike at the center: tune the signal
of interest off center.

The HackRF also has a firmware sweep mode (`hackrf_sweep`), so its profile
lists both I/Q and power sweeps. Sweep levels are relative dB until a level
calibration is applied.

## tinySA Ultra+ ZS407 (`tinysa-ultra-plus-zs407`)

The tinySA is a swept spectrum analyzer. Its USB interface returns power
readings against frequency, not I/Q. The `scan` command returns up to 450
points as text, and `scanraw` streams any number of points in binary. There is
no I/Q command and no raw sample stream.

So it is a **sweep-only source**. Profiles now have a `dataProducts` field
(I/Q, power sweeps, or both; I/Q when absent, so older profiles still load)
and a `sweepCapability` that holds the sweep limits. `SweepAccuracy` is the
sweep version of `AccuracyModel`:

- **Frequency.** The specification gives frequency accuracy as the selected
  RBW. The model takes that as a uniform bound (RBW / sqrt 3), or the point
  spacing if that is coarser, and adds the reference term. The reference
  accuracy isn't published, so 5 ppm is assumed. Two carriers can be told
  apart when they are at least one RBW and two points apart.
- **Level.** Within ±2 dB after calibration below 5.3 GHz, ±5 dB above (6 to
  7.3 GHz assumed the same), with 0.5 dB detector resolution. These are
  absolute dBm at the input, which the SDRs only reach after a level
  calibration. That makes the tinySA a useful level check for them.
- **Time.** Over 1000 points per second at the widest RBW, so a 450-point
  sweep takes at least 0.45 s. A short burst at one frequency is seen only if
  it overlaps the moment its point is read. The model gives that chance as
  an upper bound.
- **Not measurable.** Pulse width, PRI, time of arrival, rise time,
  modulation and decoding all need I/Q (`SweepAccuracy.iqOnlyMeasurements`).
  Opening the tinySA as an I/Q receiver returns a `noIQStream` settings
  issue.

The tinySA's zero-span mode gives power against time at one frequency, down
to 50 µs bursts at the 850 kHz RBW. It could give coarse pulse timing on
radars someday, but that isn't modeled yet.

## Leo Bodnar LBE-1421 (`GPSDODevice.leoBodnarLBE1421`)

| Figure | Value |
|--------|-------|
| Outputs | Two SMA outputs, set independently: OUT1 1 Hz to 800 MHz (or 1 PPS), OUT2 1 Hz to 1.4 GHz |
| Waveform | 3.3 V CMOS square wave from a 50 ohm source: 3.3 V p-p into high impedance, 1.65 V p-p into 50 ohms |
| Power | +11 dBm below 400 MHz; low power mode +6 dBm |
| Accuracy | About 1e-11 within a minute of lock, 1e-12 at 1000 s |
| Setup | Over USB-C; settings are stored in the unit. Factory default is 10 MHz |

**One unit can clock both receivers at once.** Set one output to 24 MHz for
the RSPduo and the other to 10 MHz for the HackRF. `GPSDODevice.plan(for:)`
checks this. It gives each receiver its own output and checks the frequency
and level against the receiver's `externalClockInput`:

- RSPduo: 24 MHz on MCX, 1 to 3.3 V p-p. Normal power fits, whether the
  input is high impedance or 50 ohms. Low power mode into 50 ohms is about
  0.93 V p-p, under the minimum, so keep normal power. The RSPduo looks for
  the clock only at power-up, so connect the reference before USB.
- HackRF One: 10 MHz on SMA, high impedance, 0 to 3.3 V. The LBE's 3.3 V into
  high impedance is right at the limit. The datasheet doesn't say whether the
  output is DC-coupled. Check with a scope that it doesn't swing below 0 V
  before connecting it.
- If OUT1 is switched to 1 PPS, only OUT2 is left as a clock. Neither
  receiver has a PPS input, so leave PPS off.

In the app, choose **External reference** in Calibration > Reference, set the
clock frequency to what the receiver takes (24 or 10 MHz), then pick **Fill In
from a Known GPSDO**. That loads the LBE-1421's ratings. Set the GPS lock state
from the unit's lock light.

Holdover and free-running accuracy aren't published. The model uses 0.01 ppm
and 2 ppm and lists both in `uncertainValues`.
