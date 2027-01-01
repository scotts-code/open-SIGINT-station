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
| Radar Analysis Window (⌥⌘R) | Analysis > Radar | Opens the window |
| Analyze Selection as Radar (⌥⌘A) | Analysis menu and Analysis > Radar, and the window | A box drawn on the waterfall: its band and its time. With several boxes the menu lists them. Each box has its own window |
| Analyze Recent Signal as Radar | Analysis > Radar, and **Analyze Recent** in the window | The newest 1 to 60 seconds of raw signal (10 by default), in the analysis band, or the whole capture when the band is automatic |
| Save Pulse Table and Reports | Analysis > Radar, and **Save** in the window | Writes the pulse table (`.csv`, with a `.json` that says what its columns refer to) and one observation per emitter (`.observations.json`) to the recordings folder, in the [signal characteristics format](signal-characteristics-format.md) |
| Stop Radar Analysis | Analysis > Radar, and **Stop** (Esc) in the window | Ends the running analysis. Closing the window does too |
| Clear Radar Results | Analysis > Radar | Empties the window |

**Analyze Selection** needs the raw signal behind the box. It is copied with
the box when you draw it (see [Selections](controls.md#selections)), so the
box can be analyzed at any time after. When there is none, the window says
why: the box was drawn on signal older than the raw signal buffer, or the
signal had started over since (a recording was moved back, or the source
restarted). A recording that loops keeps its raw signal: a box can reach
across the point where it starts again. While a new analysis
runs, and after one that was stopped or could not run, the title marks what
is shown as an earlier result.

### Signals at the edge of the band

A strong radar just outside the band leaks into it, because a short pulse
spreads over a wide range of frequencies. Its edge looks like pulses of
another radar, with the wrong width and carrier. And a pulse of a radar inside
the band, cut off at the band's edge, measures at the wrong carrier. So the
analysis works on the band plus its own width on either side, as far as the
capture goes, gives each pulse to the signal it came from, and reports the
band's own. For what lies further out, `OutsideSource` checks each pulse
against the whole capture: when the power rises from the pulse's
frequency, without a dip, to a stronger peak outside the band, the pulse is
left out. The notes say how many were, and the header says it in orange when
they are more than a twentieth of the pulses. Widen the band to measure their
radar.

Bandwidth is measured inside the band only. When the signal fills 90% of it,
the occupied bandwidth is given as "at least".

### Crowded bands

Each frequency where energy stands out is filtered from the whole selection
and measured on its own. Impulse noise, or the comb of lines from a switching
supply, can make hundreds of them. The analysis therefore has a limit on how
much signal it filters (`AnalysisBudget`: 1 billion samples in all, which takes
up to about a minute). It measures the strongest first and
always at least 12. If it reaches the limit, the window says in orange how
many weaker signals were not measured. Use a shorter or narrower selection to
measure them.

A rotating radar needs at least three main-beam hits to time its scan, so
give it at least three scan periods: about 15 seconds for an airport radar
turning in 4.8 seconds, a minute or more for a slow long-range radar. The
**Raw I/Q buffer** setting under Raw Signal in the sidebar's Signals tab has to reach back that far (30 seconds by default).

## The window

**Emitter list (left).** One row per radar emitter: a **pulsed** emitter or a **swept**
one (an FMCW or over-the-horizon sweep). A pulsed emitter needs enough pulses
that clicks at random times would not line up the same way: 5 with a constant
PRI, 12 with a stagger, dwell-and-switch or sliding PRI, 20 with a jittered
one, and a mean PRI of at most 50 ms. A jittered train also has to keep going:
if fewer than 12 pulses typically come in a row, it is taken for spikes (a
switching power supply gives short bunches of them at loosely similar
spacing). With nothing left, the header says **No clear radar**. A sweep has to repeat, or last at least 5% of the time analyzed. The
header counts the pulses that belong to emitters and all the pulses found. Columns: carrier, pulse width, PRI pattern and mean PRI, scan type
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

## Intrapulse analysis

Step 3 of the radar module. The **Intrapulse** tab of the Radar Analysis
window says what each pulsed emitter carries inside its pulses (its
modulation on pulse, MOP), and the emitter list gets an **Intrapulse**
column. The analysis runs on up to 12 of the emitter's strongest pulses
that are at least 8 samples long, 6 dB over the noise and not cut by the
start or end of the signal (unclipped pulses first).

Each pulse is mixed down to 0 Hz and tested against a set of models:

| Model | What is tested |
|---|---|
| Unmodulated | A plain carrier |
| LFM | A linear chirp; the slope comes from the lag product z[m + L] z*[m] with L half the pulse, then a small search |
| Barker | Lengths 2, 3, 4, 5, 7, 11 and 13 |
| Frank, P1 | N = 2 to 16 (N² chips) |
| P2 | Even N = 2 to 16 |
| P3, P4 | Square lengths 4 to 256, lengths near the chirp's time-bandwidth product, and lengths near the chip count the phase jumps line up with |
| Frequency hopping | The pulse split into 2 to 16 equal hops with a tone fitted in each |

Every polyphase code is also tried with its phases reversed (the
down-chirp version). Each test is a matched filter: the pulse is multiplied
by the model's conjugate, what is left should be a pure tone, and the share
of the pulse's energy in that tone is the model's **fit**. The fit is
divided by the best a noisy pulse can do (signal over total power, from
the noise just before the pulse), so 100% means "as good as the noise
allows". The chips are tried half a sample early and late too.

The verdict:

* Models within 1.5 points of the best are a tie, and the simplest wins
  (plain, then LFM, then Barker, then polyphase). The others are listed as
  **close**, with a note that a higher sample rate or a stronger pulse
  would separate them. P4 with many short chips is close to LFM, for
  example, and that is a fact about the waveforms, not a fault.
* Frequency hopping is called only when the hop frequencies sit on an even
  grid of distinct levels at least half a hop's bandwidth apart, and the
  hops explain at least 5 points more than any fixed model. The hop order
  is reported; it is a **Costas** array when its displacement vectors are
  all distinct, **stepped frequency** when it is monotonic.
* Below 75% fit the pulse is **unknown modulation**, with what can be said:
  how often the phase jumps, how far apart, and whether it moves between
  two levels (an unlisted binary code) or more.

The emitter's verdict is the one most analyzed pulses give, with the
median fit and a note when pulses disagree. The tab also gives chips or
hops and their length, the chirp rate, the compression ratio
(time-bandwidth product) and the code's peak sidelobe after compression
(Barker-13: -22.3 dB).

For the pulse picked in the pop-up button, three plots: instantaneous
**frequency** (a chirp is a slanted line, hopping a staircase), **phase**
after removing the carrier (a phase code shows flat chips; the winning code
is drawn over it in orange) and **amplitude**. Below them, every model
tested on that pulse with its fit.

The code tables (`PhaseCode`, `CostasArray` in `SIGINTCore`) are shared by
the generator and the analysis. Tests check them against published
properties, not only against each other: the Frank N = 3 table, Barker
sidelobes of at most one chip, zero periodic sidelobes for Frank, P1, P3
and P4 (they are perfect sequences), P4 as P3 shifted by half the chip
rate, and the Welch construction. Sources: N. Levanon and E. Mozeson,
*Radar Signals* (Wiley, 2004); Lewis and Kretschmer, IEEE Trans. AES 1981
and 1982; R. L. Frank, IEEE Trans. IT 1963; J. P. Costas, Proc. IEEE 1984;
Golomb and Taylor, Proc. IEEE 1984; P. E. Pace, *Detecting and
Classifying Low Probability of Intercept Radar* (Artech House, 2009).

**Generator.** `sigint-synth` pulsed emitters take any of these codes:
`{"type": "phaseCode", "family": "p4", "order": 64}` (Barker's order is its
length, Frank, P1 and P2 take N, P3 and P4 the chip count) and
`{"type": "costas", "sequence": [...], "frequencyStepHz": 250000}`. The
truth records the modulation, and for Costas whether the sequence has the
Costas property. The **`intrapulse`** preset has one radar per modulation
at 20 MS/s around 3 GHz: plain, LFM, Barker-13, Frank 16, P1 25, P2 16,
P3 32, P4 64 and a 10-hop Welch Costas array.

**Weak spots found.** In the full `intrapulse` preset, where nine radars
share one PRI and sit 1.8 MHz apart, the Phase 2 pipeline merges or
splits some of the wideband coded emitters (P1, P2, P4 and the plain pulse
next to them), so their intrapulse verdicts come from mixed pulses. Each
radar alone is measured and named correctly. Not built yet: nonlinear FM,
and the ambiguity function of the intercepted pulse.

## Labeling

Step 2 of the radar module: check an analysis by hand and save the result
with the signal, so a real recording can be scored the way synthetic scenes
are scored against their ground truth.

1. Analyze a selection or the recent signal as radar.
2. Open the **Labels** tab and choose **Start Labeling** (also in the Radar
   menu). Every pulse of every radar emitter starts as *detected*.
3. For each emitter in the list: give it a **Name** and **Notes**, set the
   **Intrapulse** label (or take the analysis's verdict with **Use ...**),
   and look through its pulses. **Confirm** the right ones (**Confirm All**
   does every detected pulse), **Reject** the ones that are noise, a
   neighbor or an image, and **Add** pulses the analysis missed (TOA in
   seconds as in the table, width in µs). **Move To** moves selected pulses
   to another emitter or a new one, to split an emitter the analysis merged
   or join one it split.
4. **Save Labeled Clip** writes the analyzed signal and the labels as a new
   SigMF recording (`radar-labels_...`) in the recordings folder. The
   signal is kept for this only when it is at most 32 million samples.

The labels are SigMF annotations, so any SigMF tool sees them: one per
emitter over its first to last pulse, and one per pulse, each with
`core:sample_start`, `core:sample_count`, `core:freq_lower_edge`,
`core:freq_upper_edge`, `core:label` and `core:generator`. Exact values go
in `oss:radar_emitter` (id, kind, intrapulse, checked, pulse count, mean
PRI) and `oss:radar_pulse` (emitter, TOA, width, frequency, level, state).
Rejected pulses are saved too, labeled "not a pulse (rejected)": a later
analysis that finds them again counts them as known false pulses. The app
draws the boxes on the waterfall when the clip is played (Analysis >
Detection > Show Recording Annotations on Waterfall).

**Scoring.** Open a labeled recording, analyze part of it, and choose
**Score Against Recording Labels**. For each labeled emitter the window
gives pulses found out of those labeled, whether they landed in one
analysis emitter or were split, TOA and width errors (bias and RMS), and
whether the intrapulse verdict agrees with the label. Overall it gives the
detected pulses that match no label (and how many of those were already
rejected). A detected pulse matches a labeled one when their TOAs differ by
less than a quarter of the labeled width (at least 1 µs) and their
frequencies by less than 1.5 / PW + 50 kHz. A recording that loops counts
samples on from its end; the score wraps them back.

## Code

| Where | What |
|---|---|
| `Sources/SIGINTRadar/RadarAnalysis.swift` | `RadarAnalyzer` (runs `SignalAnalyzer`, sorts reports into pulsed and swept emitters), `RadarEmitter`, `RadarAnalysis` |
| `Sources/SIGINTRadar/DerivedRadarParameters.swift` | The formulas above |
| `Sources/SIGINTRadar/RadarPlots.swift` | Plot data: scatter points, intervals, CDIF/SDIF bins with the threshold |
| `Sources/SIGINTRadar/RadarExport.swift` | The pulse table and one observation per emitter |
| `Sources/SIGINTRadar/IntrapulseAnalysis.swift` | `IntrapulseAnalyzer`: per-pulse models, verdicts, plot traces |
| `Sources/SIGINTRadar/RadarLabels.swift` | `RadarLabelSet` (draft, edit, SigMF annotations both ways) and `RadarLabelScore` |
| `Sources/SIGINTCore/RadarCodes.swift` | `PhaseCode` (Barker, Frank, P1 to P4), `CostasArray` |
| `Sources/SIGINTDetect/SignalAnalyzer.swift` | Clipping marks (`clipLevel`, `clippedSamples`), and `Output.emitterPulses`: the pulses behind each pulsed report |
| `Sources/SIGINTDetect/OutsideSource.swift` | Finds the pulses that leaked in from outside the band |
| `Sources/SIGINTUI/StationController+Radar.swift` | `RadarWorkspace` and the analyze and save commands |
| `Sources/SIGINTUI/RadarViews.swift` | The items of Analysis > Radar, the window and its Swift Charts plots |

`SIGINTRadar` depends only on `SIGINTCore`, `SIGINTDetect` and
`SIGINTMeasure`, and it is pure Swift, so it is tested on Linux.

## Tests

* `SIGINTRadarTests/RadarAnalyzerTests` uses the `radar` preset scene. It
  checks that each of the four radars is a pulsed emitter carrying exactly
  its report's pulses. For the scanning search radar it checks the derived
  parameters against the truth: range 149.9 km, resolution 3 km, duty cycle
  2%, 120 rpm, beamwidth 14.4° and 20 pulses per dwell. It also checks
  pulse compression on the chirped radar (749.5 m for 200 kHz), and range
  figures on the `oth` sweeps.
* Four more use one second of the same scene, or of one like it. A band that
  cuts off two of the radars must give exactly the two inside it. The whole
  capture must give all four, each in one piece. Pulses of 1 µs inside a
  narrow band must not be taken for leakage. Random clicks must give no
  emitter.
* The clipping test plays the search radar alone, 32 dB hotter and clamped
  at full scale. Only main-beam pulses may be marked, and fewer than half of
  them. It checks that the amplitude leaves them out, that the scan period
  still comes out at 0.5 s, and that the illumination time and beamwidth
  are withheld.
* `SIGINTRadarTests/RadarPlotsTests` checks the PRI sequence of a
  3-position stagger, the clipped marks, and SDIF bars above threshold at
  the stagger levels.
* `SIGINTRadarTests/RadarExportTests` checks the pulse table and the
  observations against the analysis they came from, and the per-pulse
  uncertainties against the synthetic truth.
* `SIGINTUITests/RadarWorkspaceTests` drives the window's controller with
  the simulated receiver. It finds the 20 ms pulsed signal at 10.45 MHz in
  the last second of the analysis band, and saves the pulse table and the
  reports. It also checks that Stop, and closing the last window, end a
  running analysis, that a box from before a recording looped is refused with
  the reason, and that earlier results are marked.
* `SIGINTDetectTests/AnalysisBudgetTests` checks that a comb of 30 carriers
  is measured in full by default. With the limit reached, only the strongest
  are measured and the notes say how many are missing.

## Still to do

* Try it on the air, on DME (962 to 1213 MHz) or secondary-radar
  interrogations at 1030 MHz.
* Add labels to an open recording in place (today they go into a new clip).
* Nonlinear FM and the ambiguity function of the intercepted pulse.
* Later steps of the radar module (agility, link budget, classifier,
  passive radar): see [future features](future-features.md#radar-analysis-module).
