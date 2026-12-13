# Radar test scenes from 2 to 6 GHz

Synthetic scenes for the radars a HackRF One can hear between 2 and 6 GHz,
so the radar work can be scored before it goes on the air. They follow the
plan in the [radar review](radar-toolbox-assessment.md#synthetic-scenes-and-identification-data-these-bands-need).

Everything here is synthetic: the parameters are typical of each radar
class, from the published sources below, not copies of any one site's
settings. Where a figure is an assumption, the table says so.

## Presets

All at 20 MS/s (the HackRF One's highest rate), with noise at -40 dBFS
across the band, about one step of an 8-bit ADC.

| Preset | Center | What it holds |
|--------|--------|---------------|
| `sband` | 2.900 GHz | ASR-9 class airport radar on two diversity carriers (2.893 and 2.899 GHz), NEXRAD at 2.903 GHz, marine radar (50 ns pulses) at 2.905 GHz. Ideal receiver. |
| `sband-clipped` | 2.900 GHz | The airport radar alone through the HackRF receiver model (8 bits, 15 MHz passband), main beam 6 dB over full scale, plus an illustrative -45 dBFS DC spike. |
| `cband` | 5.620 GHz | TDWR at 5.615 GHz and a TV-station type C-band weather radar at 5.626 GHz. Ideal receiver. |
| `altimeter` | 4.300 GHz | FMCW radio altimeter, 132.8 MHz triangle sweep, through the HackRF receiver model: only the slices that cross the 15 MHz passband are heard. |

Each pulsed radar's main beam passes the receiver within the default first
second, so the default scene shows every beam once. Scans take seconds,
so `--duration 30` shows several rotations; at 20 MS/s that is 4.8 GB of
`cf32` samples, so make sure there is room. A whole NEXRAD volume (about
4.6 minutes) can't be one 20 MS/s scene (the limit is 2^31 samples); build
it at 2 MS/s from the `MicrowaveRadars.nexrad` builder instead.

```
Tools/sigint-synth --preset sband --out Samples/synthetic_sband --truth-json Samples/synthetic_sband.truth.json
Tools/sigint-synth --preset sband-clipped --duration 0.5 --out /tmp/sband_clipped
```

In code, `MicrowaveRadars` has one builder per radar (`asr`, `nexrad`,
`marineS`, `tdwr`, `cbandWeather`, `radioAltimeter`), each taking the time
of a main-beam pass, so a test can put one beam pass in a short scene.

## Parameters and sources

| Radar | Parameter | Value used | Source |
|-------|-----------|-----------|--------|
| ASR-9 class | Band | 2.7 to 2.9 GHz | [NTIA compendium, 2700-2900 MHz](https://www.ntia.gov/files/ntia/publications/compendium/2700.00-2900.00_01MAY15.pdf); [ASR-9 (Wikipedia)](https://en.wikipedia.org/wiki/ASR-9) |
| | Pulse width | 1.0 µs | ASR-9 (Wikipedia), citing Taylor, "Design of a New Airport Surveillance Radar (ASR-9)", Proc. IEEE 73(2), 1985 |
| | PRF | 10-pulse CPI at the high PRF, 8-pulse CPI at the low PRF, ratio 9:7, about 1 kHz: here 1,111 and 864 Hz | [MIT Lincoln Laboratory Journal 7(2), the ASR-9 processor](https://archive.ll.mit.edu/publications/journal/pdf/vol07_no2/7.2.12.asr9processor.pdf) |
| | Fill pulses | Left out (the real radar pads CPI pairs onto 256 fixed azimuths per rotation) | same |
| | Rotation | 12.5 rpm (4.8 s) | ASR-9 (Wikipedia) |
| | Beamwidth | 1.4° azimuth, so 18.7 ms illumination | ASR-9 (Wikipedia) |
| | Diversity | Operational plus reserve frequency (NTIA compendium); the second carrier 6 MHz away and 3 µs later is an **assumption** | NTIA compendium |
| | Edges, sidelobes | 0.1 µs rise and fall, -25 dB sidelobes: **assumptions** | |
| NEXRAD (WSR-88D) | Band | 2.7 to 3.0 GHz | [ROC, NEXRAD Technical Information](https://roc.noaa.gov/public-documents/wsr88d/NEXRAD-Technical-Information.pdf) |
| | Pulse width | 1.57 µs (short pulse, published 1.52 to 1.62 µs) | ROC |
| | PRF | 322 Hz surveillance, 1,014 Hz Doppler: chosen inside the published short-pulse range of 318 to 1,304 Hz | ROC |
| | Beamwidth | 0.925° | ROC |
| | Volume | VCP 212: 14 elevations from 0.5° to 19.5°, about 4.6 minutes | ROC |
| | Split cuts | The three lowest elevations as a surveillance rotation then a Doppler rotation: a simplification of the real pattern | |
| | Rotation | 20 s surveillance, 16 s Doppler, 15.4 s higher cuts (18 to 23°/s, inside the published typical 5 to 30°/s) | ROC |
| | Level by elevation | -12 (Δe / 0.925)² dB, floored at -30 dB falling to -35 dB: **illustrative** | |
| S-band marine | Band | 2.9 to 3.1 GHz | [ITU-R M.1313-1](https://www.itu.int/dms_pubrec/itu-r/rec/m/R-REC-M.1313-1-200005-W!!PDF-E.pdf), Table 2 (IMO and fishing) |
| | Short range | 50 ns at 3 kHz (published 0.05 to 1.2 µs, 375 to 4,000 Hz, the highest PRF with the shortest pulse) | M.1313 |
| | Medium range | 0.3 µs at 1.5 kHz: inside the published ranges, pairing **assumed** | M.1313 |
| | Rotation, beam | 24 rpm, 2° (published 20 to 60 rpm, 1 to 4°) | M.1313 |
| TDWR | Band | 5.60 to 5.65 GHz | [NTIA compendium, 5570-5650 MHz](https://www.ntia.gov/files/ntia/publications/compendium/5570.00-5650.00_1Feb2017.pdf) |
| | Pulse, PRF | 1.1 µs at 2,000 pulses per second | NTIA compendium, Table 3, radar 3 |
| | Beamwidth | 0.5° | [TDWR (Wikipedia)](https://en.wikipedia.org/wiki/TDWR), citing the NWS TDWR-SPG page |
| | Rotation | 20 s, one elevation only: **assumption and simplification** | |
| C-band weather (TV-station type) | Pulse, PRF | 2 µs at 900 Hz, inside the published 0.8 to 5 µs and 250 to 1,200 pulses per second | NTIA compendium, Table 3, radar 6 |
| | Beam, rotation | 1°, 12 s: **assumptions** | |
| Radio altimeter | Type A2 | FMCW, 132.8 MHz sweep, 150 Hz repetition, centered on 4.3 GHz; triangle sweep | [ITU-R M.2059-0](https://www.itu.int/dms_pubrec/itu-r/rec/m/R-REC-M.2059-0-201402-I!!PDF-E.pdf), Table 1 and text |

No intrapulse codes were added: none of these radars uses one (the
magnetron and klystron radars send plain pulses; the altimeter is FMCW).
Solid-state replacements (for example ASR-11's long pulse, newer marine
radars) do use pulse compression; their published figures are too thin to
model yet.

## Receiver model

`SynthScene.receiver` imitates an imperfect receiver, applied after the
emitters and noise are summed:

* `adcBits`: rounds I and Q to steps of 2^-(bits-1) and holds them to the
  codes an ADC can output. For 8 bits that is -128 to +127 over 128, as in
  the HackRF's signed 8-bit samples.
* `clipLevel`: full scale (default 1).
* `passbandHz`: the analog filter. A sweep wider than the passband is
  rendered only while it crosses it, with a 5% linear skirt at each edge.
* `dcOffsetDBFS`: a constant DC offset, the center spike of a zero-IF
  receiver.

`ReceiverModel.hackRFOne(sampleRate:)` matches the `hackrfOne` receiver
profile (8 bits, passband 75% of the sample rate, as libhackrf sets its
baseband filter). It has no DC offset, because the size of a HackRF's spike
depends on the unit, gains and tuning and isn't published; the
`sband-clipped` preset's -45 dBFS is illustrative.

The ground truth still describes the signals as sent. New truth fields:

* `PulseTruth.clipped`: the pulse's own amplitude, with scan gain, reaches
  full scale. Noise and overlapping signals can clip a pulse marked false.
* `RenderedScene.clippedValueCount`: I or Q values the ADC clipped.
* `GroundTruth.receiver` and `quantizationNoiseDBFS` (step² / 6, about
  -48.9 dBFS at 8 bits), which `noisePowerDBFS` does not include.
* `ScanTruth.peakLevelsDB` and `cuts`, and `PulseTruth.cut`, for volume
  scans (`ScanKind.elevationCuts`).
* `SweepTruth.observedLowerHz`, `observedUpperHz` and `crossingDuration`
  for a sweep wider than the passband (at the skirts' 50% points).

Not modeled yet: a clock error in ppm (the frequency and timing error of a
receiver without a GPS reference), and writing `cs8` files the way a
HackRF does (scenes are written as `cf32`, holding the quantized values).

## Scoring

`MicrowaveScoringTests` (in `SIGINTDetectTests`) runs the whole pipeline on
one beam pass per radar at 20 MS/s and checks each measurement against the
truth within 3 standard uncertainties, as `GeneratorScoringTests` does.
Scan periods are scored from the truth's pulse amplitudes (with 0.5 dB of
amplitude noise, keeping pulses 10 dB over the noise) over several
rotations, because 20 MS/s can't hold seconds of scan in a test.

Results on the first run (Linux, Swift 6.4):

| Radar | Carrier | Pulse width | PRI | Scan period, illumination |
|-------|---------|-------------|-----|---------------------------|
| ASR-9 class, both carriers | pass | pass | both dwells pass | pass |
| ASR-9 class, clipped (8-bit) | printed (-2.9 σ) | printed (+1.2 σ) | both dwells pass | |
| NEXRAD, surveillance cut | pass | pass | pass | gap: period reads 36 s (one surveillance plus one Doppler rotation) |
| Marine, 0.3 µs | pass | pass | pass | printed: period at -3.5 σ (see below) |
| Marine, 50 ns | gap: not detected | gap | gap | |
| TDWR | pass | pass | pass | pass |
| Altimeter slices | | crossing time at -13.7 σ (printed) | crossing interval passes (printed) | chirp rate passes (printed) |

What the gaps say the radar work needs:

* **Diversity pulses close in time.** With the second ASR carrier 6 MHz
  away and 3 µs after the first (the builder's default, used by the `sband`
  preset), the pipeline reported one impulsive and one pulsed emission
  instead of two pulsed ones. With 50 µs between them (the test)
  both carriers measure correctly. Pulses on two carriers that nearly
  coincide need to stay separate.
* **One-sample pulses.** A 50 ns marine pulse at 20 MS/s is not detected at
  30 dB SNR. The review expected an "at most" width; the detector needs to
  keep pulses that short.
* **Clipping.** The strongest clipped pulses measure about 3 dBFS instead
  of the true 6, and nothing in the report says so. The radar workspace
  thread is adding clipping marks to the pulse descriptors; once both are
  in, score `PulseDescriptor.clipped` against `PulseTruth.clipped`.
* **Volume scans.** The scan analyzer expects one rotation period; a NEXRAD
  volume changes period and level from cut to cut.
* **Narrow beams with visible sidelobes.** A strong marine radar whose
  sidelobes stay above the noise is called "steady": the main beam is
  under 1% of the time, so the 5th to 95th percentile amplitude spread is
  only the sidelobes.
* **Scan period uncertainty from few short hits.** The marine scan period
  came out 0.14 ms from truth with 0.04 ms claimed, from four hits. Check
  over several seeds before calling it a bug.
* **Sweeps wider than the capture.** The altimeter is measured as a pulsed
  emitter whose pulses are chirps: the chirp rate and the crossing
  interval (half the sweep period) are right, which is enough to identify
  it, but the report doesn't say it is a sweep, and the crossing time is
  about 1.6 µs short of truth with an uncertainty of 0.12 µs.
