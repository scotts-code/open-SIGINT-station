# open-SIGINT-station

A receive-only spectrum awareness app for macOS, with iPadOS and iOS to follow
from the same SwiftUI codebase. One or more software-defined radios stream IQ
to the app, which shows a professional waterfall, measures every emission it
finds, labels the ones it can recognize and decodes the ones that have open
decoders.

It is built for hobby, research and teaching use, and is shared so that
students and RF enthusiasts can learn from it and build on it. It is **not**
for intercepting private communications.

> **Status:** early development, version 0.1. The Mac app runs and is tested
> on one Mac with an SDRplay RSPduo. There is no download yet: you build it
> from source. Some features have only been tested on synthetic signals, and
> their pages in `Docs/` say so. What is left before version 1 is in the
> [version 1 plan](Docs/version-1-plan.md).

## What it does today

- **Shows the spectrum:** a live spectrum and waterfall with zoom, markers,
  band plan bars and numbered boxes that keep their raw signal. Recordings
  play back through the same display.
- **Listens:** AM, SSB, CW, narrow and wide FM, and FreeDV digital voice. HD
  Radio and some other digital voice modes work through separate programs you
  install yourself.
- **Measures:** frequency, bandwidth, level, pulses, sweeps and symbol rate,
  each with its uncertainty. There are separate windows for radar pulses and
  for the bits in a burst.
- **Suggests what a signal is:** published signal types ranked against the
  measurements, with what fits and what doesn't. "Unknown" is a normal answer.
- **Decodes:** FT8, FT4, WSPR, Morse, RTTY, PSK31, MFSK16, APRS, SSTV, SELCAL,
  D-STAR call signs and text, ALE station addresses, Meshtastic, ADS-B
  aircraft and two makes of weather balloon.
- **Works unattended:** scans, scheduled recordings, alerts, a log of carriers
  and summary reports.
- **Explains the surroundings:** space weather, chirp sounders, electron
  content from GPS files, and local interference.
- **Keeps itself honest:** receiver and antenna profiles, frequency and level
  calibration, and a self-test.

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
| SigMF and raw IQ recordings | Work on any Mac with no hardware | Working |
| Simulated receiver | Tries the live controls with no hardware | Working |
| SDRplay RSPduo | Reference test and validation receiver, one or both tuners | Working; needs the SDRplay API ([setup](Docs/sdrplay-rspduo.md)) |
| HackRF One | Wideband receiver, up to 6 GHz, receive only | Driver built, not yet tried on the hardware ([notes](Docs/sdr-and-analyzer-profiles.md)) |
| Amateur radios with an I/Q output, tinySA Ultra+ | Planning measurements | Profiles only, no drivers ([radios](Docs/ham-radio-profiles.md)) |
| FUNcube Dongle Pro+, HackRF Pro, RTL-SDR and networked SDRs | Additional receivers | Planned |

One receiver runs at a time. Running several at once is
[planned](Docs/version-1-plan.md).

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

## Roadmap

The [version 1 plan](Docs/version-1-plan.md) says on one page what version 1
is, what is already in and what is left. The next big steps, in order:

1. Finish moving the engine out of the interface code
2. Channels: several listeners and decoders at once on one receiver
3. Several receivers at once
4. Channels across receivers
5. Survey mode: runs without a window and keeps one signal log

Ideas for later are in [future features](Docs/future-features.md).

## Building

Requires a Mac with Apple silicon, macOS 14 or later and Xcode 16 or later.

1. Open `OpenSIGINTStation.xcodeproj` in Xcode.
2. Choose the **OpenSIGINTStation** scheme and **My Mac** as the destination.
3. Press Run (⌘R).

The Mac build signs to run locally, so no Apple Developer account is needed.
To build for an iPad or iPhone, choose your personal team under Signing &
Capabilities first.

