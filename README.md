# open-SIGINT-station

A receive-only spectrum awareness app for macOS, with iPadOS and iOS to follow
from the same SwiftUI codebase. One or more software-defined radios stream IQ
to the app, which shows a professional waterfall, measures every emission it
finds, labels the ones it can recognize and decodes the ones that have open
decoders.

It is built for hobby, research and teaching use, and is shared so that
students and RF enthusiasts can learn from it and build on it. It is **not**
for intercepting private communications.

> **Status:** early development (v1, Phase 0: Foundations). Nothing here is
> usable yet.

## How it works: externals first

Before the app tries to say *what* a signal is, it measures *how* the signal
behaves, from first principles: center frequency, bandwidth, pulse width,
pulse repetition interval, sweep rate and so on. Every measured value carries
an uncertainty derived from the receiver's capability profile and the active
antenna profile, and the app says why anything could not be measured.
Identification and decoding are built on top of those measurements, never in
place of them.

## Receivers

The app is receiver-agnostic. Each receiver is described by a capability
profile (frequency range, sample rates, ADC bits, tuning accuracy and so on),
and each input by an antenna profile, so results are honest about what the
hardware can resolve.

| Receiver | Role | Status |
|----------|------|--------|
| Recorded SigMF files | Works on any Mac with no hardware | Phase 0 |
| SDRplay RSPduo | Reference test and validation receiver | Phase 1 |
| FUNcube Dongle Pro+ | Additional receiver | Planned |
| HackRF Pro | Wideband receiver, up to 6 GHz | After v1 |
| RTL-SDR and networked SDRs | Additional receivers | After v1 |

## Safeguards

These are on by default in every build:

- **Receive only.** There is no transmit path in the software, and
  transmit-capable hardware is locked to receive.
- **Privacy blocklist.** A configurable list of bands and modes, such as
  cellular and cordless phones, is never decoded, recorded or
  listened to.

You are responsible for following the laws on radio reception where you live.

The repository itself is guarded too: a privacy check on every commit and in
CI blocks personal emails, locations, home paths, real recordings and any
private terms you list. See "Privacy" in [CONTRIBUTING.md](CONTRIBUTING.md).

## Roadmap to v1

Each phase ends with a test gate run on the RSPduo against real signals.

0. **Foundations:** repository, Xcode project, C++ DSP core, SigMF file playback, CI
1. **Receiver and waterfall:** RSPduo driver, Metal waterfall, analysis band, IQ recording
2. **Detect and measure externals:** detection, measurements with uncertainty, signal log, WWV calibration
3. **Mesh and Flipper:** LoRa and Meshtastic headers, Flipper Zero Wi-Fi scan import
4. **Identify and decode:** rule-based identification and open decoders
5. **Release:** teaching guide, sample recordings, build guide

## Building

Requires a Mac with Apple silicon, macOS 14 or later and Xcode 16 or later.

1. Open `OpenSIGINTStation.xcodeproj` in Xcode.
2. Choose the **OpenSIGINTStation** scheme and **My Mac** as the destination.
3. Press Run (⌘R).

The Mac build signs to run locally, so no Apple Developer account is needed.
To build for an iPad or iPhone, choose your personal team under Signing &
Capabilities first.

To try playback without a receiver, make a synthetic recording and open it
(see [Samples/README.md](Samples/README.md)):

```
python3 Tools/make_test_signal.py --out Samples/synthetic_scene --seconds 2
```

Run the unit tests with `swift test` in `Packages/OpenSIGINTKit`, or with ⌘U
on the package in Xcode. Everything except the SwiftUI views also builds and
tests on Linux with Swift 6.1 or later.

## Repository layout

