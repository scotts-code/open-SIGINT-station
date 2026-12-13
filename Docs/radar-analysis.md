# Radar analysis

The **Radar** menu opens the **Radar Analysis** window. It shows the radar
emitters found in a stretch of signal: the pulses behind each one, plots of
those pulses, and the radar characteristics that follow from them. This is
step 1 of the radar module planned in the
[MATLAB Radar Toolbox review](radar-toolbox-assessment.md). Like the rest of
the app, it measures first and names nothing: identification stays in
[Phase 4](phase4-identification.md).

It adds no new signal processing. Every number comes from the Phase 2
pipeline ([measuring signal externals](phase2-measurement.md)), with its
uncertainty. The radar module gathers those measurements, works out what
they imply, and draws them. The one new measurement is clipping detection,
which the Phase 2 pipeline now does for every signal.

## Using it

| Command | Where | What it analyzes |
|---|---|---|
| Radar Analysis Window (⌥⌘R) | Radar menu | Opens the window |
| Analyze Selection as Radar (⌥⌘A) | Radar and Analysis menus, and the window | The box drawn on the waterfall: its band and its time, from the raw signal buffer |
| Analyze Recent Signal as Radar | Radar menu, and **Analyze Recent** in the window | The newest 1 to 60 seconds of raw signal (10 by default), in the analysis band, or the whole capture when the band is automatic |
| Save Pulse Table and Reports | Radar menu, and **Save** in the window | Writes `radar_<time>_<frequency>.csv` (one row per pulse) and `.json` (the emitter reports) to the recordings folder |
| Clear Radar Results | Radar menu | Empties the window |

A rotating radar needs at least three main-beam hits to time its scan, so
give it at least three scan periods: about 15 seconds for an airport radar
turning in 4.8 seconds, a minute or more for a slow long-range radar. The
**Raw IQ buffer** setting in the sidebar's history section has to reach back that far (30 seconds by default).

## The window

**Emitter list (left).** One row per radar emitter: a **pulsed** emitter (3 or more
pulses with a PRI pattern) or a **swept** one (an FMCW or over-the-horizon
sweep). Columns: carrier, pulse width, PRI pattern and mean PRI, scan type
and period, pulse count, and how many pulses were clipped. Other signals in
the band (carriers, bursts, impulses) are counted below the list but not
shown, since they aren't radar-like.

**Summary tab.** The measured parameters, each with its standard
uncertainty (k = 1), or the reason it wasn't measured. These are the same
rows as the inspector shows, plus the radar details: stagger positions,
dwell PRIs, jitter, intrapulse chirp, pulse-to-pulse frequency spread, scan
period and 3 dB illumination time. Below them are the derived radar
parameters and the notes.

**Plots tab.** Scatter plots per pulse, and the difference histograms. Red
points are clipped pulses. Trains longer than 5,000 pulses are thinned
evenly for drawing.

| Plot | How to read it |
|---|---|
| Pulse width over time | One band of points is one pulse width; several bands mean several radars or a mode change |
| Frequency over time | Carrier relative to the emitter's mean: flat for a fixed-frequency radar, spread for an agile one |
| Amplitude over time (scan) | A main-beam hump each scan for a rotating radar |
| PRI sequence | The interval after each pulse, in order: flat for constant PRI, repeating levels for stagger, a ramp for sliding, scatter for jitter |
| Delta-TOA | The same intervals against time, so mode changes line up with the scan |
| CDIF histogram | Levels 1 to 4 added together: peaks at every PRI and their sums |
| SDIF histogram | Level 1 with the Milojevic and Popovic threshold (orange line): bars above it are PRIs |

The interval plots leave out silences longer than ten times the median
interval (the gaps between beam hits), so they show the PRI rather than the
scan.

**Pulses tab.** The pulse descriptor words (PDWs) of the selected emitter:
time of arrival, pulse width, carrier, level, SNR, chirp and clipping.

## Derived radar parameters

Each one names its formula and its inputs in the window. Uncertainties are
carried through: relative uncertainties add in quadrature for products and
quotients. A bound stays a bound (for example, a sweep span known only as
"at least" gives a range resolution of "at most").

| Parameter | Formula | Notes |
|---|---|---|
| Maximum unambiguous range | c × mean PRI / 2 | For staggered or dwell-switched PRIs the radar combines PRIs to see further, so this is a guide |
| Duty cycle | mean PW / mean PRI | From the Phase 2 report |
| Range resolution (pulsed) | c / (2 B) with B = chirp rate × PW | Used when the pulses carry a chirp with a time-bandwidth product of 5 or more (pulse compression) |
| Range resolution (pulsed, no chirp) | c × PW / 2 | An uncompressed pulse |
| Blind range | c × PW / 2 | A monostatic radar can't receive while it transmits |
| Rotation rate | 60 / scan period | Revolutions per minute (circular scan); conical scan rate for a conical scan |
| Horizontal beamwidth | 360° × illumination time / scan period | Circular scan only. Assumes a constant rotation and a station near the beam's plane |
| Pulses per beam dwell | illumination time / mean PRI | Pulses the radar puts on a target each scan |
| Range resolution (swept) | c / (2 × sweep span) | |
| Maximum unambiguous range (swept) | c × sweep repetition interval / 2 | A group range; for a sky-wave radar the ground range is shorter |

