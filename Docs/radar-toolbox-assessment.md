# What to take from the MATLAB Radar Toolbox

Written 2026-12-13. This is an assessment, not a plan of record: nothing
here is built yet. It goes through the application areas of the MathWorks
Radar Toolbox documentation
([Applications](https://www.mathworks.com/help/radar/applications.html))
and asks, for each one, whether it makes sense for open-SIGINT-station. It
ends with a proposal for a radar analysis module and a **Radar** menu, and
an order to build it in.

## The yardstick

The Radar Toolbox is written for people who **build radars**: they own the
transmitter, know the waveform, and process their own echoes. This app is
the other side of the link. It is a passive, receive-only station:

* an RSPduo (1 kHz to 2 GHz; one channel up to 8 MHz wide, or two channels
  of about 1.5 MHz each on a shared clock in dual-tuner mode) and ham radio
  I/Q sources;
* no transmitter, no antenna array, so no bearings yet;
* the rule from the requirements: measure the externals first (frequency,
  bandwidth, PW, PRI, scan, sweep), each with its uncertainty, and only then
  try to name the emitter.

So a toolbox feature fits when it helps **measure or understand a radar we
can hear**. It does not fit when it needs our own transmitter, our own
echoes, an array, a band we can't receive (most radars live at 2.7 GHz and
up: S, C, X, Ku and the 24/77 GHz automotive bands), or many MHz of
bandwidth.

### Radars we can actually hear between HF and 2 GHz

This list matters more than any toolbox feature, because it says what the
radar tools will be pointed at. Whether each one is audible depends on where
you are.

| Band | Radar or radar-like emitter | What makes it interesting |
|---|---|---|
| 3 to 30 MHz | Over-the-horizon radars (ROTHR, JORN, Kontayner and others) | FMCW sweeps and FMOP pulses; already in the signature library |
| 4 to 45 MHz | CODAR / SeaSonde ocean radars | FMCW with a slow sweep; in the US allocation table |
| HF | Ionosondes (pulsed) and chirp sounders (FMCW) | Pulsed and swept sounders, a good daily test target |
| 30 to 50 MHz | Meteor radars | Pulsed VHF |
| 420 to 450 MHz | Phased-array early-warning radars (PAVE PAWS / UEWR) | Electronic scan: no steady rotation |
| 449 and 915 MHz, 1.29 GHz | Wind profilers | Pulsed, vertical beams, steady patterns |
| 960 to 1215 MHz | DME and TACAN pulse pairs | Not radar, but the best pulsed signal around for testing |
| 1030 MHz | Secondary surveillance radar interrogations | Shows the ATC radar's rotation period (4.8 s terminal, about 12 s en route) |
| 1215 to 1400 MHz | L-band long-range air surveillance radars | Pulsed, circular scan, often frequency diverse |
| about 1.26 GHz | L-band SAR satellites (NISAR and others) | Untested idea: a pulsed chirp far wider than our 8 MHz, heard only during a pass |

## Area by area

Each section starts with a verdict for the whole area, then goes through the
examples on its page.

### Bistatic radar: partly fits

[Bistatic Radar](https://www.mathworks.com/help/radar/bistatic-radar.html)
is the closest area to us, because a passive receiver is always one half of
a bistatic pair. The useful idea is **passive radar**: use a broadcast
transmitter as the illuminator and two receive channels, one pointed at the
transmitter (reference) and one at the sky (surveillance). Cross-correlating
them gives a range-Doppler map of aircraft and meteors. The RSPduo's dual
tuner mode, with two channels on one clock, is exactly the hardware this
needs, and 1.5 MHz per channel is enough for an FM broadcast station (about
200 kHz wide, which gives a coarse bistatic range resolution of roughly
1.5 km). TV (6 MHz ATSC) does not fit in dual-tuner mode.

| Example or feature | Verdict | Why |
|---|---|---|
| Non-cooperative bistatic radar I/Q simulation and processing (signals of opportunity) | Partly fits | The processing chain (direct-path cancellation, cross-ambiguity function, range-Doppler map) is what an FM passive radar mode would need. It is a separate experiment, not part of identifying radars. |
| Passive bistatic radar performance assessment (FM illuminator) | Partly fits | A link budget for that experiment: how far away an aircraft can be seen, given the FM station's power and the geometry. |
| Bistatic constant-SNR contours (`bistaticConstantSNR`) | Partly fits | Useful as a planning plot for the same experiment. |
| Validating a passive radar model with real data (ADALM-PHASER) | Doesn't fit | The workflow is useful to read, but it is built around that board. |
| Cooperative bistatic radar I/Q simulation | Doesn't fit | Needs a transmitter we control and synchronize with. |
| Bistatic clutter, parts 1 to 3 | Doesn't fit | Clutter modeling is for radar designers. Clutter only matters to us inside a passive radar experiment, and the cancellation step handles it there. |
| CRLB for bistatic position estimation | Doesn't fit yet | Needs several receivers or bearings. The idea (report the best possible uncertainty) is already how the app reports every measurement. |
| Track targets using asynchronous bistatic radars | Doesn't fit | Needs several receivers and a multi-target tracker. |
| Parallel simulation of target, clutter and interference | Doesn't fit | A simulation speed-up for monostatic radar models. |

### AI for radar: partly fits

[AI for Radar](https://www.mathworks.com/help/radar/ai-for-radar.html)
splits cleanly in two. About a third of the examples classify the
**transmitted waveform**, which is exactly our problem. The rest classify
**targets from their echoes** (drones, birds, people, ships), which needs the
radar's own receiver.

The app's rule still holds: a trained model is evidence next to the measured
externals, never a replacement. The future-features list already has a Core
ML modulation classifier; these examples show what its radar classes and its
training data should look like.

| Example | Verdict | Why |
|---|---|---|
| Radar and communications waveform classification (Wigner-Ville + CNN) | Fits | The same job as the planned Core ML classifier. `sigint-synth` can make the labeled training data, as MATLAB does with its own waveform generators. |
| LPI radar waveform classification (time-frequency CNN) | Partly fits | Telling LFM, Costas, Frank, P1 to P4 and T1 to T4 codes apart is the intrapulse gap in the app today. Measure it with rules first (instantaneous frequency and phase); the CNN comes later. Many LPI radars are wideband and above 2 GHz, so expect only a few in range. |
| Label radar signals with Signal Labeler | Fits | A labeling tool (mark pulses and emitters on the waterfall, save them as SigMF annotations) would turn real recordings into truth sets, the way synthetic scenes already are. |
| CBRS band radar detection in 5G using YOLOX | Partly fits | The idea of finding pulses inside busy comms spectrum as objects in a spectrogram is useful as a second detector. The CBRS band itself (3.55 to 3.7 GHz) is out of range. |
| CBRS band radar parameter estimation using YOLOX | Partly fits | An ML cross-check of PW and PRI. The app already measures these with uncertainties; a model could flag disagreements. |
| From ADC to AI: a radar data deep learning tutorial | Partly fits | The workflow (raw samples, then labels, then training) maps to `sigint-synth` plus the labeling tool. The data is a radar's own echoes. |
| Generate novel radar waveforms using a GAN | Doesn't fit | Designs new waveforms; the app needs to recognize real ones. |
| Drone and bird micro-Doppler dataset; pedestrian and bicyclist classification; hand gestures; health monitoring with CW radar; radar target classification | Doesn't fit | All of these classify targets from the radar's own echoes, usually at 24 GHz and up. |
| Weather radar moment estimation with CNNs | Doesn't fit | Needs the weather radar's own returns; NEXRAD is at 2.7 to 3 GHz anyway. |
| Maritime clutter suppression; SAR target classification; Sentinel-1 ship detection | Doesn't fit | Image processing of a radar's own output. |

### Multifunction radar: partly fits, as things to recognize

[Multifunction Radar](https://www.mathworks.com/help/radar/multifunction-and-cognitive-radar.html)
is about running such a radar: scheduling search and track, managing time
on target, switching PRF and frequency. We can't use any of that as a
simulation, but the **behaviors** are exactly what a receiver sees from a
modern radar, and the app should be able to recognize them.

What the app has today: stagger, jitter, sliding and dwell-switch PRI
detection, and circular, sector and conical scan detection. What it lacks:
pulse-to-pulse **frequency agility** (pulses hop across frequencies, so
grouping by frequency splits one radar into many), a **mode history** over
time (search, then track, then search), and an **electronic scan** class
for phased arrays, whose illumination comes in irregular revisits rather
than a steady rotation (PAVE PAWS-type radars at 420 to 450 MHz are in
range).

| Example | Verdict | Why |
|---|---|---|
| Frequency agility in radar, communications and EW; interference mitigation using frequency agility | Partly fits | As a signature to detect and group. An agile radar often hops over more than our 8 MHz, so we may see only part of its hop set; the report should say so. |
| PRF agility based on target detection; waveform scheduling based on target detection | Partly fits | Shows up as PRI mode changes, which the dwell-switch analysis partly covers. A mode history over a long observation would cover the rest. |
| Search and track scheduling; multibeam radar for adaptive search and track; adaptive tracking with a managed radar; QoS optimization for resource management | Partly fits, as background only | Explains why a phased array's revisits look irregular. Good for designing the electronic scan class and for synthetic test scenes; nothing to port. |
| FMCW radar altimeter simulation | Doesn't fit | Radio altimeters are at 4.2 to 4.4 GHz, out of range. FMCW measurement itself is already in the sweep analyzer. |
| Processing reflections from the Demorad sensor platform | Doesn't fit | Processes a 24 GHz radar's own echoes. |

### Synthetic aperture radar (SAR): doesn't fit

[SAR](https://www.mathworks.com/help/radar/synthetic-aperture-radar-sar.html)
is imaging: a moving platform, its own coherent transmitter and receiver,
and tens to hundreds of MHz of bandwidth. None of image formation,
footprint and resolution, ambiguities, noise-equivalent reflectivity or rain
clutter applies to a receive-only station. That covers all eight examples
(ERS raw data, simulated land scenes, stripmap, spotlight, system
simulation, airborne design, spaceborne performance prediction, and SAR
target classification).

One untested side idea: L-band SAR satellites (NISAR and others, around
1.26 GHz) are pulsed chirp emitters that pass overhead. The app could try to
catch a pass as a pulsed LFM emitter, knowing it sees only an 8 MHz slice of
a much wider chirp. That would use the existing pulse tools plus orbit
prediction, not anything from the SAR toolbox.

### Automotive radar: doesn't fit

[Automotive Radar](https://www.mathworks.com/help/radar/automotive-radar.html)
is at 24 and 77 GHz, uses MIMO arrays and processes its own echoes into
tracks. All sixteen examples (MIMO and 4D imaging, multipath ghosts, track
fusion, adaptive cruise control, micro-Doppler classification, patch
arrays, virtual arrays) need either an array, our own transmitter, or a
band far above 2 GHz.

The waveform ideas carry over in a small way only: FMCW is already measured
by the sweep analyzer, and the MFSK waveform from "Simultaneous range and
speed estimation" is a stepped-frequency pattern that a future synthetic
emitter could add as a test case.

### Three items from outside the Applications page

The Applications page leaves out the receiver-side tools, which live in the
toolbox's signal processing sections and in the Phased Array System Toolbox
([Radar and EW Systems](https://www.mathworks.com/help/phased/radar-and-ew-systems.html)).
Three of them fit better than anything above:

| Feature | Verdict | Why |
|---|---|---|
| Waveform parameter extraction from a received pulse (a radar warning receiver example) | Fits | This is our job: intercept a pulse and extract its parameters. The app already does more of it (PDWs with uncertainties); the example's intrapulse step is the part we lack. |
| Ambiguity function and matched filtering of a waveform | Fits | Once an intercepted pulse's modulation is known, its ambiguity function gives the radar's range resolution and Doppler tolerance: real radar characteristics, measured from outside. |
| Radar equation and detectability | Partly fits | Turned around, it becomes an intercept link budget: given a radar's power and distance, what SNR should reach the station? And given PRI, PW and scan, what does that say about the radar's unambiguous range, range resolution and beamwidth? |

## Summary

| Area | Verdict | Main reason |
|---|---|---|
| Bistatic radar | Partly fits | Passive FM radar on the RSPduo's dual tuner is a real experiment; the rest needs our own transmitter or several receivers |
| AI for radar | Partly fits | Waveform classification and labeling fit; target classification from echoes doesn't |
| Multifunction radar | Partly fits | Agility, mode changes and electronic scan are things to recognize, not simulate |
| SAR | Doesn't fit | Imaging needs our own coherent transmitter, a moving platform and wide bandwidth |
| Automotive radar | Doesn't fit | 24/77 GHz, arrays and own echoes |
| Receiver-side extras (parameter extraction, ambiguity function, link budget) | Fits | The closest match to what the app does |

## Should radar get its own module and menu?

Yes. The radar-specific work is now big enough to deserve a home, and the
pieces that exist are spread across `SIGINTMeasure` (PDWs, PRI analysis and
deinterleaving, scan and sweep analysis), `SIGINTDetect` (the pipeline) and
`SIGINTIdentify` (the OTH and other radar signatures). A radar module should
**use** those, not move or copy them, so that the general pipeline keeps
working for every signal.

Proposal:

* **Package module `SIGINTRadar`**, depending on `SIGINTMeasure`,
  `SIGINTDetect` and `SIGINTIdentify`. It holds what only radar needs:
  derived radar parameters, intrapulse analysis, agility and mode tracking,
  emitter tracks over time, and the intercept link budget. Passive radar, if
  it is ever built, goes in its own module later, because it is an active
  sensing experiment rather than emitter analysis.
* **A top-level Radar menu** that opens a **Radar Analysis** window. A
  separate window earns its own menu: it is a workspace (emitter list, pulse
  table, plots) rather than one more command. The Analysis menu gets one
  entry, **Analyze Selection as Radar**, so a box drawn on the waterfall
  goes straight into the radar window.

### What the Radar Analysis window gathers

* **Emitter list:** each pulsed or swept emitter found, with its measured
  externals and uncertainties, shape class, and identification result.
* **Pulse table:** the PDWs behind the selected emitter, exportable as CSV
  and kept in SigMF.
* **Plots:** TOA against pulse width and against frequency, the delta-TOA
  plot, CDIF and SDIF histograms, pulse amplitude over time (the scan
  pattern), and the PRI sequence (stagger and sliding show up at a glance).
* **Derived radar parameters**, each traced to the measurements it comes
  from: maximum unambiguous range from PRI, duty cycle, range resolution from
  PW or chirp bandwidth, and beamwidth from illumination time and scan
  period.
* Later: intrapulse modulation, mode history, and the link budget.

### Build order

Each step stands on its own and ends with something visible.

1. **Radar workspace on existing data.** The window, the emitter list, the
   pulse table, the plots and the derived parameters. No new signal
   processing: it shows what Phase 2 already measures. Test on the `radar`
   and `oth` synthetic scenes, then on DME or 1030 MHz on the air.
2. **Labeling tool.** Mark pulses and emitters by hand and save them as
   SigMF annotations, so real recordings can be scored like synthetic ones.
   This makes every later step testable on real signals.
3. **Intrapulse analysis.** Instantaneous frequency and phase per pulse;
   LFM against nonlinear FM against phase codes; chip rate and code length
   (Barker, Frank, P1 to P4); ambiguity function of the intercepted pulse.
   `sigint-synth` gains those codes, plus Costas, as emitters with ground
   truth.
4. **Agility and behavior over time.** Group pulse-to-pulse frequency-agile
   pulses into one emitter, keep a mode history (PRI and waveform changes),
   and add an electronic scan class for irregular revisits. New synthetic
   emitters for each behavior.
5. **Intercept link budget.** Expected SNR at the station for a radar of
   given power and distance, using the signal chain and calibration work,
   and the reverse question of what a measured level says about the radar.
6. **Waveform classifier as evidence.** The Core ML classifier from the
   future-features list, with radar classes, trained on synthetic scenes
   and checked against the labeled real recordings from step 2.
7. **Passive FM radar experiment (optional).** Dual-tuner capture,
   direct-path cancellation, cross-ambiguity, range-Doppler map. Last,
   because it needs a second antenna and is a different kind of tool.

Direction finding stays where it is in the future-features list: it needs a
coherent multi-channel receiver and its own calibration first.

## Sources

* MathWorks, Radar Toolbox:
  [Applications](https://www.mathworks.com/help/radar/applications.html),
  [Bistatic Radar](https://www.mathworks.com/help/radar/bistatic-radar.html),
  [AI for Radar](https://www.mathworks.com/help/radar/ai-for-radar.html),
  [Multifunction Radar](https://www.mathworks.com/help/radar/multifunction-and-cognitive-radar.html),
  [Synthetic Aperture Radar](https://www.mathworks.com/help/radar/synthetic-aperture-radar-sar.html),
  [Automotive Radar](https://www.mathworks.com/help/radar/automotive-radar.html)
* MathWorks, Phased Array System Toolbox:
  [Radar and EW Systems](https://www.mathworks.com/help/phased/radar-and-ew-systems.html)
* This repository: [measuring signal externals](phase2-measurement.md),
  [identifying signals](phase4-identification.md),
  [future features](future-features.md), [RSPduo notes](sdrplay-rspduo.md)