| Path | What it holds |
|------|---------------|
| `App/` | The app target: entry point and assets |
| `Packages/OpenSIGINTKit/Sources/CDSPCore` | C++ DSP core behind a C interface; FFTs through Accelerate vDSP |
| `Packages/OpenSIGINTKit/Sources/SIGINTCore` | Shared types: IQ blocks, the signal source protocol, SigMF read and write |
| `Packages/OpenSIGINTKit/Sources/SIGINTProfiles` | Receiver capability and antenna profiles, their storage, and the accuracy model that turns them into measurement uncertainties |
| `Packages/OpenSIGINTKit/Sources/SIGINTSynthesis` | Deterministic synthetic scenes (radars, sweeps, LoRa, CW/AM/FM, noise) with exact ground truth, for testing |
| `Packages/OpenSIGINTKit/Sources/SIGINTLoRa` | LoRa physical layer: chirp detection, spreading factor and bandwidth measurement, synchronization, frame decoding |
| `Packages/OpenSIGINTKit/Sources/SIGINTMesh` | Meshtastic: presets and frequency slots, packet headers, protobufs, decryption for your own channels, node list |
| `Packages/OpenSIGINTKit/Sources/SIGINTFlipper` | Flipper Zero imports: ESP32 Marauder passive Wi-Fi scans (pcap and serial logs) |
| `Packages/OpenSIGINTKit/Sources/SIGINTSources` | Signal sources: SigMF file playback now, receivers from Phase 1 |
| `Packages/OpenSIGINTKit/Sources/SIGINTMeasure` | Phase 2 measurement models: values with uncertainty, PDWs, PRI (CDIF/SDIF, stagger, jitter, dwell), scan, bandwidth, sweeps, pulse grouping, reports |
| `Packages/OpenSIGINTKit/Sources/SIGINTDetect` | Phase 2 pipeline from IQ to reports: band selection, spectrogram CFAR, channelized pulse extraction (C++ `dsp_detect`), receiver-profile accuracy |
| `Packages/OpenSIGINTKit/Sources/SIGINTIdentify` | Phase 4 identification on top of the measurements: signature library format and matcher (uses each measurement's uncertainty), US allocation lookup, unidentified log |
| `Packages/OpenSIGINTKit/Sources/SIGINTDecode` | Decoder plug-ins behind the privacy gate (N-12): the registry checks the blocklist before any decoder runs; FT8, FT4, WSPR, ALE (station addresses only), CW (Morse), RTTY, FSK (shift, speed and bits of any two-tone signal), PSK31, MFSK16, APRS (packets), SSTV (pictures), SELCAL (calls to aircraft), D-STAR (callsigns and text), P25 Phase 1 (talkgroups, radio IDs and encryption), System Fusion (call signs), ADS-B (aircraft) and weather balloon (radiosonde) decoders, with aircraft output for map programs on the same computer |
| `Packages/OpenSIGINTKit/Sources/SIGINTFreeDV`, `CFreeDV` | FreeDV digital voice (RADE V1 and V2): centering, voice and call signs. `CFreeDV` holds code from the FreeDV project and Opus, see THIRD_PARTY_NOTICES.md |
| `Packages/OpenSIGINTKit/Sources/SIGINTPropagation` | Propagation context: NOAA SWPC space weather (Kp, solar flux, X-rays, flares) and ionosonde foF2/MUF, fetched only when turned on, cached, and explained for the timeline |
| `Packages/OpenSIGINTKit/Sources/SIGINTIonosphere` | Electron content (TEC) and ROTI from GNSS observation files: RINEX 2 to 4 and compact RINEX readers, lost-cycle detection |
| `Packages/OpenSIGINTKit/Sources/SIGINTAnalysis` | Signal processing in Swift: spectrum estimation now, measurements from Phase 2 |
| `Packages/OpenSIGINTKit/Sources/SIGINTUI` | SwiftUI views shared by Mac, iPad and iPhone |
| `Tools/` | Helper scripts: the privacy check and the synthetic recording generators (`make_test_signal.py`, `sigint-synth`), and `sigint-orbit` for satellite passes and Doppler tables |
| `Design/icons/` | App icon sources (SVG). `Tools/make-app-icon Design/icons/<file>.svg` renders one into every AppIcon size; needs `brew install librsvg` |
| `Samples/` | Sample recordings and where to find more |
| `Docs/teaching/` | The [teaching guide](Docs/teaching/README.md) for the externals-first method: lessons on synthetic scenes with answers to check (text under CC BY-NC 4.0) |
| `Docs/signals/` | The [signal catalog](Docs/signals/README.md), an observer's guide to the waterfall: how to spot each kind of signal, why it looks that way and what it is used for |
| `Docs/` | How the decoders and measurements work, for students: [LoRa and Meshtastic](Docs/lora-and-meshtastic.md), [measuring signal externals](Docs/phase2-measurement.md), [the signal characteristics format](Docs/signal-characteristics-format.md) and [our SigMF fields](Docs/oss.sigmf-ext.md), [identifying signals](Docs/phase4-identification.md), [the band plan](Docs/band-plan.md), [memories, banks and CHIRP files](Docs/memories.md), [decoders and the privacy gate](Docs/decoders.md), [amateur radio receiver profiles](Docs/ham-radio-profiles.md), [HackRF, tinySA and LBE-1421](Docs/sdr-and-analyzer-profiles.md), [propagation context](Docs/propagation-context.md), [automatic scanning](Docs/automatic-scanning.md), [the chirp finder](Docs/chirp-finder.md), [electron content from GPS files](Docs/ionosphere-tec.md), [finding local interference](Docs/interference.md), [unattended monitoring](Docs/unattended-monitoring.md), [the self-test](Docs/self-test.md), [exporting to Wireshark](Docs/wireshark-export.md), [opening raw IQ files](Docs/raw-iq-import.md), [the bits workspace](Docs/bits-workspace.md), [the station engine refactor](Docs/station-engine.md), [satellite orbits and Doppler](Docs/satellite-doppler.md) (step 1 of the [plan](Docs/satellite-doppler-assessment.md)); trying it on a Mac is in the [Mac test checklist](Docs/mac-test-checklist.md); planned work is in [future features](Docs/future-features.md) |

Receiver drivers with proprietary licences, such as the SDRplay API, are never
included in this repository. Install them from their publisher; setup notes
will follow in Phase 1.

## Contributing

Bug reports, ideas and test results are welcome as issues. Code and text
contributions are accepted only by invitation, after signing the
[Contributor Assignment Agreement](CONTRIBUTOR-AGREEMENT.md), so the project
keeps a single copyright holder. Read [CONTRIBUTING.md](CONTRIBUTING.md) first.

## License

open-SIGINT-station is source available. You may read, use, change and share
it for noncommercial purposes under the
[PolyForm Noncommercial License 1.0.0](LICENSE). Commercial use needs a
[paid license](COMMERCIAL-LICENSE.md).

Versions published before this license was adopted were released under the
[GNU General Public License version 3](LICENSES/GPL-3.0-or-later.txt) or later
and remain available on those terms. A few development tools stay under it;
each file's header says which license applies. The teaching guide is under
[CC BY-NC 4.0](Docs/teaching/LICENSE.md). Third-party components keep their own
licenses: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
