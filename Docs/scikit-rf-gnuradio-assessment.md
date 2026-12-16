# What to take from scikit-rf and GNU Radio

Written 2026-12-16. This is an assessment, not a plan of record: nothing
here is built yet. It compares two large open-source projects with
open-SIGINT-station, sorts their ideas into ones that make sense here and
ones that don't, gives the reason for each, says whether to take the idea
or the code, and ends with a proposed build order.

* **[scikit-rf](https://github.com/scikit-rf/scikit-rf)** (Python, NumPy,
  BSD-3-Clause, release 2.2.0 in late 2026): an RF and microwave
  engineering library built around the `Network` object, a set of
  S-parameters against frequency. It reads and writes Touchstone files,
  cascades and de-embeds networks, calibrates vector network analyzers
  (VNAs), models transmission lines, transforms to the time domain and plots
  Smith charts.
* **[GNU Radio](https://github.com/gnuradio/gnuradio)** (C++ with Python
  bindings, GPL-3.0-or-later, 3.10.12 is the current stable line): the
  standard software-defined radio framework. Signal processing is built as a
  flowgraph of blocks (filters, resamplers, demodulators, synchronizers) run
  by a scheduler, usually drawn in GNU Radio Companion.
  **[GNU Radio 4](https://github.com/gnuradio/gnuradio4)** is a rewrite in
  modern C++ with an MIT-licensed core; it reached release candidate 1 in
  March 2026 and has no 4.0 release date yet.

The short answer: **scikit-rf is the more useful of the two right now**,
because the calibration work (PRs 20, 62, 63, 64 and the NanoVNA test plan)
has reached exactly the point where its ideas start to matter, and its
licence lets us port code. **GNU Radio is a source of DSP concepts for
Phase 4 and later**, to be reimplemented from textbooks, never copied or
linked, and a useful test oracle in the development tools.

## Licences, and what each one allows

open-SIGINT-station is GPL-3.0-or-later **with a linking exception** for
SDR vendor libraries such as the SDRplay API
([LICENSE-EXCEPTION.md](../LICENSE-EXCEPTION.md)). The exception covers only
code its own contributors wrote, which is why third-party GPL code is kept
out of anything that loads the SDRplay API.

| Source | Licence | Port code? | Use it as a dependency? |
|--------|---------|------------|-------------------------|
| scikit-rf | BSD-3-Clause | **Yes.** BSD code may be combined into a GPL program. A Swift translation of a scikit-rf function is still a derived work, so it keeps scikit-rf's copyright notice: list it in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md), keep the BSD licence text beside the ported file, and say "ported from scikit-rf `<module>`" in the file header. BSD is permissive, so the SDR vendor exception still works on that code. | No. The app has no Python runtime and should not grow one. Use it **offline** instead, as below. |
| GNU Radio 3.x | GPL-3.0-or-later | **No.** Same rule as URH and inspectrum: ideas only, reimplemented from papers and textbooks. GPL code from outside would not carry our exception, so it could never sit in the same process as the SDRplay API. | No. Linking it brings the same problem, plus Python, Boost, Qt and a heavy macOS install. |
| GNU Radio 4 core | MIT | Possible, with a notice, like scikit-rf. But blocks ported from GNU Radio 3 into GR4 **stay GPL-3.0**, so each file's licence header has to be checked one by one. | Not now: it is a release candidate, and the project says macOS still needs maintainers. Look again after 4.0 is released. |
| VOLK (GNU Radio's SIMD kernels) | LGPL-3.0-or-later (from VOLK 3.0) | Not needed. | Not needed: Apple's Accelerate already does this job in `CDSPCore`. |

**Running a program is not copying it.** Numbers that scikit-rf or a GNU
Radio flowgraph compute from our inputs are their output, not their code.
The LoRa coding was already checked this way against test vectors from
gr-lora_sdr. Both tools can be used in a development container or in
`Tools/` to make reference results for our own tests, as long as the tools
themselves are never shipped or imported by the app.

## The yardstick

The same yardstick as the earlier reviews
([Radar Toolbox](radar-toolbox-assessment.md),
[URH and inspectrum](urh-inspectrum-assessment.md)):

* **Receive-only.** No transmitter, no replay.
* **Externals first, each with its uncertainty.** Every measured level or
  frequency carries an uncertainty that comes from the receiver's profile
  and the signal chain.
* **The privacy gate** for anything that reads content.
* **Receiver-agnostic, standalone Mac app.** No external runtime the user
  has to install.

For scikit-rf the question is narrower: does the idea make the app's level
and frequency numbers more correct, or its calibration easier for one
person with a NanoVNA-H4, a tinySA and an RSPduo?

## What the app already has

Worth knowing before reading the verdicts, because some of the gaps are
small.

* **Touchstone import** (`SIGINTProfiles/Touchstone.swift`): two-port
  `.s2p` only, S-parameters only, MA/DB/RI formats, version 1.x and the
  common subset of 2.0. It keeps **only the magnitude** of S21 (as gain) and
  S11 (as return loss), in dB. PR 64 adds `.s1p` for the antenna and chain
  input (`PortMatch`, complex Gamma, return loss, SWR, impedance, mismatch
  loss) and keeps S21 phase so it can derive group delay and velocity
  factor.
* **The signal chain** (`SignalChain`, `ChainAnalysis`): each component has
  datasheet figures and, optionally, a measured response. Gains add in dB,
  noise figures go through the Friis formula, and the antenna's mismatch
  loss is added once at the front (PR 64).
* **DSP** (`CDSPCore`, `SIGINTDecode/Resampler.swift`): FFT, windows with
  coherent gain and ENBW, averaged spectrum, the audio demodulators, a
  single-channel shift-filter-decimate channelizer, a windowed-sinc
  resampler, spectrogram, emission detection and pulse extraction.
  `IQBlock` carries sample rate, centre frequency, start index and channel,
  but no timestamp and no per-sample events.

## scikit-rf: what fits

### 1. A complete Touchstone reader: fits, small, do it soon

Our reader stops at a few cases that real files hit:

* **Noise parameters after the S-parameters.** A Touchstone 1.x `.s2p` for
  an amplifier (most LNA datasheet downloads) may continue with a noise
  block: rows of five numbers (frequency, minimum noise figure, the optimum
  source reflection as magnitude and angle, effective noise resistance).
  The block starts where the frequency stops increasing. Our parser reads
  every number into one list and then throws "numbers do not make whole
  two-port points of 9 values", so **these files fail to import today**.
  Reading the block would also give the chain a measured noise figure
  (Fmin, which is the noise figure when the source is matched to Gamma-opt)
  without a separate CSV.
* **More than two ports** (`.s3p`, `.s4p`): splitters, diplexers,
  directional couplers and bias tees. For a chain we would pick the two
  ports in the signal path, and keep the isolation from another port as a
  note.
* **Z and Y parameters, Touchstone 2.0 per-port reference impedances,
  `[Network Data]`, `[Noise Data]`.** scikit-rf 2.2 just added unequal port
  impedances from 1.1 files too.

scikit-rf's `touchstone.py` is a good checklist of the corner cases. Port
its logic where helpful (BSD), but the format itself comes from the IBIS
Touchstone specification, which we already cite.

### 2. Keep full complex S-parameters and cascade them properly: fits

This is the most important idea. Today a filter, a cable and an LNA are
added as dB gains. That is right only if every port is a perfect 50 ohms.
When a mismatched filter feeds a mismatched LNA input, some power bounces
between them, and the true transfer gain differs from the sum of the two
S21s by the **mismatch between the stages**, which can be a dB or more on a
poorly matched part (a broadband LNA outside its band, a filter outside its
passband, a long cable into an SDR input).

scikit-rf's `Network` stores complex S-parameters on a frequency grid and
cascades two-ports with the `**` operator (through T-parameters, or
directly with the "connect" formula from Pozar's *Microwave Engineering*).
The same math gives:

* the chain's true gain, including all inter-stage reflections;
* the chain's **input match**, which is what the antenna actually sees. PR
  64 asks the user to measure that with the NanoVNA; with complex data for
  every part we could compute it, and compare the two as a check;
* the mismatch loss at the antenna, from the antenna's Gamma and the
  computed chain input Gamma, instead of from a separate measurement.

What it takes: a small `Network` type in `SIGINTProfiles` (complex 2x2
S-matrix per frequency, reference impedance), interpolation in real and
imaginary parts (or magnitude and unwrapped phase), `cascade`, `flipped`,
and conversion to the dB views the UI shows today. Components with
datasheet figures only would still be treated as matched, and the
uncertainty model would say so. Port the core of `network.py`'s
`connect` and `cascade` (BSD) or write it from Pozar; either is about a
day's work, plus tests against scikit-rf's own results.

### 3. De-embedding: fits, and helps the NanoVNA test plan directly

De-embedding removes a known network from a measurement. In the
[NanoVNA test plan](https://claude.ai/artifact/SFzLyLkvgKuCyWu6cwo7Lg),
Scott measures the loop **through the coax**, because that is how it
connects to the RSPduo. With the cable's own `.s2p` (test 2), the app can
de-embed the cable and show the loop's match **at its feed point**, and
the reverse: embed the cable into a feed-point measurement to predict
what the receiver will see. scikit-rf does this with
`cable.inv ** measured`. Same code as item 2, one more function.

### 4. Sanity checks on imported files: fits, small

scikit-rf has `is_passive`, `is_reciprocal`, `is_symmetric` and related
checks. On import, a cable, attenuator or filter whose |S21| is above 1, or
whose S21 and S12 differ, almost always means a bad or stale VNA
calibration. Showing an **inline warning** next to the imported component in
the Calibration window is cheap and catches a whole
class of wrong numbers before they reach the level calibration.

### 5. Repeated sweeps give an uncertainty: fits

scikit-rf's `NetworkSet` holds several sweeps of the same device and gives
their mean and standard deviation per frequency. That is exactly the
"measured" uncertainty tier the app wants: import five sweeps of the loop
(or of the loop moved slightly, which the NanoVNA plan's proximity test
already does) and use their spread as the uncertainty of the match, in
place of PR 64's 0.3 dB planning figure. Small, fits the externals-first
rule well.

### 6. Smith chart and impedance views: fits, with the Antenna tab

scikit-rf plots S11 on a Smith chart. The Calibration window's Antenna tab
(PR 64) shows return loss, SWR and impedance as numbers and graphs; a
Smith chart beside them shows at a glance whether the loop is capacitive
or inductive and where it resonates. It is a drawing job (SwiftUI `Canvas`
or Swift Charts with a custom grid), not a code port. Medium effort, best
done once complex data from item 2 is in.

### 7. Coax and transmission-line models: partly fits

scikit-rf's `media` module models coax from its dimensions and materials.
We don't need that. What helps is the shape: cable loss grows as roughly
k1 sqrt(f) + k2 f (conductor plus dielectric loss). Fitting those two
numbers to the datasheet points in the built-in component library (PR 63)
would give smooth loss between and slightly beyond the listed frequencies,
instead of straight-line interpolation. Small; textbook formula, no port.

### 8. Time domain (TDR) and gating: partly fits, later

scikit-rf turns S11 into a time-domain (TDR-like) response and can gate
out a connector reflection. That finds a cable's length or a fault, and
PR 62/64 already estimate length and velocity factor from S21 group delay.
NanoVNA-Saver shows TDR itself. Nice to have after v1; the inverse FFT and
windowing are short to write ourselves.

### 9. Noise parameters and noisy cascades: partly fits, later

scikit-rf's noise support cascades the four noise parameters (Fmin,
Gamma-opt, Rn). An LNA's real noise figure depends on the source match, and
an antenna is rarely 50 ohms, so this is the physically right model. But
it only pays off once item 2 exists and an LNA file with a noise block is
in hand; Friis with a measured NF is good enough for v1.

### scikit-rf: what doesn't fit

* **VNA calibration algorithms** (SOL, SOLT, TRL, TRL variants): the
  NanoVNA calibrates itself, and NanoVNA-Saver handles the rest. The app
  should import calibrated data, not raw VNA measurements.
* **Vector fitting and macromodels:** for building circuit simulator
  models; we only interpolate measured data.
* **Circuit building and network synthesis** (`Circuit`, matching network
  design): this is design, not measurement. A future antenna-matching
  helper might want it; not v1.
* **Instrument control** (`skrf.vi`): the app could one day drive the
  NanoVNA over its USB serial protocol directly, but that is our own
  driver to write, and NanoVNA-Saver covers it today.
* **Running scikit-rf inside the app:** no Python. Its place is the
  offline test oracle below.

### scikit-rf as a test oracle

A short script in `Tools/` (run in the development container, not shipped)
can read the same Touchstone files with scikit-rf, cascade and de-embed
them, and write the results as JSON fixtures. The Swift tests then check
our `Network` math against them, the same pattern used for the LoRa
vectors. This is the cheapest way to be sure items 1 to 3 are right.

## GNU Radio: what fits

GNU Radio's value to us is as a catalogue of proven signal-processing
designs, each described in published literature. None of its code comes
in.

### 1. Stream tags: fits, when decoders go fully streaming

A GNU Radio **tag** is a piece of metadata pinned to one sample: `rx_time`
(the time of that sample), `rx_freq` (the tuned frequency from that sample
on), `rx_rate`, or "burst starts here". Tags travel with the samples
through every block, so a decoder downstream knows exactly which sample a
retune or a gain change happened at.

Our `IQBlock` has a start index and one centre frequency per block, and
retunes are marked on the waterfall separately (PR 59). Adding a small list
of tagged events to `IQBlock` (retune, gain or LNA-state change, time
stamp from the GPSDO when present, overload) would let recordings, the
scanner, the history bar and the decoders agree to the sample. Worth doing
when the decoders become continuous streaming chains (the LoRa demodulator
is still batch), and before time-of-arrival work.

### 2. Polyphase filter bank channelizer: fits, when many channels run at once

`dsp_channelize` pulls out one channel at a time. GNU Radio's
`pfb_channelizer` splits a wide band into many equal channels with one
filter and one FFT, at a fraction of the cost. That is what live decoding of
every Meshtastic frequency slot, every FT8 band segment, or the scanner's
parallel dwell would want. The design comes from fred harris,
*Multirate Signal Processing for Communication Systems*; implement it in
`CDSPCore` with Accelerate. The **arbitrary-rate polyphase resampler** is
the same family and would replace the windowed-sinc interpolator in
`Resampler.swift` where speed matters.

### 3. Synchronization blocks: fits, with the traces and bits work

GNU Radio's Costas loop, FLL band-edge, symbol sync (Gardner, Mueller and
Muller, zero-crossing) and clock recovery blocks are textbook loops. They
are what the inspector's carrier recovery (URH review, Traces item) and
any future PSK or FSK decoder need. Implement from M. Rice, *Digital
Communications: A Discrete-Time Approach*, and harris; use GNU Radio only
to produce reference outputs for tests. This lines up with steps 2 and 5 of
the URH/inspectrum build order.

### 4. Interoperability over the network: partly fits, after v1

GNU Radio flowgraphs can publish IQ over ZeroMQ or TCP. Accepting that as
a source (next to the `rtl_tcp` idea already in
[future features](future-features.md)) would let someone with a GNU Radio
setup, or a receiver only GNU Radio supports, feed this app without any
code being shared. It is an arm's-length connection, so there is no
licence issue. After v1.

### 5. Out-of-tree modules as references: fits, as with gr-lora_sdr

GNU Radio's ecosystem holds many protocol decoders: gr-satellites
(amateur satellite telemetry), gr-adsb, gr-inspector (automatic signal
detection and modulation classification, close to our Phase 4 ideas),
gr-iridium and others. As with gr-lora_sdr, they are useful for **protocol
facts and test vectors**, each GPL, so nothing is copied. gr-inspector in
particular is worth reading before more work on automatic modulation
classification, to compare approaches.

### 6. GNU Radio as a test oracle: fits

A flowgraph run in the development container can produce reference
outputs for our channelizer, resampler, demodulators and any sync loops,
the same way as the scikit-rf oracle. Not shipped.

### GNU Radio: what doesn't fit

* **The flowgraph engine and scheduler.** It solves arbitrary,
  user-wired processing chains. Our chains are fixed by the app (receiver,
  spectrum, detection, measurement, decoders), and Swift concurrency
  already schedules them. Building a general engine would be a large
  detour.
* **GNU Radio Companion** (the visual block diagram editor, sometimes
  called a node editor). The app is an analysis station, not a signal
  processing construction kit.
* **Transmit blocks, modulators for sending, and hardware sinks:** the app
  is receive-only.
* **Its hardware layer** (gr-osmosdr, gr-soapy, gr-uhd). We already have
  our own SDRplay and HackRF drivers kept separate for the licence
  exception. If broad hardware support is ever wanted, SoapySDR itself
  (Boost Software License) is the thing to assess, separately, with each
  device module's licence checked; that is a separate review.
* **Embedding GNU Radio 4.** Its core licence would allow it, but it is not
  released, macOS support is thin, and our own DSP core already covers what
  the app does. Look again after its 4.0 release.

## Where the new code would live

* `SIGINTProfiles`: the full Touchstone reader, `Network` (complex
  S-parameters, cascade, de-embed, passivity checks, sweep statistics),
  the cable loss fit. Ported scikit-rf code gets its own file with the BSD
  notice, and a row in THIRD_PARTY_NOTICES.md.
* `SIGINTUI`: the Smith chart and the import warnings, in the
  Calibration window.
* `CDSPCore`: the polyphase channelizer and resampler, sync loops.
* `SIGINTCore`: tagged events on `IQBlock`.
* `Tools/`: the scikit-rf and GNU Radio oracle scripts, with their
  fixtures committed under the package's test resources.

## Build order and timing

The calibration items fit now, because the NanoVNA tests are about to
produce real `.s1p` and `.s2p` files and PR 64 is open. The GNU Radio
items belong to Phase 4 (decode) and later.

**Next calibration round, after PR 64 merges** (one calibration-area PR,
per the batching rule):

1. **Touchstone reader:** noise block, N-port with port selection, Z/Y
   conversion, 2.0 keywords; passivity and reciprocity warnings on import.
   Test with an LNA datasheet `.s2p` that fails today.
2. **Complex `Network` and true cascade:** store complex S-parameters for
   measured components, cascade with inter-stage mismatch, compute the
   chain input match and compare it with the measured one. scikit-rf
   oracle fixtures in the tests.
3. **De-embed the feedline** from the loop's `.s1p` (feed-point match),
   and embed it the other way. Feeds straight into NanoVNA tests 2 and 3.

**Soon after, as the NanoVNA results come in:**

4. Sweep statistics (`NetworkSet`-style) as the measured match
   uncertainty.
5. Smith chart in the Antenna tab.
6. Cable loss fit (k1 sqrt(f) + k2 f) for the built-in library.

**With Phase 4 traces and bits work** (URH/inspectrum steps 2 and 5):

7. Carrier and symbol synchronization loops, with GNU Radio reference
   outputs as test fixtures.

**When decoding goes multi-channel and streaming** (live Meshtastic
across slots, scanner parallel dwell):

8. Polyphase channelizer and arbitrary resampler in `CDSPCore`.
9. Tagged events on `IQBlock`.

**After v1:**

10. ZeroMQ/TCP IQ source (with `rtl_tcp`).
11. TDR and gating, noisy-network cascade.
12. Look again at GNU Radio 4 once it is released, and at SoapySDR if more
    hardware is wanted.

## Scott's decisions (2026-12-16)

* **Our own math, checked against scikit-rf.** The network math is written
  from Pozar's *Microwave Engineering*; scikit-rf runs only offline, to make
  reference results for the tests. No scikit-rf code is ported, so nothing
  is added to the third-party notices.
* **Items 1 to 3 are built** in PR 66 (full Touchstone reader, complex
  cascade, feedline de-embedding): see
  [signal chain and calibration](signal-chain-and-calibration.md#full-s-parameters-and-the-cascade).
* **The GNU Radio ideas and the later scikit-rf items** are in the work
  plan: [future features](future-features.md#rf-network-math-and-gnu-radio-ideas).

## Sources

* scikit-rf: [repository](https://github.com/scikit-rf/scikit-rf),
  [releases](https://github.com/scikit-rf/scikit-rf/releases) (2.2.0:
  parametric vector fitting, unequal port impedances from Touchstone 1.1,
  group delay on non-uniform grids), [PyPI](https://pypi.org/project/scikit-rf/),
  documentation at scikit-rf.readthedocs.io (Network, NetworkSet, media,
  calibration, time domain, noise). Read 2026-12-16.
* GNU Radio: [repository](https://github.com/gnuradio/gnuradio),
  [latest release](https://github.com/gnuradio/gnuradio/releases/latest)
  (3.10.12.0); [GR4 release candidate 1](https://www.gnuradio.org/news/2026-03-22-gr4-release-candidate-1/);
  [GR4 community stewardship and licensing](https://www.gnuradio.org/news/2026-05-21-gr4-community-stewardship/)
  (MIT core, GR3-ported blocks stay GPLv3). Read 2026-12-16.
* IBIS Open Forum, *Touchstone File Format Specification*, versions 1.1
  and 2.0.
* D. M. Pozar, *Microwave Engineering*, 4th ed. (S-parameters, cascading,
  mismatch, noise parameters).
* f. harris, *Multirate Signal Processing for Communication Systems*
  (polyphase channelizers and resamplers).
* M. Rice, *Digital Communications: A Discrete-Time Approach* (carrier and
  symbol synchronization).
* This repository: [signal chain and calibration](signal-chain-and-calibration.md),
  [component library](component-library.md),
  [URH and inspectrum assessment](urh-inspectrum-assessment.md),
  [Radar Toolbox assessment](radar-toolbox-assessment.md),
  [future features](future-features.md), PR 64 (guided calibration).
