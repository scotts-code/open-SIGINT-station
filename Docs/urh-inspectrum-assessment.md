# What to take from URH and inspectrum

Written 2026-12-13. This is an assessment, not a plan of record: nothing
here is built yet. It compares two well-known open-source signal analysis
tools with open-SIGINT-station, sorts their features into ones that make
sense here and ones that don't, gives the reason for each, and ends with a
proposed build order.

* **URH**, the [Universal Radio Hacker](https://github.com/jopohl/urh)
  (Python, Qt and Cython, GPL-3.0, last commit December 2025): a suite for
  investigating wireless protocols, from IQ to bits to protocol fields, and
  back out through an SDR.
* **[inspectrum](https://github.com/miek/inspectrum)** (C++, Qt, FFTW and
  liquid-dsp, GPL-3.0-or-later, last commit December 2025): a viewer for
  captured IQ files, built around a zoomable spectrogram, derived plots and
  measuring cursors.

Both are GPL-3.0, and this app is GPL-3.0-or-later **with a linking
exception** for the SDRplay API ([LICENSE-EXCEPTION.md](../LICENSE-EXCEPTION.md)).
Third-party GPL code does not carry that exception, so nothing from either
project is copied: everything recommended below is an idea to reimplement
from first principles or from published papers and specifications. Their
source was read only to understand what each feature does.

## The yardstick

The same yardstick as the [Radar Toolbox assessment](radar-toolbox-assessment.md):

* **Receive-only.** No transmitter, no replay, no fuzzing.
* **Externals first.** Measure the parameters (frequency, bandwidth, symbol
  rate, pulse timing and so on), each with its uncertainty, before matching
  anything against a library ([identifying signals](phase4-identification.md)).
* **The privacy gate (N-12).** Anything that reads content runs through
  `DecoderRegistry` and its `PrivacyPolicy` ([decoders](decoders.md)).
  Detection and measurement are always allowed; content is not.
* **Receiver-agnostic, with accuracy from the receiver's profile.**

A feature fits when it helps measure or understand a signal we can hear. It
does not fit when it needs a transmitter, attacks a device, or reads content
the privacy gate is there to keep out.

## The three tools side by side

The short version: inspectrum is a microscope for one recording, URH is a
workbench for turning short digital bursts into bits and protocol fields,
and open-SIGINT-station is a station that watches the spectrum over time,
measures what it sees with uncertainties, and names it only afterwards.

| | URH | inspectrum | open-SIGINT-station |
|---|---|---|---|
| Purpose | Reverse-engineer and attack digital wireless protocols (mostly sub-GHz ISM) | Look closely at one IQ recording | Watch, measure, inventory and identify signals, HF first |
| Live receive | Yes, many SDRs (including SDRplay and FUNcube) | No, files only | Yes, RSPduo; simulated receiver; ham radio I/Q profiles |
| Transmit, replay, fuzzing | Yes (Generator, Fuzzing, Simulator tabs) | No | No, by design |
| File formats | URH's own `.complex*` types, WAV, Flipper `.sub`, `.coco`, archives | SigMF plus 11 raw types picked by extension (`.cu8`, `.cs8`, `.cs16`, `.cf32`, ...) | SigMF only |
| Large files | Loads the signal into memory | Memory-maps, 100 GB and more | Streams SigMF through the waterfall |
| Spectrogram | A view of one signal, with min/max and FFT size | The whole interface: zoom, pan, FFT size, power range | Metal waterfall with history, plus inspector windows |
| Derived plots | Demodulated view (amplitude, frequency or phase) with noise and center lines | Amplitude, frequency, phase, IQ and threshold plots of a tuned channel | Envelope, modulation spectrum and background statistics in the inspector |
| Symbol timing | Automatic samples-per-symbol estimate | Cursors spanning N symbols, rate and period readout | Automatic symbol rate in `ModulationClassifier`, with uncertainty |
| Modulation detection | ASK, FSK, PSK from the burst | None | Class, order and symbol rate; carrier inventory per carrier |
| Measurements with uncertainty | No | No (cursor readouts only) | Yes, every parameter has a k=1 uncertainty or a reason it wasn't measured |
| Pulse and radar analysis | No | No | PDWs, PRI analysis and deinterleaving, scan, sweep |
| Bits and protocol fields | Bit/hex/ASCII views, alignment, diffing, line decodings, checksums, automatic field inference | Symbol values to clipboard or stdout | Only inside specific decoders (FT8, WSPR, LoRa, Meshtastic) |
| Identification library | No | No | Signature library and allocation table |
| Long-term monitoring | A headless sniffer through the CLI | No | Carrier inventory and memory, logs, background surveys, scanning (PR 22), scheduled monitoring (PR 23) |
| Calibration and accuracy | Frequency correction setting | No | Receiver profiles, signal chain, frequency reference, level calibration |
| SigMF annotations | No | Shown as boxes, with comment tooltips | Written and parsed, not yet shown |
| Content safeguards | None (it is an attack tool) | None needed (viewer) | Privacy gate enforced in code |

So open-SIGINT-station is already ahead on everything that happens over
time and on measurement rigor. Both tools are ahead on **looking inside one
burst**: seeing its instantaneous frequency and phase, measuring its symbols
by hand, and turning it into bits. That is where the recommendations below
cluster.

## inspectrum: what fits

### 1. Derived traces of a tuned channel: fits

inspectrum lets you drag a channel filter over the spectrogram and then add
plots of that channel's amplitude, instantaneous frequency, phase and raw I
and Q, all time-aligned under the spectrogram. Our inspector already cuts a
region to a channel (`Channel`, `ExtractedRegion`) but plots only the
envelope and the modulation spectrum.

**Why it fits:** an FSK burst, a chirp or a PSK phase flip is obvious in a
frequency or phase trace and invisible in an envelope. These are the raw
views that the externals are measured from, so showing them makes every
automatic measurement checkable by eye. It is also the base that the radar
plan's intrapulse step needs (instantaneous frequency and phase per pulse,
[Radar Toolbox assessment](radar-toolbox-assessment.md), build step 3), so
build it once in the inspector and let the radar window reuse it. PSK
phase traces need carrier recovery first (a Costas-type loop or a measured
frequency offset removed), otherwise the phase just rotates.