c is 299,792,458 m/s.

## Clipping

A strong radar's main beam can drive the receiver to full scale, most
easily on an 8-bit receiver such as the HackRF. A clipped pulse's level is
only a lower bound, so the beam's shape and the scan fit go wrong.

**How it is detected.** After pulses are found, the pipeline looks at each
pulse's raw samples between its 50% points (plus one sample either side).
If I or Q reaches 0.99 of full scale at two or more samples, the pulse is
marked clipped (`PulseDescriptor.clipped`). This only works on the
receiver's raw samples: a filtered channel smooths the flat tops away. The
radar window always analyzes raw samples. The inspector measures a filtered
cut-out, so there clipping is reported as not checked.

**What changes when pulses are clipped.**

* The emitter's amplitude comes from the unclipped pulses, as long as at
  least three remain.
* The scan still uses every pulse. A clipped beam top is still the
  strongest part of the scan, so the beam hits and the scan period hold.
* The 3 dB illumination time is withheld ("the main beam is clipped"), and
  so is the beamwidth derived from it.
* The report counts the clipped pulses (`PulseTrainReport.clippedPulses`),
  says what was left out, and tells you to lower the gain.

For the RSPduo, the SDRplay API reports an ADC overload separately (the
**Overload** flag in the status bar), because its samples are scaled after
the ADC and may not reach full scale. When that flag is on during an
analysis, the window adds a note.

## Code

| Where | What |
|---|---|
| `Sources/SIGINTRadar/RadarAnalysis.swift` | `RadarAnalyzer` (runs `SignalAnalyzer`, sorts reports into pulsed and swept emitters), `RadarEmitter`, `RadarAnalysis` |
| `Sources/SIGINTRadar/DerivedRadarParameters.swift` | The formulas above |
| `Sources/SIGINTRadar/RadarPlots.swift` | Plot data: scatter points, intervals, CDIF/SDIF bins with the threshold |
| `Sources/SIGINTRadar/RadarExport.swift` | Pulse table CSV and report JSON |
| `Sources/SIGINTDetect/SignalAnalyzer.swift` | Clipping marks (`clipLevel`, `clippedSamples`), and `Output.emitterPulses`: the pulses behind each pulsed report |
| `Sources/SIGINTUI/StationController+Radar.swift` | `RadarWorkspace` and the analyze and save commands |
| `Sources/SIGINTUI/RadarViews.swift` | The Radar menu items, the window and its Swift Charts plots |

`SIGINTRadar` depends only on `SIGINTDetect` and `SIGINTMeasure`, and it is
pure Swift, so it is tested on Linux.

## Tests

* `SIGINTRadarTests/RadarAnalyzerTests` uses the `radar` preset scene. It
  checks that each of the four radars is a pulsed emitter carrying exactly
  its report's pulses. For the scanning search radar it checks the derived
  parameters against the truth: range 149.9 km, resolution 3 km, duty cycle
  2%, 120 rpm, beamwidth 14.4° and 20 pulses per dwell. It also checks
  pulse compression on the chirped radar (749.5 m for 200 kHz), and range
  figures on the `oth` sweeps.
* The clipping test plays the search radar alone, 32 dB hotter and clamped
  at full scale. Only main-beam pulses may be marked, and fewer than half of
  them. It checks that the amplitude leaves them out, that the scan period
  still comes out at 0.5 s, and that the illumination time and beamwidth
  are withheld.
* `SIGINTRadarTests/RadarPlotsTests` checks the PRI sequence of a
  3-position stagger, the clipped marks, and SDIF bars above threshold at
  the stagger levels.
* `SIGINTUITests/RadarWorkspaceTests` drives the window's controller with
  the simulated receiver. It finds the 20 ms pulsed signal at 10.45 MHz in
  the last second of the analysis band, and saves the pulse table and the
  reports.

## Still to do

* Try it on the air, on DME (962 to 1213 MHz) or secondary-radar
  interrogations at 1030 MHz.
* Write the pulse table as SigMF annotations as well as CSV.
* Later steps of the radar module (labeling, intrapulse, agility, link
  budget, classifier, passive radar): see [future features](future-features.md#radar-analysis-module).