To use an SDRplay receiver, install the SDRplay API first, then follow
[Setting up a Mac](Docs/sdrplay-rspduo.md#setting-up-a-mac).

To try the app without a receiver, choose the simulated receiver, or make a
synthetic recording and open it (see [Samples/README.md](Samples/README.md)):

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
| `Packages/OpenSIGINTKit/Sources/SIGINTSources` | Signal sources: recording playback, the simulated receiver, the interface every receiver driver follows, and the IQ recorder |
| `Packages/OpenSIGINTKit/Sources/SIGINTSDRplay`, `CSDRplayShim` | SDRplay RSPduo driver. It loads the vendor's library at run time; nothing of it is in this repository |
| `Packages/OpenSIGINTKit/Sources/SIGINTHackRF`, `CHackRFShim` | HackRF One driver, receive only |
| `Packages/OpenSIGINTKit/Sources/SIGINTStation` | The [station engine](Docs/station-engine.md): takes in samples, holds them in a ring buffer, and feeds the display, the sound and the decoders |
| `Packages/OpenSIGINTKit/Sources/SIGINTOperations` | Monitoring and scanning, run without a window |
| `Packages/OpenSIGINTKit/Sources/SIGINTScan` | Scan plans, the scan schedule and survey results |
| `Packages/OpenSIGINTKit/Sources/SIGINTAudio` | Listening: demodulators, access tone reader, speaker output and WAV files |
| `Packages/OpenSIGINTKit/Sources/SIGINTDisplay` | Display math apart from the views: color maps, scales, zoom detail, the carrier tracker and waterfall history |
| `Packages/OpenSIGINTKit/Sources/SIGINTRadar` | Radar analysis: emitters, pulse tables, intrapulse modulation and labels |
| `Packages/OpenSIGINTKit/Sources/SIGINTFrames` | Bits workspace: signal traces, demodulation, symbol timing, line codes and frame structure |
| `Packages/OpenSIGINTKit/Sources/SIGINTMemories` | Saved frequencies, with CHIRP and RT Systems files |
| `Packages/OpenSIGINTKit/Sources/SIGINTOrbit` | Satellite orbits, passes and Doppler |
| `Packages/OpenSIGINTKit/Sources/SIGINTMeasure` | Measurement models: values with uncertainty, PDWs, PRI (CDIF/SDIF, stagger, jitter, dwell), scan, bandwidth, sweeps, pulse grouping, reports |
| `Packages/OpenSIGINTKit/Sources/SIGINTDetect` | From IQ to reports: band selection, spectrogram CFAR, channelized pulse extraction (C++ `dsp_detect`), receiver-profile accuracy |
| `Packages/OpenSIGINTKit/Sources/SIGINTIdentify` | Identification on top of the measurements: signature library and matcher (uses each measurement's uncertainty), over-the-horizon radar ranking, US allocations, the band plan and the unidentified log |
| `Packages/OpenSIGINTKit/Sources/SIGINTDecode` | Decoder plug-ins behind the privacy gate (N-12): the registry checks the blocklist before any decoder runs; FT8, FT4, WSPR, ALE (station addresses only), CW (Morse), RTTY, FSK (shift, speed and bits of any two-tone signal), PSK31, MFSK16, APRS (packets), SSTV (pictures), SELCAL (calls to aircraft), D-STAR (callsigns and text), P25 Phase 1 (talkgroups, radio IDs and encryption), System Fusion (call signs), ADS-B (aircraft) and weather balloon (radiosonde) decoders, with aircraft output for map programs on the same computer |
| `Packages/OpenSIGINTKit/Sources/SIGINTFreeDV`, `CFreeDV` | FreeDV digital voice (RADE V1 and V2): centering, voice and call signs. `CFreeDV` holds code from the FreeDV project and Opus, see THIRD_PARTY_NOTICES.md |
| `Packages/OpenSIGINTKit/Sources/SIGINTPropagation` | Propagation context: NOAA SWPC space weather (Kp, solar flux, X-rays, flares) and ionosonde foF2/MUF, fetched only when turned on, cached, and explained for the timeline |
| `Packages/OpenSIGINTKit/Sources/SIGINTIonosphere` | Electron content (TEC) and ROTI from GNSS observation files: RINEX 2 to 4 and compact RINEX readers, lost-cycle detection |
| `Packages/OpenSIGINTKit/Sources/SIGINTAnalysis` | Spectrum estimation for the display and Listen Zoom |
| `Packages/OpenSIGINTKit/Sources/SIGINTUI` | SwiftUI views shared by Mac, iPad and iPhone |
| `Tools/` | Helper scripts: the privacy check, the synthetic recording generators (`make_test_signal.py`, `sigint-synth`), `sigint-rx` to check a receiver from the command line, and `sigint-orbit` for satellite passes and Doppler tables |
| `Design/icons/` | App icon sources (SVG). `Tools/make-app-icon Design/icons/<file>.svg` renders one into every AppIcon size; needs `brew install librsvg` |
| `Samples/` | How to make synthetic sample recordings |
| `Docs/teaching/` | The [teaching guide](Docs/teaching/README.md) for the externals-first method: lessons on synthetic scenes with answers to check (text under CC BY-NC 4.0) |
| `Docs/signals/` | The [signal catalog](Docs/signals/README.md), an observer's guide to the waterfall: how to spot each kind of signal, why it looks that way and what it is used for |
| `Docs/` | One page per feature, listed below |

Receiver drivers with proprietary licenses, such as the SDRplay API, are never
included in this repository. Install them from their publisher.

## Documentation

- **Using the app:** [mouse and keyboard controls](Docs/controls.md),
  [settings](Docs/settings.md), [the save folder](Docs/save-folder.md),
  [saved analyses](Docs/analysis-sessions.md), [memories](Docs/memories.md),
  [the band plan](Docs/band-plan.md), [the self-test](Docs/self-test.md)
- **Measuring and identifying:**
  [measuring signal externals](Docs/phase2-measurement.md),
  [identifying signals](Docs/phase4-identification.md),
  [over-the-horizon radars](Docs/othr-identification.md),
  [radar analysis](Docs/radar-analysis.md),
  [the bits workspace](Docs/bits-workspace.md),
  [weak signals](Docs/weak-signals.md)
- **Decoding:** [decoders and the privacy gate](Docs/decoders.md),
  [LoRa and Meshtastic](Docs/lora-and-meshtastic.md)
- **Watching a band:** [the carrier inventory](Docs/carrier-inventory.md),
  [background noise](Docs/background-characterization.md),
  [local interference](Docs/interference.md),
  [automatic scanning](Docs/automatic-scanning.md),
  [unattended monitoring](Docs/unattended-monitoring.md)
- **The ionosphere and satellites:**
  [propagation context](Docs/propagation-context.md),
  [the chirp finder](Docs/chirp-finder.md),
  [electron content from GPS files](Docs/ionosphere-tec.md),
  [satellite orbits and Doppler](Docs/satellite-doppler.md)
- **Receivers and calibration:** [SDRplay RSPduo](Docs/sdrplay-rspduo.md),
  [HackRF, tinySA and LBE-1421](Docs/sdr-and-analyzer-profiles.md),
  [amateur radio receiver profiles](Docs/ham-radio-profiles.md),
  [signal chain and calibration](Docs/signal-chain-and-calibration.md),
  [the component library](Docs/component-library.md)
- **Files:** [the signal characteristics format](Docs/signal-characteristics-format.md),
  [our SigMF fields](Docs/oss.sigmf-ext.md),
  [opening raw IQ files](Docs/raw-iq-import.md),
  [exporting to Wireshark](Docs/wireshark-export.md)
- **Developing:** [the station engine](Docs/station-engine.md),
  [radar test scenes](Docs/radar-test-scenes.md),
  [the Mac test checklist](Docs/mac-test-checklist.md),
  [the version 1 plan](Docs/version-1-plan.md),
  [future features](Docs/future-features.md)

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
