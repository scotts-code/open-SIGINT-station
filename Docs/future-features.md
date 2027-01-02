# Future features

This is the list of features that are planned but not in v1. What v1 is, and
what is left before it, is in the [version 1 plan](version-1-plan.md). When one of them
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
Steps 1 to 3 are built (see [radar analysis](radar-analysis.md)): the
package module `SIGINTRadar`, the top-level **Radar** menu, the **Radar
Analysis** window with its Intrapulse and Labels tabs, and **Analyze
Selection as Radar** in the Analysis menu. The other steps are planned, in
build order; each ends with something visible.

| Step | What it adds | Notes |
|------|--------------|-------|
| 1. Radar workspace on existing data | **Built.** Emitter list, pulse table, plots and derived parameters: see [radar analysis](radar-analysis.md) | Still to do: an on-air check on DME or 1030 MHz, and the pulse table in SigMF annotations (today it saves as CSV and JSON, in the [signal characteristics format](signal-characteristics-format.md)). Clipping detection is built: clipped pulses are left out of the amplitude, and the scan keeps them for the period but withholds the beam width. |
| 2. Labeling tool | **Built.** Mark pulses and emitters by hand and save them as SigMF annotations, so real recordings are scored like synthetic ones: see [labeling](radar-analysis.md#labeling) | Still to do: add labels to an open recording in place (today they go into a new clip). |
| 3. Intrapulse analysis | **Built.** Instantaneous frequency and phase per pulse; unmodulated, LFM, Barker, Frank, P1 to P4 and Costas or stepped hopping, with chip count and length: see [intrapulse analysis](radar-analysis.md#intrapulse-analysis). `sigint-synth` has those codes and Costas with ground truth. | Still to do: nonlinear FM, and the ambiguity function of the intercepted pulse. |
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
| Clipping detector | Built | The HackRF driver reports Overload when more than 0.1% of samples sit at full scale. Radar step 1 marks each clipped pulse ([radar analysis](radar-analysis.md#clipping)), on any receiver's raw samples. |
| ADC model in the renderer | Done, except clock error | `SynthScene.receiver`: ADC bits with clipping at full scale, analog passband, DC offset; `ReceiverModel.hackRFOne`. A clock error in ppm is still to do. See [radar test scenes](radar-test-scenes.md). |
| `sband` and `cband` scenes | Done | `sband`, `sband-clipped`, `cband` and `altimeter` presets at 20 MS/s from published parameters, with volume scans (elevation cuts), a sweep wider than the band and scoring tests. See [radar test scenes](radar-test-scenes.md) for sources and the gaps they found. |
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
| HFDL (HF Data Link) | Taken out of v1 on 2026-12-10 | Will be a separate effort later: study the [dumphfdl](https://github.com/szpajder/dumphfdl) code and the HFDL protocol in detail, then decide how to add HFDL. dumphfdl is GPL-3.0, so its code can't be built in ([CONTRIBUTING.md](../CONTRIBUTING.md)). The two clean options are running dumphfdl as a separate program, or writing our own decoder from the protocol specs. Any third-party code that is used must be listed in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). When it's built, it runs behind the privacy gate like every other decoder ([decoders and the privacy gate](decoders.md)). |
| WSPR drift search | Not built | The WSPR decoder handles only a constant frequency for now. |
| On-air check of FT8 and WSPR against WSJT-X | Not done | Both decoders pass their own tests on synthetic signals, but haven't yet been compared with WSJT-X on real recordings. |
| Streaming LoRa decoding | Not built | The LoRa PHY works in batches for now ([LoRa and Meshtastic](lora-and-meshtastic.md)). |

## Carrier inventory

| Feature | Status | Notes |
|---------|--------|-------|
| Turn-on transient and drift fingerprints | Not built | Rise time, the shape of the turn-on transient, and frequency drift during a transmission (a transmitter warming up), for strong signals only (about 20 dB SNR or more, below that noise hides them). Added to the user fingerprint as extra features ([carrier inventory](carrier-inventory.md)). |
| Phase-noise fingerprints | Not built | A transmitter's phase-noise skirt can tell it apart, but only when the receiver's own phase noise is well below it. Needs the receiver locked to a GPS-disciplined reference; the RSPduo's own TCXO is too noisy for this. |
| Automatic sweep detection | Partly built | The [chirp finder](chirp-finder.md) finds slow sweeps (25 to 600 kHz/s) that cross the capture. Sweeps confined to a few tens of kHz, such as over-the-horizon radars, are still counted in the carrier log only when measured with Track Sweep. |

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
| Icom IC-7610 and IC-7760 USB I/Q | Not built | USB 3 FTDI FT60x bulk reader plus CI-V on the same link. FTDI's D3XX library is binary-only, so check its license terms or use libusb if the bridge allows it. |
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
| Notes | Notes on events and recordings (frequencies have them in [Memories](memories.md)), and export to CSV or as SigMF annotations | Notes stay in Application Support like the other logs, and the privacy check applies to anything exported into the repository. |
| Cross-checks against PSKReporter and the Reverse Beacon Network | Compares the app's FT8 and WSPR decodes (and CW spots) with what other stations reported at the same time, to validate the decoders on air | Read-only queries; check each service's terms and rate limits first. Complements the on-air check against WSJT-X under Decoders. |
| Ham radio transmit section with a station logger | A future section for operating the user's own amateur transmitter (rig control over CAT), with a station logger: a QSO logbook of contacts (call, time, band, mode, reports), ADIF export for logbook services | Scott asked on 2026-12-17 for the station logger to come with the transmit section. It is separate from the System Log, which records changes in the app. Transmitting stays the licensed operator's own action. |
| Audio-only and CAT-scope source type | A source for radios without I/Q (such as the IC-705, FTX-1 and IC-7110): demodulated audio in, plus the radio's own band scope over CAT where it offers one | Measurements from these sources are limited to the audio passband and the scope's resolution, and their uncertainties must say so (externals first). |

## Propagation context

| Feature | Status | Notes |
|---------|--------|-------|
| Propagation values in recordings | Not built | Write Kp, F10.7, the X-ray class and the followed ionosonde's foF2 and MUF into each SigMF recording's metadata, so a recording keeps its context. |
| Path-based MUF | Not built | Estimate the MUF for a path to a chosen region from several ionosondes, instead of one station's MUF(3000). Must not need the user's own position to leave the Mac. |

## Ionospheric monitoring

From the [ionospheric monitoring review](ionospheric-monitoring-assessment.md)
(2026-12-22), which also covers whistlers and says what hardware each step
needs. These measure the ionosphere here, and appear as new rows on the propagation timeline. Only
step 4 and the file half of step 8 are built so far; steps in build order.

| Step | What it adds | Notes |
|------|--------------|-------|
| 1. Narrowband logger | Follows several set frequencies and logs level, carrier frequency and phase each second, for days | Needs station engine step 4 (channels). Fixed gain, no AGC. Shared by steps 2 and 3. |
| 2. VLF flare monitor | Levels of the Navy VLF stations (21 to 26 kHz), with flare effects matched to the GOES flare list | No new hardware. Daytime only. Level and phase only, never content. |
| 3. HF Doppler | Carrier shift of WWV: layer motion, traveling disturbances, flares | Needs a GPS-disciplined clock (LBE-1421). Never corrected with a WWV calibration. |
| 4. Chirp finder | Finds chirp sounders without a schedule, lists them, and shows the highest frequency heard on each path | Built, not yet checked on the air: see [chirp finder](chirp-finder.md). Still to do: a row on the propagation timeline and marks on the waterfall. |
| 5. Natural VLF recordings | Opens real (not I/Q) and 24-bit WAV files, a 0 to 10 kHz view with hum removal, and a whistler finder that measures dispersion | No new hardware; can be built any time. |
| 6. Live VLF audio input | A USB audio interface as a source, with straight-through listening and GPS time marks | Needs an E-field antenna with preamp and a site away from power lines. Shares its Core Audio part with the sound card sources under [Receiver drivers](#receiver-drivers) and [Station tools](#station-tools). |
| 7. Oblique ionogram | Delay against frequency for a sounder's path | True delay needs the LBE-1421 and a time mark in the samples, to be tested first. |
| 8. TEC and S4 from a GNSS module | Electron content and signal fading from a dual-frequency receiver board | Partly built: TEC change and ROTI from public or your own observation files, see [electron content](ionosphere-tec.md). Still to do: live boards, S4, absolute TEC, and rows on the propagation timeline. Live use needs a ZED-F9P type board and antenna. Raw data reveals the station's position, so only derived values are stored. |
| 9. GPS scintillation from raw samples | A software GPS receiver on the RSPduo | Last: a learning project. Step 8 gives a better answer for less work. |

## RF network math and GNU Radio ideas

From the [scikit-rf and GNU Radio review](scikit-rf-gnuradio-assessment.md)
(2026-12-16). Scott's choice: our own math, written from Pozar's
*Microwave Engineering*, checked against scikit-rf run offline as a test
oracle. No scikit-rf or GNU Radio code comes in. Items 1 to 3 of that
review's build order (full Touchstone reader, complex cascade, feedline
de-embedding) were built in PR 66, and the carrier and symbol
synchronization loops (Costas loop with frequency assist, Gardner and
Mueller and Muller timing) in PR 67 (see
[carrier and symbol lock](bits-workspace.md#carrier-and-symbol-lock)), so
they are not listed here. The FLL band-edge variant was not needed.

| Feature | Status | When | Notes |
|---------|--------|------|-------|
| Sweep statistics as match uncertainty | Not built | As NanoVNA results come in | Several sweeps of one device give a mean and spread per frequency, used in place of the 0.3 dB planning figure. |
| Smith chart in the Antenna tab | Not built | As NanoVNA results come in | Drawn with SwiftUI `Canvas` from the complex S11. |
| Cable loss fit | Not built | As NanoVNA results come in | Fit k1 sqrt(f) + k2 f to the library's datasheet points for smooth loss between them. |
| Polyphase channelizer and arbitrary resampler | Not built | When decoding runs on many channels at once (live Meshtastic slots, scanner parallel dwell) | In `CDSPCore` with Accelerate, from f. harris. Replaces one-channel-at-a-time `dsp_channelize` for that use. |
| Tagged events on `IQBlock` | Built (station engine step 1): sources tag stream start, retune, rate, settings, input, overload, reference lock, dropped samples and time anchors | Used by the sample ring now; GPSDO/PPS time anchors come with the LBE-1421 work | Sample-exact retune, gain or LNA change, GPSDO time and overload events, like GNU Radio stream tags. |
| ZeroMQ or TCP IQ source | Not built | After v1, with the rtl_tcp source | Lets a GNU Radio flowgraph feed the app at arm's length, with no shared code. |
| Time-domain (TDR) view and gating | Not built | After v1 | Inverse FFT of S11 for cable length and faults; NanoVNA-Saver covers it until then. |
| Noise-parameter cascade | Not built | After v1 | Fmin, Gamma-opt and Rn through the chain, so an LNA's noise figure follows the antenna's real match. |
| GNU Radio 4 and SoapySDR | Look again | After GNU Radio 4.0 is released, or if more hardware is wanted | GR4's core is MIT but blocks ported from GR3 stay GPL; check each file. SoapySDR device modules need their licences checked one by one. |

## Satellites and Doppler

From the [satellite Doppler review](satellite-doppler-assessment.md)
(2026-12-21). Step 1 is built: see [satellite orbits and Doppler](satellite-doppler.md).
The other steps are planned, in build order.

| Step | What it adds | Notes |
|------|--------------|-------|
| 1. Orbit core | **Built.** `SIGINTOrbit`: OMM and TLE readers, SGP4/SDP4 matching the full Vallado verification set, station geometry, pass prediction, Doppler track, station location kept on the Mac only, and `Tools/sigint-orbit` | OMM is the main format because new objects past catalog number 69999 have no TLEs. |
| 2. Synthetic passes | Satellite pass emitter and a `sat-pass` preset with ground-truth Doppler | Scores the follower and the identifier. |
| 3. Satellites window | Catalog (CelesTrak) and transmitter (SatNOGS DB) fetchers, pass list, sky plot, predicted-curve overlay on the waterfall | Same fetch privacy rules as propagation. Stop on any non-200 reply (CelesTrak policy). |
| 4. Doppler-corrected channels | Track Pass; Listen and decoders follow; pass recordings with `oss:orbit`; pass sessions in Monitoring | Needs station engine step 4 (channels). |
| 5. Identify by Doppler | Fit a measured carrier track to the catalog's predicted curves | Needs the location to a few hundred metres and a corrected reference. |
| Later | Meteor-M LRPT pictures, AX.25 telemetry at 1k2 and 9k6 | Use the PR 67 loops and the bits workspace. |

## Signal catalog

The [signal catalog](signals/README.md) has one page per kind of signal.

| Feature | What it adds | Notes |
|---------|--------------|-------|
| Catalog window | The pages inside the app, opened from a likely match, a decoded result or the Help menu | The app's page reader needs pictures and numbered lists first. |
| Personal entries | Pages you write yourself, read from a folder on your Mac and shown beside the built-in ones | They never leave the Mac. |
| Far future: entries from a proposed standard | Builds a draft entry from a published or draft signal standard, before the signal is on the air. Example: a new Wi-Fi standard | The standard gives the modulation, channel width, symbol timing, lead-in and frequencies. From those the app could fill in the page, draw a simulated picture and propose a signal library entry to match against. The draft is marked as predicted until someone confirms it on a real signal. To work out: how to read the documents, which ones may be used (many are copyrighted or sold), and how to follow changes between drafts. Wi-Fi also needs a wider capture than most receivers here offer. |

## Open questions

- An always-on host for the station.
- Whether the handheld runs on its own or works as a remote sensor for the Mac.
