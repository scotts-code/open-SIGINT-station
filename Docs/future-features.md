# Future features

This is the list of features that are planned but not in v1. When one of them
gets built, take it off this list and give it its own doc. To suggest a new
one, open an issue or a pull request that adds a row here.

The first table is in the rough order the requirements set for after v1.

## After v1, in rough order

| Feature | What it adds | Notes |
|---------|--------------|-------|
| Core ML modulation classifier | Suggests a modulation class from the IQ, as one more piece of evidence next to the measured externals | Externals are still measured first. The classifier only adds evidence and never replaces the measurements (see [identifying signals](phase4-identification.md)). It gets radar waveform classes too, trained on `sigint-synth` scenes and checked against recordings labeled with the radar labeling tool: step 6 of the [radar analysis module](#radar-analysis-module). |
| Transmitter fingerprinting | Tells individual transmitters apart by their characteristics (frequency offset, rise time, and so on) | How much it can do depends on the receiver's accuracy profile. |
| HackRF Pro + PortaPack H4M Pro support | A handheld option, 2.4 GHz Zigbee, Bluetooth and Thread spotting, the whole 902–928 MHz band in one capture, and radar coverage up to 6 GHz | This is the next hardware after v1. Cellular, Bluetooth and encrypted payloads stay ID-only under the privacy gate (N-12). The HackRF One items, which come first, are under [HackRF One and 2 to 6 GHz](#hackrf-one-and-2-to-6-ghz). |
| iPad and iPhone interfaces | The same universal app on iPadOS and iOS | iPhones and most iPads reach an SDR over the local network. |
| Direct RTL-SDR on M-series iPad | Drive an RTL-SDR plugged into the iPad, through DriverKit | |
| Direction finding (F-18) | Bearings from a coherent multi-channel receiver such as KrakenSDR, shown on the map and used as angle of arrival when deinterleaving | Nice to have. Needs time and phase calibration across channels first: see [time and phase calibration for direction finding](#time-and-phase-calibration-for-direction-finding). |
| Antenna recommendations (AN-07) | Uses the target signals and the saved antenna profiles to suggest antenna improvements, and explains the expected gain | Examples: a loop to cut local noise at HF, a 1090 MHz collinear for ADS-B, a directional antenna for radar scan analysis. |

## Order across the 2026-12-13 reviews

Two reviews on 2026-12-13, of the
[MATLAB Radar Toolbox](radar-toolbox-assessment.md) and of
[URH and inspectrum](urh-inspectrum-assessment.md), proposed overlapping
work. Their shared pieces are built once, in this order:

1. **Raw IQ import and SigMF annotation display.** In v1. Both the bits
   workspace and the radar labeling tool read annotations.
2. **Inspector traces, then symbol cursors.** In v1. Traces are being built
   with the bits workspace; the radar module's intrapulse step reads the
   same traces.
3. **Bits workspace (`SIGINTFrames`) and PCAP export.** In v1, in progress
   (PCAP export in PR 29, synthetic packet emitters in PR 31).
4. **Radar analysis module.** After v1, below, starting on the same traces
   and annotations.

The v1 items are in the requirements' v1 build plan (Phase 4), so they are
not repeated here.

## Radar analysis module

From the [MATLAB Radar Toolbox review](radar-toolbox-assessment.md).
Planned, not yet scheduled. A new package module `SIGINTRadar` uses
`SIGINTMeasure`, `SIGINTDetect` and `SIGINTIdentify` without moving code out
of them, and a top-level **Radar** menu opens a **Radar Analysis** window.
The Analysis menu gets **Analyze Selection as Radar**. The steps are in
build order; each ends with something visible.

| Step | What it adds | Notes |
|------|--------------|-------|
| 1. Radar workspace on existing data | Emitter list, pulse table (CSV and SigMF), TOA, delta-TOA, CDIF/SDIF, amplitude-over-time and PRI-sequence plots, and derived parameters (unambiguous range, duty cycle, range resolution, beamwidth) traced to the measurements | No new signal processing. Includes **clipping detection**: the pulse extractor flags pulses whose tops sit at full scale, and the scan analyzer leaves them out of the lobe fit. Without it the scan plots mislead on 8-bit data. Test on the `radar` and `oth` scenes, then DME or 1030 MHz on the air. |
| 2. Labeling tool | Mark pulses and emitters by hand and save them as SigMF annotations, so real recordings are scored like synthetic ones | Reuses the v1 annotation display. |
| 3. Intrapulse analysis | Instantaneous frequency and phase per pulse; LFM against nonlinear FM against phase codes; chip rate and code length (Barker, Frank, P1 to P4); ambiguity function of the intercepted pulse | Reuses the v1 inspector traces. `sigint-synth` gains those codes and Costas as emitters with ground truth; today it has only none, LFM and Barker-13. |
| 4. Agility and behavior over time | Groups pulse-to-pulse frequency-agile pulses into one emitter, keeps a mode history (PRI and waveform changes), adds an electronic-scan class for irregular revisits | New synthetic emitters for each behavior. The report must say when a hop set is only partly seen. |
| 5. Intercept link budget | Expected SNR at the station for a radar of given power and distance, and what a measured level says about the radar | Uses the signal chain and level calibration. |
| 6. Waveform classifier as evidence | The Core ML classifier (top table) with radar classes | Evidence next to the externals, never a replacement. |
| 7. Passive FM radar experiment | Dual-tuner capture, direct-path cancellation, cross-ambiguity, range-Doppler map | Optional and last: needs a second antenna and is active sensing rather than emitter analysis, so it gets its own module. |

## HackRF One and 2 to 6 GHz

From the [above 2 GHz](radar-toolbox-assessment.md#above-2-ghz-what-a-hackrf-one-adds)
section of the radar review. The HackRF One, tinySA Ultra+ and Leo Bodnar
LBE-1421 receiver profiles are being added now; everything else here is
planned, not yet scheduled.

| Feature | Status | Notes |
|---------|--------|-------|
| HackRF One, tinySA Ultra+ and LBE-1421 profiles | In progress | 8 bits, 2 to 20 MS/s, the crystal's ppm as a cautious bound until measured, a 10 MHz external reference from the LBE-1421. The tinySA gets a spectrum-only profile. |
| Input-limit warning | Partly built | The HackRF controls always show the -5 dBm limit (orange with the RF amp on). Still planned: warn when measured levels near it, and tell the user to add an attenuator or limiter near strong radars. |
| Clipping detector | Partly built | The HackRF driver reports Overload when more than 0.1% of samples sit at full scale. The per-emitter clipping flag is still part of radar step 1 above. |
| ADC model in the renderer | Planned | `SynthRenderer` option for 8-bit quantization with clipping at full scale, a DC spike, and a clock error in ppm, so 8-bit effects can be tested against truth. Fits best alongside radar step 2. |
| `sband` and `cband` scenes | Planned | At 20 MS/s: ATC-type radar (1 µs pulses, block-staggered PRF, two diversity carriers, 4.8 s scan), NEXRAD-type radar, a marine radar below the pulse-width bound, a clipped main beam, TDWR-type radar, and an FMCW altimeter wider than the capture. Needs synchronous pulses on two carriers, scan level steps by elevation, and a sweep wider than the band. |
| Allocations from 2.7 to 5.925 GHz | Planned | `allocations-us.json` stops at 1.7 GHz today. |
| Microwave signatures | Planned | A `signatures-microwave.json` with ATC surveillance, WSR-88D, TDWR, S-band marine and radio altimeter entries, each with PW, PRF and scan ranges and a cited source. |
| Sweep wider than the capture | Planned | The sweep analyzer reports rate and repetition, and only bounds start and stop. |
| Spectrum-only source type | Planned | For the tinySA: swept spectrum and a zero-span power trace for scan periods. It can't measure radar pulse widths. |
| HackRF One driver | Built, needs a live test | `SIGINTHackRF`, receive only. Watch for dropped samples at 20 MS/s on USB 2.0, and tune off the DC spike. See [the driver notes](sdr-and-analyzer-profiles.md#hackrf-one-driver). |

## Signal inspection and bits

From the [URH and inspectrum review](urh-inspectrum-assessment.md). Steps 1
to 5 of its build order are in v1 (see the order above). These are the rest.

| Feature | Status | Notes |
|---------|--------|-------|
| Flipper Zero `.sub` RAW import | Not built | Import only, into the bits workspace and into pulse timing. No `.sub` export or replay. |
| Field inference | Not built | Preamble, sync, length, sequence and checksum fields inferred across messages. No address tracking. |
| Burst logger | Not built | A per-slot logger of decoded bursts that feeds the carrier log and the [alert rules](unattended-monitoring.md). |
| Whole-recording browser | Not built | A tiled, cached spectrogram of a recording on disk, scrolled like a document. |
| rtl_tcp network source | Not built | A new idea from the review: read an RTL-SDR served over the network. |

## Decoders

| Feature | Status | Notes |
|---------|--------|-------|
| HFDL (HF Data Link) | Taken out of v1 on 2026-12-10 | Will be a separate effort later: study the [dumphfdl](https://github.com/szpajder/dumphfdl) code and the HFDL protocol in detail, then decide how to add HFDL. dumphfdl is GPL-3.0, so its code can't go into any component that loads the SDRplay API ([LICENSE-EXCEPTION.md](../LICENSE-EXCEPTION.md), [CONTRIBUTING.md](../CONTRIBUTING.md)). The two clean options are running dumphfdl as a separate program, or writing our own decoder from the protocol specs. Any third-party code that is used must be listed in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). When it's built, it runs behind the privacy gate like every other decoder ([decoders and the privacy gate](decoders.md)). |
| WSPR drift search | Not built | The WSPR decoder handles only a constant frequency for now. |
| On-air check of FT8 and WSPR against WSJT-X | Not done | Both decoders pass their own tests on synthetic signals, but haven't yet been compared with WSJT-X on real recordings. |
| Streaming LoRa decoding | Not built | The LoRa PHY works in batches for now ([LoRa and Meshtastic](lora-and-meshtastic.md)). |

## Carrier inventory

| Feature | Status | Notes |
|---------|--------|-------|
| Turn-on transient and drift fingerprints | Not built | Rise time, the shape of the turn-on transient, and frequency drift during a transmission (a transmitter warming up), for strong signals only (about 20 dB SNR or more, below that noise hides them). Added to the user fingerprint as extra features ([carrier inventory](carrier-inventory.md)). |
| Phase-noise fingerprints | Not built | A transmitter's phase-noise skirt can tell it apart, but only when the receiver's own phase noise is well below it. Needs the receiver locked to a GPS-disciplined reference; the RSPduo's own TCXO is too noisy for this. |
| Automatic sweep detection | Not built | Sweeps are counted in the carrier log only when measured with Track Sweep. |

## Time and phase calibration for direction finding

Added 2026-12-12. Direction finding compares when, or at what phase, one
signal arrives at two or more receivers or channels. Before any bearing can
be trusted, every channel has to share one time base and its own delay and
phase have to be known.

| Piece | What it needs | Notes |
|---------|--------------|-------|
| Shared timestamps | Every receiver's samples tied to one clock, such as a GPS PPS (pulse per second) edge, to well under a microsecond | NTP is fine for log timestamps (milliseconds), but far too coarse for direction finding: 1 µs of timing error is already 300 m of path difference. |
| Per-channel delay and phase table | The cable, filter and tuner delay and the phase offset of each channel, measured against a common reference signal, stored per frequency and redone when the hardware or tuning changes | The first time and phase calibration step to build. Its values feed the accuracy model so bearings carry an uncertainty. |
| First test: RSPduo dual tuner | Both tuners of one RSPduo share a clock, so the two channels can be calibrated and compared without GPS | A cheap first check of the method before multi-receiver setups or a KrakenSDR. The phase between the tuners may change after a restart or retune, so plan to remeasure the table each time the stream starts until tests show otherwise. |

## Receiver drivers

The [amateur radio profiles](ham-radio-profiles.md) and the [SDR and analyzer profiles](sdr-and-analyzer-profiles.md) describe these radios
already. None of them has a driver yet.

| Feature | Status | Notes |
|---------|--------|-------|
| Icom IC-7610 and IC-7760 USB I/Q | Not built | USB 3 FTDI FT60x bulk reader plus CI-V on the same link. FTDI's D3XX library is binary-only, so check it against the [linking exception](../LICENSE-EXCEPTION.md) or use libusb if the bridge allows it. |
| Icom IC-R8600 USB I/Q | Not built | libusb bulk reader (Windows uses the generic WinUSB class), I/Q enable and rate commands, and 16 or 24-bit unpacking. |
| Sound card I/Q source | Not built | Core Audio stereo capture with I/Q balance correction, plus serial CAT for the center frequency. Covers the Elecraft KX3 RX I/Q jack (with its roll-off correction) and K3/K3S IF output boards such as the LP-PAN. |
| FlexRadio DAX IQ | Not built | SmartSDR discovery, the TCP command API (port 4992), a VITA-49 parser for UDP port 4991, and DAX IQ channels tied to a panadapter. One driver covers the FLEX-6000, FLEX-8000 and Aurora radios. |
| Elecraft K4 Ethernet I/Q | Waiting for documentation | Elecraft's programmer's reference still marks raw I/Q as pending. The protocol is available on request. |
| HackRF One receive driver | Built, needs a live test | `SIGINTHackRF`: libhackrf loaded at run time, receive only. See [HackRF, tinySA and LBE-1421](sdr-and-analyzer-profiles.md#hackrf-one-driver). |
| Power-sweep source (tinySA, hackrf_sweep) | Not built | A source type that delivers sweeps instead of I/Q, shown as a spectrum and waterfall with `SweepAccuracy` limits. tinySA: USB serial `scanraw`. HackRF: firmware sweep mode. |
| tinySA zero-span pulse timing | Not built | Power against time at one frequency (50 µs bursts at 850 kHz RBW) for coarse pulse width and PRI on strong radars. |
| Radio front end plus SDR on its IF or RX OUT | Not built | A profile that combines a transceiver's reference error with the SDR that digitizes its IF output or RX OUT tap (K3/K3S, FTDX5000, Kenwood RX OUT). Until then, use the SDR's own profile. |

## Station tools

| Feature | What it adds | Notes |
|---------|--------------|-------|
| Time-of-day views | Occupancy and noise heatmaps by hour of day (and by day of week), built from the carrier log and the background surveys | Pairs with the [propagation context](propagation-context.md): the same hours can be compared on quiet and disturbed days. |
| RSPduo dual-tuner watch | Two bands watched at once on the RSPduo's two tuners, each with its own waterfall, history and carrier log | Also a first step toward the direction-finding tests (F-18), which need both tuners running together ([SDRplay RSPduo](sdrplay-rspduo.md)). |
| Notes and bookmarks | Notes on frequencies, events and recordings, a bookmark list to return to, and export to CSV or as SigMF annotations | Notes stay in Application Support like the other logs, and the privacy check applies to anything exported into the repository. |
| Cross-checks against PSKReporter and the Reverse Beacon Network | Compares the app's FT8 and WSPR decodes (and CW spots) with what other stations reported at the same time, to validate the decoders on air | Read-only queries; check each service's terms and rate limits first. Complements the on-air check against WSJT-X under Decoders. |
| Audio-only and CAT-scope source type | A source for radios without I/Q (such as the IC-705, FTX-1 and IC-7110): demodulated audio in, plus the radio's own band scope over CAT where it offers one | Measurements from these sources are limited to the audio passband and the scope's resolution, and their uncertainties must say so (externals first). |

## Propagation context

| Feature | Status | Notes |
|---------|--------|-------|
| Propagation values in recordings | Not built | Write Kp, F10.7, the X-ray class and the followed ionosonde's foF2 and MUF into each SigMF recording's metadata, so a recording keeps its context. |
| Path-based MUF | Not built | Estimate the MUF for a path to a chosen region from several ionosondes, instead of one station's MUF(3000). Must not need the user's own position to leave the Mac. |

## Open questions

- An always-on host for the station.
- Whether the handheld runs on its own or works as a remote sensor for the Mac.
