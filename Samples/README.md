# Sample recordings

Only synthetic recordings made by `Tools/make_test_signal.py` or
`Tools/sigint-synth` are committed here. Real recordings can reveal where and when they were made, so the
privacy check rejects them (see "Privacy" in CONTRIBUTING.md). Synthetic
samples are git-ignored like all IQ files, so add one deliberately with
`git add -f`. Small curated samples will be added for v1 (D-03).

## Make a synthetic recording

```
python3 Tools/make_test_signal.py --out Samples/synthetic_scene --seconds 2
```

This writes a 1 MS/s scene centered on 10 MHz with a tone, a linear FM sweep,
a pulsed carrier and noise. The exact parameters of each signal are in the
recording's annotations, so it doubles as a measurement test.

## Synthetic scenes with ground truth

`Tools/sigint-synth` (Swift, needs the Swift toolchain) writes richer,
deterministic scenes for testing detection and measurement:

```
Tools/sigint-synth --list-presets
Tools/sigint-synth --preset radar --out Samples/synthetic_radar --truth-json Samples/synthetic_radar.truth.json
```

| Preset | What it holds |
|--------|---------------|
| `basic` | The same scene as `make_test_signal.py` |
| `radar` | Pulsed radars with constant, stagger, jitter and dwell-and-switch PRIs; circular scan, LFM chirp and Barker-13 pulses |
| `oth` | HF FMCW sweeps at 43 and 86 sweeps per second, a triangle sweep and AM |
| `lora` | LoRa packets at SF7 and SF9, 125 kHz |
| `mesh` | Meshtastic packets on LongFast at 906.875 MHz from two synthetic nodes, decodable with the default channel key |
| `comms` | CW, keyed CW, AM and FM |
| `chirps` | HF at 500 kS/s around 10 MHz: chirp sounders at 100, 50 and 80 kHz/s among AM and CW, for the [chirp finder](../Docs/chirp-finder.md) (84 MB) |
| `sband` | 20 MS/s at 2.9 GHz: ASR-9 class airport radar on two carriers, NEXRAD, S-band marine radar ([sources](../Docs/radar-test-scenes.md)) |
| `sband-clipped` | The airport radar through an 8-bit HackRF One receiver model, main beam clipped |
| `cband` | 20 MS/s at 5.62 GHz: TDWR and a TV-station type weather radar |
| `altimeter` | An FMCW radio altimeter at 4.3 GHz, heard only where its 132.8 MHz sweep crosses the HackRF's passband |

Signal levels are set in dBFS or as an SNR against the scene's noise. The
SNR is measured across the whole sample bandwidth, so the SNR in a narrow
FFT bin is higher by the processing gain.

To make your own scene, print a preset as JSON, edit it and render it:

```
Tools/sigint-synth --preset radar --print-scene > my_scene.json
Tools/sigint-synth --scene my_scene.json --out Samples/synthetic_mine
```

The recording's metadata stores the scene (`oss:scene`), one annotation per
emitter with its full truth (`oss:truth`), and one annotation per pulse and
per LoRa packet. The same seed always gives the same samples. The emitter
types, their parameters and the conventions (TOA at the 50% point of the
leading edge, PW between 50% points, 10-90% rise times) are documented in
`Packages/OpenSIGINTKit/Sources/SIGINTSynthesis`.

## Public SigMF recordings

Public SigMF recordings are available from, among others, the
[IQEngine](https://iqengine.org) project and the
[SigMF](https://github.com/sigmf/SigMF) community. Download a matching
`.sigmf-meta` and `.sigmf-data` pair into the same folder and open either file.
SigMF archives (`.sigmf` tar files) must be extracted first for now.

Keep downloaded recordings outside the repository, or in `Recordings/`,
which is git-ignored.