**Shape here:** a **Traces** tab in the inspector, next to Signal and
Background: amplitude, frequency, phase (after offset removal) and an IQ
constellation, sharing the region's time axis.

### 2. Symbol cursors: fits

inspectrum's cursors are a pair of edges you stretch over a run of symbols,
split into N cells. It reads out the period, the rate, the symbol period and
the symbol rate as you drag.

**Why it fits:** it is a hand measurement of an external, which is exactly
what the design principle asks for, and it gives an independent check on the
automatic symbol rate. In this app the readout should carry an uncertainty
(the edge placement resolution, one sample or one screen pixel whichever is
coarser, divided by N), and show the automatic estimate next to it so a
disagreement stands out. The same cursor grid measures a PRI on a pulse
train or a sweep period by hand. Our markers today give only Δt between A
and B.

### 3. Threshold and symbol extraction: fits, through the privacy gate

inspectrum turns a frequency or amplitude trace into a 0/1 threshold plot
and, with the cursors placed, samples each symbol at its center and copies
the values out.

**Why it fits:** it is the smallest possible step from measurement to bits,
and it shows the slicing decision visibly. It reads content, so in this app
it is a `SignalDecoder` run through `DecoderRegistry` like every other
decoder: refused on blocked bands and blocked mode tags. It becomes the
first stage of the bits workspace (URH item 2 below).

### 4. Showing SigMF annotations: fits

