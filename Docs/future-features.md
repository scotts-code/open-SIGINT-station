# Future features

This is the list of features that are planned but not in v1. When one of them
gets built, take it off this list and give it its own doc. To suggest a new
one, open an issue or a pull request that adds a row here.

The first table is in the rough order the requirements set for after v1.

## After v1, in rough order

| Feature | What it adds | Notes |
|---------|--------------|-------|
| Core ML modulation classifier | Suggests a modulation class from the IQ, as one more piece of evidence next to the measured externals | Externals are still measured first. The classifier only adds evidence and never replaces the measurements (see [identifying signals](phase4-identification.md)). |
| Transmitter fingerprinting | Tells individual transmitters apart by their characteriztics (frequency offset, rise time, and so on) | How much it can do depends on the receiver's accuracy profile. |
| HackRF Pro + PortaPack H4M Pro support | A handheld option, 2.4 GHz Zigbee, Bluetooth and Thread spotting, the whole 902–928 MHz band in one capture, and radar coverage up to 6 GHz | This is the next hardware after v1. Cellular, Bluetooth and encrypted payloads stay ID-only under the privacy gate (N-12). |
| iPad and iPhone interfaces | The same universal app on iPadOS and iOS | iPhones and most iPads reach an SDR over the local network. |
| Direct RTL-SDR on M-series iPad | Drive an RTL-SDR plugged into the iPad, through DriverKit | |
| Direction finding (F-18) | Bearings from a coherent multi-channel receiver such as KrakenSDR, shown on the map and used as angle of arrival when deinterleaving | Nice to have. |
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
| Turn-on transient and drift fingerprints | Not built | Rise time and frequency drift during a transmission, for strong signals (about 20 dB SNR or more), added to the user fingerprint ([carrier inventory](carrier-inventory.md)). |
| Phase-noise fingerprints | Not built | Needs a better reference than the RSPduo's oscillator, such as a GPS-disciplined one. |
| Automatic sweep detection | Not built | Sweeps are counted in the carrier log only when measured with Track Sweep. |
| Remembered slots and users across launches | Not built | Slots and users are kept for the session; the carrier log is kept on disk. |

## Receiver drivers

The [amateur radio profiles](ham-radio-profiles.md) describe these radios
already. None of them has a driver yet.

| Feature | Status | Notes |
|---------|--------|-------|
| Icom IC-7610 and IC-7760 USB I/Q | Not built | USB 3 FTDI FT60x bulk reader plus CI-V on the same link. FTDI's D3XX library is binary-only, so check it against the [linking exception](../LICENSE-EXCEPTION.md) or use libusb if the bridge allows it. |
| Icom IC-R8600 USB I/Q | Not built | libusb bulk reader (Windows uses the generic WinUSB class), I/Q enable and rate commands, and 16 or 24-bit unpacking. |
| Sound card I/Q source | Not built | Core Audio stereo capture with I/Q balance correction, plus serial CAT for the center frequency. Covers the Elecraft KX3 RX I/Q jack (with its roll-off correction) and K3/K3S IF output boards such as the LP-PAN. |
| FlexRadio DAX IQ | Not built | SmartSDR discovery, the TCP command API (port 4992), a VITA-49 parser for UDP port 4991, and DAX IQ channels tied to a panadapter. One driver covers the FLEX-6000, FLEX-8000 and Aurora radios. |
| Elecraft K4 Ethernet I/Q | Waiting for documentation | Elecraft's programmer's reference still marks raw I/Q as pending. The protocol is available on request. |
| Radio front end plus SDR on its IF or RX OUT | Not built | A profile that combines a transceiver's reference error with the SDR that digitizes its IF output or RX OUT tap (K3/K3S, FTDX5000, Kenwood RX OUT). Until then, use the SDR's own profile. |

## Open questions

- An always-on host for the station.
- Whether the handheld runs on its own or works as a remote sensor for the Mac.
