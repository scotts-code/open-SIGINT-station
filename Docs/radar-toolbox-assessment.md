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
* possibly a HackRF One later, which reaches 6 GHz (see
  [above 2 GHz](#above-2-ghz-what-a-hackrf-one-adds));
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
| CBRS band radar detection in 5G using YOLOX | Partly fits | The idea of finding pulses inside busy comms spectrum as objects in a spectrogram is useful as a second detector. The CBRS band itself (3.55 to 3.7 GHz) is out of the RSPduo's range; a HackRF One reaches it. |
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
| FMCW radar altimeter simulation | Doesn't fit with the RSPduo; partly fits with a HackRF | Radio altimeters are at 4.2 to 4.4 GHz, out of the RSPduo's range. FMCW measurement itself is already in the sweep analyzer; see [above 2 GHz](#above-2-ghz-what-a-hackrf-one-adds). |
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

## Above 2 GHz: what a HackRF One adds

Added 2026-12-13, because a HackRF One (1 MHz to 6 GHz) is being considered
as a second front end, along with a tinySA Ultra+ (ZS407) and a Leo Bodnar
LBE-1421 GPS-locked reference. The verdicts above were written for the
RSPduo alone. This section says what changes above 2 GHz. Driver work for
the HackRF itself is not radar work; it sits in the
[future features](future-features.md) list with the HackRF Pro.

### The hardware, as it matters for radar

| Device | What it gives the radar work | Limits that matter |
|---|---|---|
| HackRF One | I/Q from 1 MHz to 6 GHz, 2 to 20 MS/s, so about 15 to 16 MHz usable in one capture | 8-bit samples; no preselection filter, so strong signals elsewhere make spurs; a DC spike at the tuned center (tune off to one side); the stock board has no TCXO (the Pro has one), so treat its clock as tens of ppm until calibrated; 20 MS/s is close to what USB 2.0 can carry, so watch for dropped samples; **maximum input is -5 dBm**, so near a strong radar it needs an attenuator or a limiter to avoid damage. It can transmit; this app never does. |
| tinySA Ultra+ (ZS407) | A swept spectrum analyzer from 100 kHz to 7.3 GHz in Ultra mode, with resolution bandwidths up to 850 kHz and a zero-span mode | Not an I/Q source. Zero span needs bursts of about 50 µs or longer for a correct level at 850 kHz RBW, so it can't measure radar pulse widths (about 1 µs). Good for finding which radar bands are active, and for a slow power-against-time trace that shows a scan period of seconds. It would need its own "spectrum-only" source type in the app. |
| Leo Bodnar LBE-1421 | Two GPS-locked outputs, set separately: output 1 from 1 Hz to 800 MHz (or 1PPS), output 2 from 1 Hz to 1.4 GHz | One unit can feed both receivers at once: 24 MHz into the RSPduo's clock input and 10 MHz into the HackRF's CLKIN (a 3.3 V square wave, which the LBE-1421 provides). This fixes frequency and sample-clock accuracy. It does not line up sample timestamps between the two receivers: that is the separate time and phase calibration item. |

Why the reference matters more at S and C band: a frequency error in ppm
scales with the carrier. 20 ppm at 3 GHz is 60 kHz, more than the width
of many emissions there, and the same 20 ppm stretches every measured PRI
by 20 ns per millisecond. Locked to the LBE-1421, both errors become
negligible next to the measurement noise. The calibration work (the
frequency reference per receiver profile, the WWV ppm check) already
models this; the HackRF needs its own receiver profile that uses it.

### Radars that come into reach between 2 and 6 GHz

US allocations, as for the table above. Whether each one can be heard
depends on where you are, and on line of sight: these bands don't bend over
the horizon the way HF does.

| Band | Radar | What it looks like |
|---|---|---|
| 2.7 to 2.9 GHz | Airport surveillance radars (ASR-9 class) | Pulses of about 1 µs, PRF around 1 kHz in staggered blocks, often two carriers (frequency diversity), circular scan of about 4.8 s. Newer solid-state designs use longer, pulse-compressed pulses. |
| 2.7 to 3.0 GHz | NEXRAD weather radar (WSR-88D) | Short pulse about 1.57 µs and long pulse about 4.5 µs, PRF roughly 320 to 1,300 Hz. Each elevation cut can alternate a long-PRI surveillance scan with a short-PRI Doppler scan, so it looks like dwell switching, with the scan pattern repeating every few minutes. |
| 2.9 to 3.1 GHz | S-band marine radar on ships | Pulse length changes with the range scale, from tens of ns to about 1 µs; antennas turn about 20 to 45 rpm. Only near the coast or large waterways. |
| 3.1 to 3.65 GHz | Military S-band radars, including the shipborne and coastal radars the CBRS band (3.55 to 3.7 GHz) protects | Varied and often agile. Mostly coastal. |
| 4.2 to 4.4 GHz | Radio altimeters on aircraft | FMCW, sweeping more than 100 MHz, so the HackRF sees only a slice. Weak, only under flight paths. |
| 5.25 to 5.925 GHz | C-band weather radars, including TDWR at 5.60 to 5.65 GHz near large airports, and TV-station weather radars | TDWR: pulses of about 1.1 µs, PRF up to about 2 kHz. The band is shared with 5 GHz Wi-Fi (which must avoid radars there), so expect busy spectrum. |
| about 3.2 and 5.4 GHz | S-band (NISAR) and C-band (Sentinel-1) SAR satellites | Untested idea, as with the L-band SAR above: wide pulsed chirps, heard only during a pass, and only a slice of the chirp. |

This changes three earlier verdicts:

* **FMCW radar altimeter simulation** moves from "doesn't fit" to
  **partly fits**: altimeters are now in range, and the sweep analyzer
  needs to report a sweep that is wider than the capture (rate and
  repetition measured, start and stop only bounded).
* **CBRS band radar detection and parameter estimation** keep their
  verdict, but the band itself is now reachable, so the ML second-detector
  idea could be tried on real signals near the coast.
* **Weather radar** still doesn't fit as the toolbox uses it (processing
  the radar's own echoes), but NEXRAD and TDWR become good targets to
  **measure**: well documented, always on, and published parameters to
  score against.

### Still out of reach

Everything above 6 GHz: X-band marine radar (9.3 to 9.5 GHz) and X-band
weather radar, police speed radars (10.5, 24 and 34 GHz), airport surface
radars (Ku band), and the 24 and 77 GHz automotive radars. The automotive
verdict stands. The tinySA Ultra+ might show that an X-band marine radar
is present (its maker says it can observe signals up to 12 GHz), but not
measure it.

### What 20 MS/s and 8 bits mean for the measurements

These are estimates from the app's own uncertainty rules (see
[measuring signal externals](phase2-measurement.md)); they need checking on
synthetic scenes and then on air.

* **Pulse width.** A sample is 50 ns. The 50% points are interpolated, and
  the app already adds a 0.15-sample edge term (about 7.5 ns), so pulses of
  about 0.5 µs and longer (ATC, NEXRAD, TDWR) are measured well. Pulses
  shorter than about 0.2 µs (marine short-pulse modes) are smeared by the
  receive filter: expect a rough value with a large uncertainty, or only a
  bound such as "at most 0.15 µs", which the app already knows how to say.
* **Rise and fall time.** The receive chain's own rise time is a few tens of
  ns at this bandwidth, and radar transmitter edges are often 50 to 200 ns,
  so many rise times will be "not measured" with the reason given. This
  limits fingerprinting individual radars by their edges.
* **TOA and PRI.** With the app's rule, TOA uncertainty is about
  t_rise / (0.8 sqrt(2 SNR)): roughly 10 ns per pulse at 20 dB SNR. Over a
  few hundred pulses the fitted PRI is good to well under a nanosecond, so
  stagger levels and dwell switches are easy to resolve. Without a
  reference, the clock error (tens of ns per millisecond) is the largest
  term, which is why the LBE-1421 matters.
* **Intrapulse modulation.** A chirp up to about 15 MHz is seen whole.
  Wider chirps (altimeters, SAR) are seen as a slice: the slope is still
  measurable, the total sweep is only bounded. Phase codes need about three
  or more samples per chip, so chips of about 0.15 µs and longer (up to
  about 6 Mchip/s) can be read; shorter chips blur.
* **Frequency diversity and agility.** Two ASR carriers a few MHz apart fit
  in one capture; agile radars that hop over tens or hundreds of MHz don't,
  so the report must say "hop set partly seen".
* **8-bit dynamic range.** In theory about 50 dB, in practice less. A
  radar's main beam can be 30 to 40 dB above its sidelobes, so one gain
  setting can't hold both: set the gain for the main beam, and the sidelobes
  drop into the noise (the scan period is still measured, the sidelobe
  levels are not). If the main beam clips at full scale, pulse amplitudes
  and the scan-lobe fit go wrong. **The app doesn't detect clipping yet**:
  the pulse extractor should flag pulses whose tops sit at full scale, and
  the scan analyzer should leave them out of the lobe fit.

### Synthetic scenes and identification data these bands need

Update: the receiver model and the scenes now exist; see
[radar test scenes](radar-test-scenes.md) for what was built, the sources,
and the gaps the first scoring run found. The allocation table and the
signature file below are still to do.

* **Receiver realism in the renderer.** `SynthRenderer` has no ADC model
  today. It needs an option for 8-bit quantization with clipping at full
  scale, a DC spike, and a clock error in ppm, so the 8-bit effects above
  can be tested against truth.
* **New presets in `sigint-synth`**, at 20 MS/s:
  * `sband`: an ATC-type radar (1 µs pulses, block-staggered PRF, two
    diversity carriers, 4.8 s circular scan); a NEXRAD-type radar (short and
    long pulses, alternating surveillance and Doppler PRFs per cut, scan
    level stepping with elevation); a marine radar whose short pulse is
    below the bound, to test the "at most" path; and a version with the main
    beam clipped.
  * `cband`: a TDWR-type radar, and an FMCW altimeter whose sweep is wider
    than the capture.
  * New emitter features for these: synchronous pulses on two carriers,
    scan level steps by elevation cut, and a sweep wider than the band.
* **Allocation table.** `allocations-us.json` stops at 1.7 GHz. It needs the
  radar and radionavigation bands from 2.7 to 5.925 GHz listed above.
* **Signatures.** A new library file next to `signatures-hf.json` (for
  example `signatures-microwave.json`) with ATC surveillance, WSR-88D,
  TDWR, S-band marine and radio altimeter entries, each with PW, PRF and
  scan ranges and a cited source, as the HF file does.
* **Receiver profiles.** A HackRF One profile (8 bits, 2 to 20 MS/s, the
  crystal's ppm as a cautious bound until measured, a 10 MHz external
  reference, the -5 dBm input limit as a warning), and a spectrum-only
  profile for the tinySA.

### Effect on the build order

The order stays the same. Step 1 gains better test targets (NEXRAD and an
airport radar are on all the time and well documented), and clipping
detection belongs in step 1 because without it the scan plots mislead on
8-bit data. The renderer's ADC model and the `sband` and `cband` presets
fit best alongside step 2, so real HackRF recordings and synthetic truth
arrive together.

## Summary

| Area | Verdict | Main reason |
|---|---|---|
| Bistatic radar | Partly fits | Passive FM radar on the RSPduo's dual tuner is a real experiment; the rest needs our own transmitter or several receivers |
| AI for radar | Partly fits | Waveform classification and labeling fit; target classification from echoes doesn't |
| Multifunction radar | Partly fits | Agility, mode changes and electronic scan are things to recognize, not simulate |
| SAR | Doesn't fit | Imaging needs our own coherent transmitter, a moving platform and wide bandwidth |
| Automotive radar | Doesn't fit | 24/77 GHz, arrays and own echoes |
| With a HackRF One (2 to 6 GHz) | More targets, same verdicts | S-band ATC, NEXRAD and marine, C-band TDWR and altimeters come into range; X band and up stay out; 8-bit clipping needs handling |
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
* Hardware: [HackRF One documentation](https://hackrf.readthedocs.io/)
  and its [external clock interface](https://hackrf.readthedocs.io/en/latest/external_clock_interface.html);
  [tinySA Ultra+ ZS407](https://www.elektor.com/products/tinysa-ultra-zs407-spectrum-analyzer) (retailer page);
  [Leo Bodnar LBE-1421](https://www.hamradio.co.uk/accessories/all-accessories/leo-lbe-1421) (retailer page)
* This repository: [measuring signal externals](phase2-measurement.md),
  [identifying signals](phase4-identification.md),
  [future features](future-features.md), [RSPduo notes](sdrplay-rspduo.md)