inspectrum draws a recording's annotations as labeled boxes on the
spectrogram, with comments as tooltips. We write annotations
(`SigMFWriter`, the synthetic generator's ground truth) and parse them
(`SigMFMetadata.annotations`), but the waterfall never shows them.

**Why it fits:** it is small, and it makes the synthetic scenes
self-explaining: open a `sigint-synth` recording and the ground truth is
drawn over the signals. It is also half of the labeling tool the radar plan
proposes (build step 2), so do display first and editing with that step.

### 5. Raw IQ files by extension: fits

inspectrum opens SigMF and 11 raw sample types chosen by file extension
(`.cu8` from rtl_sdr, `.cs8` from HackRF, `.cs16`, `.cf32`/`.cfile` from GNU
Radio, real `.f32`, `.s16` and so on). We open SigMF only.

**Why it fits:** most captures shared online (signal identification sites,
other people's recordings, HackRF and RTL-SDR captures once that hardware
arrives) are raw files. `SampleConverter` already converts every SigMF
datatype, so the work is a small dialog asking for the sample rate and
center frequency, then writing a `.sigmf-meta` next to the file so the next
open needs no questions. WAV IQ (stereo I and Q, as SDRuno and SDR# save)
belongs in the same step. Our privacy rules apply to the new metadata like
any other recording: it stays out of the repository.

### 6. A whole-recording browser: fits, later

inspectrum memory-maps the file and lets you scroll through a whole
recording like a document, at any zoom and FFT size, without playing it.
Our recordings play through the live waterfall in real time.

**Why it fits:** for a long capture (an hour of an OTH radar, a night of a
band) it is much faster to scroll than to play. It is a bigger piece of
work than the others (a tiled, cached spectrogram of a file on disk), so it
comes after the inspector items. `SigMFSampleReader` reads by offset already,
so it can be built on top of it.

### inspectrum: what doesn't need adding

* **Its spectrogram controls** (FFT size, zoom, power range): our waterfall
  and inspector already have them.
* **Exporting a selected time range:** the inspector already saves a region
  as SigMF. Exporting a trace (frequency or phase over time) as CSV is a
  one-line addition to item 1.

## URH: what fits

### 1. Automatic demodulation parameters: partly fits, as a second estimator

URH estimates, from a burst, the noise level, the modulation (ASK, FSK or
PSK), the decision threshold, the samples per symbol and a timing tolerance.
Its samples-per-symbol method measures the lengths of the plateaus in the
demodulated signal and takes a tolerant greatest common divisor of them
(described in the URH authors' paper,
[ACM DTRAP 2019](https://dl.acm.org/doi/10.1145/3375894.3375896)).

**Why only partly:** `ModulationClassifier` already gives the class, the
order and the symbol rate, with an uncertainty, for every carrier in the
inventory. The plateau method is a useful **independent** estimate for short
bursts, where a spectral line for the symbol rate is weak and run lengths
are all you have. Add it as a second estimator that reports a
`MeasuredValue`, and flag disagreements, rather than adopting URH's whole
pipeline. Its fixed set of four modulation classes is narrower than ours.

### 2. A bits workspace: fits, through the privacy gate

URH's Interpretation and Analysis tabs show a burst's demodulated signal
with its noise and threshold lines, split it into messages at pauses, and
show the messages as bits, hex or ASCII in a table where they can be aligned
on a pattern and differences between messages are highlighted. Pause
lengths between messages are listed too.

**Why it fits:** most unknown digital bursts on the ISM bands (weather
stations, meters, sensors) have a frame structure that can be measured
without reading the payload's meaning: preamble length, sync word, frame
length, number of repeats and the gap between them. Those are externals of
the data link, and they fit the externals-first principle as well as PW and
PRI do. They also feed the carrier inventory's users: two transmitters on
one channel with different sync words or frame lengths are two users.

**Limits here:** this reads content, so it runs only through
`DecoderRegistry` and is refused on blocked bands and modes. Bits are shown
and kept in the local logs; any identifier inside them (an address, a
serial) is treated like a Meshtastic node ID: never written into the
repository, and caught by `Tools/privacy_check.py` if it is.

### 3. Line decodings: fits

URH chains decoding primitives: NRZ, NRZ-I (differential), Manchester I
and II, invert, edge, substitution tables, redundancy removal, LSB-first,
data whitening with a configurable LFSR, cut at a pattern, and Morse. A live
preview shows the result while you build the chain.

**Why it fits:** these are textbook line codes, so they can be written from
first principles without looking at URH's code, and without them the bits
of most sensor bursts look like noise. They belong in the bits workspace as
a small chain the user builds, saved by name.

### 4. Checksums: fits

URH checks a labeled checksum field against a generic CRC (polynomial,
start value, final XOR, data ranges, with presets) and colors each message
green or red. Its checksum engine can also search for a CRC that fits.

**Why it fits:** a CRC that matches on every message is strong evidence
that the demodulation, the slicing and the line decoding are all right. It
plays the same role as the CRC that our FT8 and LoRa decoders already
check. The CRC parameters are published facts (for example in the reveng
CRC catalogue), not code.

### 5. Automatic field inference: partly fits

URH's automatic reverse engineering ([WOOT 2019](https://www.usenix.org/conference/woot19/presentation/pohl))
finds the preamble, the sync word, length fields, addresses, sequence
numbers and checksums across a set of messages.

**Why only partly:** preamble, sync, length, sequence number and checksum
are structure, and fit for the same reason as the bits workspace. Address
inference and URH's participants (which device talks to which) map
individual devices and the people around them, so it should stay a manual,
local-only label at most, never automatic tracking. This comes late, after
the manual workspace has been used on real signals.

### 6. Flipper Zero `.sub` RAW import: fits

URH reads Flipper Zero Sub-GHz RAW files (a list of on and off durations
with the frequency and preset). Scott owns a Flipper Zero, and
`SIGINTFlipper` already imports Marauder Wi-Fi captures.

**Why it fits:** a `.sub` RAW file is a pulse-timing record from a second
receiver. It can go straight into the bits workspace, or into
`PulseDescriptor`s for timing analysis, with an uncertainty set by the
Flipper's timing resolution. Import only: writing `.sub` files exists to
replay signals (see below).

### 7. A headless burst sniffer: partly fits, with monitoring

URH's sniffer demodulates a channel continuously and writes each message to
a file, and its command line runs it unattended (for example on a Raspberry
Pi).

**Why only partly:** the unattended part already exists in a better form:
scheduled monitoring with alert rules (PR 23) and the carrier log. What is
missing is a per-channel **burst logger** that runs the bits workspace's
saved settings on every burst from one carrier slot and logs frame
structure (and, where allowed, bits). It plugs into PR 23's alert rules
("a new sync word on 433.92 MHz") once the workspace exists.

### 8. PCAP export of messages: partly fits, low priority

URH writes messages as PCAP or PCAPNG so Wireshark can open them.

**Why only partly:** handy for someone who already has a Wireshark dissector
for a protocol, but most of the bits here won't have one. A CSV export of
the bits table covers the common case. `SIGINTFlipper` already reads PCAP,
so writing it later is cheap if asked for.

### 9. URH's other device backends: doesn't need adding from URH

URH drives AirSpy, BladeRF, FUNcube, HackRF, LimeSDR, PlutoSDR, RTL-SDR,
rtl_tcp, SDRplay, sound cards and USRPs. Our receiver drivers are already
planned one by one in [future features](future-features.md) (HackRF,
RTL-SDR on iPad, sound card I/Q), written against each vendor's own library
and the linking exception. URH's driver wrappers are Cython around the same
libraries and add nothing we could reuse. One new idea worth a row in future
features: an **rtl_tcp network source**, which lets any RTL-SDR on the
local network feed the app.

## URH: what doesn't fit

| Feature | Why not |
|---|---|
| **Generator** (modulate bits and send them) | Receive-only station. The one useful idea, modulating labeled bits into IQ, already has a home: `sigint-synth` should gain OOK, ASK, FSK and PSK packet emitters with ground truth, so the bits workspace can be scored like Phase 2 (see the build order). Those write files, never a transmitter. |
| **Fuzzing** | Sends malformed packets to a device to break it. An attack, and needs a transmitter. |
| **Simulator** (stateful protocol attacks: rules, counters, live label values, external programs) | Built to impersonate one side of a conversation. Needs a transmitter and has no measurement value. |
| **Replay and `.sub` export, the RfCat plugin, the send dialog** | Replaying someone's remote or key fob is transmitting, and against devices you don't own it can be illegal. |
| **Signal editing** (InsertSine plugin, cut and paste of samples) | Recordings here are evidence with metadata about how they were made; editing samples breaks that. Synthetic signals come from `sigint-synth` instead. |
| **External programs as decoders** | URH passes bits to any program and reads its output. A program outside the app would bypass the privacy gate, which is enforced in code. A decoder must be a `SignalDecoder` inside the registry. |
| **The Network SDR Interface plugin** (raw IQ or bits over TCP to other apps) | Not needed now. If a GNU Radio hand-off is ever wanted, an IQ output socket is simple, but sending decoded bits out has the same problem as external decoders. |
| **URH's live spectrum analyzer** | Our waterfall, history and inventory already go much further. |
| **Breaking rolling codes or encrypted payloads** | Not a URH feature as such, but where its users take it. Out of scope: encrypted payloads stay ID-only, as for Meshtastic DMs. |

## How this fits with the open PRs

* **PR 26 (radar toolbox, proposed `SIGINTRadar`):** the inspector traces
  (inspectrum 1) are the base its intrapulse step needs, and annotation
  display (inspectrum 4) is half of its labeling tool. Build them in the
  inspector and SIGINTCore so the radar window reuses them; don't build them
  twice. Nothing here belongs in `SIGINTRadar` itself.
* **PR 22 (scanning) and PR 23 (monitoring):** the burst logger (URH 7) is
  the only overlap, and it waits for the bits workspace.
* **Carrier inventory:** frame-structure externals (sync word, frame length)
  become extra fingerprint features for telling users apart in a channel.

### Where the new code would live

* Inspector additions (traces, cursors, annotations) in `SIGINTUI`, with the
  math (instantaneous frequency and phase, carrier recovery) in
  `SIGINTDetect` beside `Channel`.
* Raw file import in `SIGINTSources` beside `FileSource`.
* A new module **`SIGINTFrames`** for the bits workspace: slicer, burst
  segmentation, line-code chain, CRC check and search, frame-structure
  measurements, and later field inference. It depends on `SIGINTDetect`,
  `SIGINTMeasure` and `SIGINTDecode` (for the registry), and opens from
  the Analysis menu as **Open Selection as Bits**, in its own window.
* `.sub` import in `SIGINTFlipper`.

## Build order

Each step stands on its own and ends with something visible.

1. **Raw IQ import and annotation display.** Open `.cu8`, `.cs8`, `.cs16`,
   `.cf32` and WAV IQ, ask once for rate and frequency and write a sidecar;
   draw SigMF annotations on the waterfall. Test: open a `sigint-synth`
   scene and see its ground truth boxes.
2. **Inspector traces.** Amplitude, instantaneous frequency, phase (with
   offset removal or carrier recovery) and constellation for a region, plus
   CSV export of a trace. Test on the synthetic FSK, chirp and PSK emitters.
3. **Symbol cursors.** N-cell cursor grid with rate, period and
   uncertainty, next to the automatic estimate. Test: cursors and the
   automatic symbol rate agree within their uncertainties on synthetic
   scenes, and inspectrum's readout on the same SigMF file agrees too (use
   inspectrum as an outside reference, not as code).
4. **Synthetic packet emitters.** OOK, ASK, 2-FSK, GFSK and BPSK packets with
   preamble, sync word, Manchester or NRZ, CRC and repeats, with ground truth
   down to the bits, in `sigint-synth`. This is what steps 5 and 6 are
   scored against.
5. **Bits workspace (`SIGINTFrames`).** Slicer with the automatic parameters
   (including the plateau estimator) and user overrides recorded as
   user-set, segmentation into messages, bit/hex views, alignment, diff
   highlighting, the line-code chain, CRC check and search, and the
   frame-structure measurements. Runs through `DecoderRegistry`. Scored like
   Phase 2: bits and frame parameters recovered from the synthetic scenes.
6. **Flipper `.sub` RAW import** into the workspace and into pulse timing.
7. **Field inference and the burst logger.** Preamble, sync, length,
   sequence and checksum inference across messages; a per-slot burst logger
   that feeds the carrier log and PR 23's alert rules.
8. **Whole-recording browser.** Tiled, cached spectrogram of a file on disk,
   scrolled like a document.

## Open questions for Scott

* **Which ISM signals should show bits?** The privacy gate blocks
  pagers, cordless phones and cellular today, but not 315 and 433.92 MHz,
  where weather stations share the band with car key fobs and garage
  remotes, or tire pressure sensors, whose IDs can follow a car. Options:
  show frame structure only (no bits) for those, or allow bits but never
  keep identifiers past the session. The recommendation is to start with
  structure only on those bands and widen it per signal type later.
* **Is the bits workspace wanted at all for v1,** or after the radar work?
  Steps 1 to 3 help both, so they come first either way.

## Sources

* URH: [repository and README](https://github.com/jopohl/urh),
  [wiki](https://github.com/jopohl/urh/wiki) (Decodings, Checksums,
  Spectrogram, Simulator, Command-Line Interface, Supported signal file
  formats), source under `src/urh` (`ainterpretation`, `awre`,
  `signalprocessing`, `plugins`), read 2026-12-13 at the December 2025
  commit.
* J. Pohl and A. Noack, "Universal Radio Hacker: A Suite for Analyzing and
  Attacking Stateful Wireless Protocols", USENIX WOOT 2018;
  "Automatic Wireless Protocol Reverse Engineering", USENIX WOOT 2019;
  automatic modulation parameter detection, ACM Digital Threats: Research
  and Practice, [doi 10.1145/3375894.3375896](https://dl.acm.org/doi/10.1145/3375894.3375896).
* inspectrum: [repository and README](https://github.com/miek/inspectrum),
  source under `src` (`plotview`, `cursors`, `threshold`, `inputsource`,
  `plots`), read 2026-12-13 at the December 2025 commit.
* This repository: [future features](future-features.md),
  [decoders and the privacy gate](decoders.md),
  [identifying signals](phase4-identification.md),
  [carrier inventory](carrier-inventory.md),
  [measuring signal externals](phase2-measurement.md); the Radar Toolbox
  assessment in PR 26.
