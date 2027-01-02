# Third-party notices

open-SIGINT-station reuses some code from other projects under its original license. Every entry
below lists the component, where it lives in this repository, its license and
its upstream source. The license text of each component is kept in its own
directory.

| Component | Location | License | Upstream |
|-----------|----------|---------|----------|
| FT8/FT4 LDPC (174,91) generator and parity-check tables from [ft8_lib](https://github.com/kgoba/ft8_lib) (`ft8/constants.c`), which took them from WSJT-X | `Packages/OpenSIGINTKit/Sources/SIGINTDecode/FT8/FTXTables.swift` (numbers only; license in `FT8/ThirdParty/ft8_lib-LICENSE.txt`) | MIT | https://github.com/kgoba/ft8_lib |
| SGP4/SDP4 orbit propagator, a Swift port of `sgp4unit.cpp` (version 2020-07-13) from D. A. Vallado, P. Crawford, R. Hujsak and T. S. Kelso, "Revisiting Spacetrack Report #3", AIAA 2006-6753; `jday`, `days2mdhms` and `gstime` from the same code; and its verification set (`SGP4-VER.TLE`, `tcppver.out`) | `Packages/OpenSIGINTKit/Sources/SIGINTOrbit/SGP4.swift`, `Sources/SIGINTOrbit/Time.swift`, `Tests/SIGINTOrbitTests/Resources/` | [SGP4 Permission Notice](https://spdx.org/licenses/SGP4): no licence, "you may use it for any purpose"; the authors ask that the source be cited, which the file headers do. | https://celestrak.org/publications/AIAA/2006-6753/ |
| RADE receiver for FreeDV voice: the receive side of [rade_c](https://github.com/freedv/rade_c) (commit 5f4b682) and its trained models | `Packages/OpenSIGINTKit/Sources/CFreeDV/ThirdParty/rade_c`, `Sources/SIGINTFreeDV/Resources/rade-*.weights` | BSD 2-Clause | https://github.com/freedv/rade_c |
| Neural network code and FARGAN voice from [Opus](https://opus-codec.org) 1.6.1, with its trained model | `Packages/OpenSIGINTKit/Sources/CFreeDV/ThirdParty/opus`, `Sources/SIGINTFreeDV/Resources/fargan.weights` | BSD 3-Clause | https://opus-codec.org |
| FreeDV call sign code from [freedv-backend](https://github.com/freedv/freedv-backend) (commit 04d8bed) | `Packages/OpenSIGINTKit/Sources/CFreeDV/ThirdParty/freedv-backend` | BSD 2-Clause | https://github.com/freedv/freedv-backend |

`Tools/vendor_freedv.py` copies the FreeDV and Opus files and lists its changes
to them. The app shows these licenses in Help > Third-Party Notices.

## References consulted, no code included

The LoRa and Meshtastic decoders (`SIGINTLoRa`, `SIGINTMesh`) and the Marauder
importers (`SIGINTFlipper`) are independent implementations, written for this
project from published descriptions. No code from the projects below is
copied into this repository. They were read to confirm protocol facts (bit
orders, field layouts, constants and file formats), and the LoRa coding is
checked against test vectors computed from gr-lora_sdr's published transmit
chain.

| Reference | Used for | License of the reference |
|-----------|----------|--------------------------|
| J. Tapparel et al., "An Open-Source LoRa Physical Layer Prototype on GNU Radio", IEEE SPAWC 2020, and its implementation [gr-lora_sdr](https://github.com/tapparelj/gr-lora_sdr) | LoRa whitening, Hamming code, interleaver, Gray mapping, header and CRC | GPL-3.0 (code); paper |
| M. Knight and B. Seeber, "Decoding LoRa", GNU Radio Conference 2016 | LoRa coding chain | Paper |
| [Meshtastic firmware](https://github.com/meshtastic/firmware) and [protobufs](https://github.com/meshtastic/protobufs) | Packet header layout, presets, frequency slots, channel hash, default key, AES-CTR nonce, protobuf field numbers | GPL-3.0 |
| [ESP32 Marauder](https://github.com/justcallmekoko/ESP32Marauder) | pcap link type and serial output formats | MIT |
| FIPS 197 and NIST SP 800-38A | AES and counter-mode test vectors | Public domain (US government) |
| S. Franke, B. Somerville, J. Taylor, "The FT4 and FT8 Communication Protocols", QEX July/August 2020, and [ft8_lib](https://github.com/kgoba/ft8_lib) | FT8 and FT4 message packing, CRC, symbol layout, Gray map, Costas arrays, FT4's bit scrambling, GFSK shaping, long calls and call sign hashes (`SIGINTDecode/FT8`) | Paper; public domain (the programs published with it); MIT (ft8_lib) |
| International GNSS Service, RINEX 2.11, 3.04 and 4.00 | Observation file layout and carrier frequencies (`SIGINTIonosphere`) | Published specification |
| Y. Hatanaka, "A compression format and tools for GNSS observation data", 2008 | Compact RINEX (`SIGINTIonosphere`). The test files are synthetic data packed with Hatanaka's RNXCMP program; none of its code is included | Paper |
| RFC 1951 and RFC 1952 | DEFLATE and gzip (`SIGINTIonosphere/Gzip.swift`) | Published specifications |
| J. Taylor, WSPR documentation, and A. Talbot (G4JNT), "The WSPR Coding Process" | WSPR source coding, convolutional code polynomials, interleaver, sync vector (`SIGINTDecode/WSPR`) | Published descriptions |
| Recommendation ITU-R M.2034 | PSK31 character code and bit sense (`SIGINTDecode/PSK`) | Published specification |
| M. Greenman (ZL1BPU) and N. Porcino (IZ8BLY), [MFSK16 technical description](https://www.qsl.net/zl1bpu/MFSK/tech.htm) | MFSK16 character code, tones, Gray code, interleaver and code taps (`SIGINTDecode/MFSK`) | Published descriptions; only facts are used |

### Signal parameters in the signature library

The bundled signature library (`signatures-hf.json` and `signatures-othr.json` in
`SIGINTIdentify/Resources`) records published parameter values (frequency ranges, bandwidths, sweep and
pulse rates) with a source link for each signature. No text, images or
recordings are copied from these sources; descriptions are written for this
project.

| Source | Used for | License of the source |
|--------|----------|-----------------------|
| [Signal Identification Wiki](https://www.sigidwiki.com/) (pages linked in each signature) | OTH radar, ionosonde, CODAR, SuperDARN and HFDL parameter values | No license stated; only facts are used |
| IARU Region 1 Intruder Watch, W. Hadel (DK2OM), D. L. Wilson (UDXF), A. L. Saverino's thesis, a University of Adelaide thesis, FAS and others, linked in each radar's entry | Over-the-horizon radar parameter values | Facts only |
| UMass Lowell Center for Atmospheric Research, [Digisonde Portable Sounder](https://ulcar.uml.edu/DPS.htm) | Digisonde pulse width and pulse rates | Facts only |
| [ZL1BPU, Chirp Sounding](https://www.qsl.net/zl1bpu/IONO/chirps.htm) | Chirp sounder sweep rate | Facts only |
| FCC 47 CFR 2.106 and ITU Radio Regulations (Article 5, Appendix 27) | Allocation table extract, band limits | Public domain (US government) / facts |

### Test values computed with other tools

| Tool | Used for | License of the tool |
|------|----------|---------------------|
| [Skyfield](https://rhodesmill.org/skyfield/) (Brandon Rhodes) | Expected azimuth, elevation, range, range rate and pass times in `SIGINTOrbitTests/GeometryAndPassTests.swift`, computed once by hand; no code copied | MIT |

Code from gr-lora_sdr, rxx_lora, the Meshtastic firmware or any other GPL
project must not be added, as CONTRIBUTING.md explains.

## Not included

These components are used by open-SIGINT-station but are **never** committed to this
repository. Users install them separately.

| Component | Why it is not included | How to get it |
|-----------|------------------------|---------------|
| SDRplay API | Proprietary license | Download from sdrplay.com and install it; open-SIGINT-station loads it at run time |
| libhackrf (Great Scott Gadgets) | Installed system library, not vendored. BSD-3-Clause. `CHackRFShim` repeats the receive-call declarations and the `hackrf_transfer` and device-list layouts from libhackrf's public `hackrf.h` (interface facts only) | `brew install hackrf`; open-SIGINT-station loads it at run time |
| [nrsc5](https://github.com/theori-io/nrsc5) (HD Radio) | GPL-3.0-or-later. Run as a separate program; no code from it is in the app | Install it with the steps in the HD Radio tab |
| [DSD-neo](https://github.com/arancormonk/dsd-neo) and similar decoders | GPL-3.0-or-later. Separate programs that the user starts; the app only sends them a channel over a local connection | From its publisher |

## Under the GPL

`Tools/wireshark/oss_bits.lua` runs inside Wireshark, and `Tools/sync_oracle.py`
loads GNU Radio to make test values. Both were written for this project and
stay under the [GNU GPL version 3](LICENSES/GPL-3.0-or-later.txt) or later. The
app does not use either.

## Adding a component

When you add third-party code, add a row to the first table in the same pull
request, keep the component's license file next to its code, add it to
`Tools/app_notices.py` and run that, and check that
its license allows both noncommercial and paid versions (see CONTRIBUTING.md).
