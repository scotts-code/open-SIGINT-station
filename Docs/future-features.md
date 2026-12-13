# Future features

This is the list of features that are planned but not in v1. When one of them
gets built, take it off this list and give it its own doc. To suggest a new
one, open an issue or a pull request that adds a row here.

The first table is in the rough order the requirements set for after v1.

## After v1, in rough order

| Feature | What it adds | Notes |
|---------|--------------|-------|
| Core ML modulation classifier | Suggests a modulation class from the IQ, as one more piece of evidence next to the measured externals | Externals are still measured first. The classifier only adds evidence and never replaces the measurements (see [identifying signals](phase4-identification.md)). |
| Transmitter fingerprinting | Tells individual transmitters apart by their characteristics (frequency offset, rise time, and so on) | How much it can do depends on the receiver's accuracy profile. |
| HackRF Pro + PortaPack H4M Pro support | A handheld option, 2.4 GHz Zigbee, Bluetooth and Thread spotting, the whole 902–928 MHz band in one capture, and radar coverage up to 6 GHz | This is the next hardware after v1. Cellular, Bluetooth and encrypted payloads stay ID-only under the privacy gate (N-12). |
| iPad and iPhone interfaces | The same universal app on iPadOS and iOS | iPhones and most iPads reach an SDR over the local network. |
| Direct RTL-SDR on M-series iPad | Drive an RTL-SDR plugged into the iPad, through DriverKit | |
| Direction finding (F-18) | Bearings from a coherent multi-channel receiver such as KrakenSDR, shown on the map and used as angle of arrival when deinterleaving | Nice to have. Needs time and phase calibration across channels first: see [time and phase calibration for direction finding](#time-and-phase-calibration-for-direction-finding). |
| Antenna recommendations (AN-07) | Uses the target signals and the saved antenna profiles to suggest antenna improvements, and explains the expected gain | Examples: a loop to cut local noise at HF, a 1090 MHz collinear for ADS-B, a directional antenna for radar scan analysis. |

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

## Open questions

- An always-on host for the station.
- Whether the handheld runs on its own or works as a remote sensor for the Mac.
