# Signal characteristics format

How the app writes down what it measured about a signal, for people who read
its files in other programs. One dictionary of characteristics is used by
every record, so pulse width has the same name, unit and definition
everywhere.

| Record | Describes | File |
|---|---|---|
| Recording | Raw samples, receiver, antenna, calibration | SigMF, with the fields in [oss.sigmf-ext.md](oss.sigmf-ext.md) |
| Pulse | One pulse, as a pulse descriptor word (PDW) | Pulse table: CSV with a JSON file beside it |
| Observation | One signal, seen once, with everything measured about it | JSON |
| Signal type | A kind of signal, as allowed ranges | The signature library ([identification](phase4-identification.md)), which does not use these names yet |

An observation says "this measured 1.02 ± 0.01 µs". A signal type says
"anything from 0.9 to 1.1 µs fits". They stay separate records.

No public standard fixes the layout of a PDW, so the tables below follow
common practice and state each definition exactly. Bandwidth follows
[ITU-R SM.443](https://www.itu.int/rec/R-REC-SM.443/en).

## The dictionary

Values are in base units (Hz, s, dB). The code is
`SIGINTMeasure/SignalCharacteristic.swift`, and a test compares it with this
table.

| Name | Unit | Definition | Status |
|---|---|---|---|
| `center_frequency` | Hz | Carrier, or the center of the occupied band if there is no carrier | measured |
| `frequency_drift` | Hz/s | Slope of the carrier frequency over the observation | planned |
| `occupied_bandwidth` | Hz | Holds 99% of the power, with 0.5% left out on each side (ITU-R SM.443) | measured |
| `bandwidth_3db` | Hz | Between the outermost points 3 dB below the spectrum's peak | measured |
| `bandwidth_26db` | Hz | Between the outermost points 26 dB below the spectrum's peak | measured |
| `power` | dBFS | Mean power while on (for pulses, the median pulse-top power) | measured |
| `peak_power` | dBFS | Highest power while on | planned |
| `snr` | dB | Power while on over the noise in the bandwidth it was measured in | measured |
| `duration` | s | On time of one transmission | measured |
| `modulation` | name | Modulation, under the SigMF signal extension's names where they exist | measured |
| `modulation_order` | 1 | Number of tones or phase states | measured |
| `symbol_rate` | 1/s | Symbols, or chips, per second | measured |
| `tone_spacing` | Hz | Between adjacent FSK tones | planned |
| `peak_deviation` | Hz | Greatest FM swing from the carrier | planned |
| `burst_period` | s | Start to start of repeating bursts | measured |
| `pulse_width` | s | Between the 50% points of the pulse-top amplitude (-6 dB, not -3 dB) | measured |
| `rise_time` | s | From 10% to 90% of the pulse-top amplitude | measured |
| `fall_time` | s | From 90% to 10% of the pulse-top amplitude | measured |
| `pri` | s | Pulse repetition interval: mean time between leading edges | measured |
| `pri_pattern` | name | How the pulse repetition interval changes from pulse to pulse | measured |
| `intrapulse` | name | Modulation inside each pulse | measured |
| `chirp_rate` | Hz/s | Slope of the frequency inside a pulse; negative is downward | measured |
| `sweep_span` | Hz | Highest minus lowest frequency of a sweep | measured |
| `sweep_rate` | Hz/s | Slope of a sweep; negative is downward (magnitude only for a triangle) | measured |
| `sweep_repetition_frequency` | Hz | Sweeps per second | measured |
| `scan_type` | name | How the beam moves past the receiver, from pulse level over time | measured |
| `scan_period` | s | Time for one scan of the beam | measured |
| `bearing` | deg | Direction the signal came from, clockwise from true north | reserved |
| `polarization` | name | Polarization of the received wave, not of the receiving antenna | reserved |

**measured**: the app measures it. **planned**: the name is defined, but no
measurement fills it in yet. **reserved**: it needs hardware the app doesn't
support.

Pulse repetition frequency, duty cycle and C/N₀ are missing on purpose. They
follow from other values (1 / `pri`, `pulse_width` / `pri`, and `snr` with
its bandwidth), so storing them would let a file contradict itself.

### Rules

* A name never changes its meaning. A new definition gets a new name.
* A number always comes with its standard uncertainty (k = 1), its unit, and
  whether it is an estimate or a limit.
* A characteristic that was tried and not measured says why. One that was
  not tried is left out. Neither is ever written as null or 0.

## Observation

One JSON object per signal. An exported file holds an array of them. The
values here are made up:

```json
{
  "format": "oss-observation",
  "version": 1,
  "id": "6f1c2a52-0d0e-4c1b-9a55-3f6f0c1e7a10",
  "recording": { "file": "example.sigmf-meta", "sample_start": 102400, "sample_count": 4000000 },
  "start": { "utc_s": 1782400000, "fraction_s": 0.25, "u_s": 0.02, "source": "hostClock" },
  "observed_s": 2.0,
  "family": "pulsed",
  "emitter_id": 1,
  "pulse_count": 1905,
  "characteristics": {
    "center_frequency": { "value": 2804456789, "u": 120, "unit": "Hz", "bound": "estimate" },
    "pulse_width": { "value": 1.02e-6, "u": 1e-8, "unit": "s", "bound": "estimate" },
    "pri_pattern": { "value": "stagger", "levels_s": [0.001, 0.0011] },
    "scan_period": { "not_measured": "needs at least three scans, saw 2" }
  }
}
```

| Field | Meaning |
|---|---|
| `id` | Identifies this observation. Exporting the same analysis twice gives the same id |
| `recording` | The SigMF file and samples it was measured in. Gives the whole file when playback looped over its end. Left out for live signals |
| `start` | When the signal was first seen (see [Time](#time)). Left out when unknown |
| `observed_s` | From the first to the last sight of the signal |
| `family` | Shape alone: `continuous`, `pulsed`, `burst`, `swept`, `impulsive` or `unknown` |
| `emitter_id` | The emitter's number in the pulse table written with it |
| `pulse_count`, `clipped_pulse_count` | Pulses measured, and how many reached full scale |
| `possible_spur` | `true` when the receiver's profile lists a spur at this frequency |
| `notes` | Plain-language remarks about the measurement |

Each characteristic takes one of three forms:

* **A number**: `value`, `u` (one standard uncertainty, in the same unit),
  `unit`, and `bound`: `estimate`, `atMost` (the true value is no higher) or
  `atLeast` (no lower).
* **A name**: `value` is text.
* **Not measured**: `not_measured` holds the reason.

Some carry further values:

| Characteristic | Values of `value` | Further fields |
|---|---|---|
| `power` | | `dbm`, `dbm_u_db` and `reference_plane` when a level calibration applies. `value` stays in dBFS |
| `pri_pattern` | `constant`, `jitter`, `stagger`, `dwell-switch`, `sliding`, `irregular` | `jitter_percent` (± half-range); `levels_s`, `levels_u_s`, `frame_period_s`; `dwells` (each with `pri_s`, `pri_u_s`, `pulses`); `slide_s_per_pulse` |
| `intrapulse` | `unmodulated`, `linear-fm`, `phase-code`, `frequency-hopping`, `unknown` | `name` (such as Barker-13), `code`, `code_order`, `phases_reversed`, `chips`, `chip_width_s`, `chirp_hz_per_s`, `hop_frequencies_hz`, `hop_sequence`, `costas`, `fit` (0 to 1), `close` (other models that fit almost as well), `pulses_analyzed`, `pulses_agreeing` |
| `scan_type` | `steady`, `circular`, `sector`, `conical`, `volume` | `beam_hits`, `illumination_time_s` (3 dB), `modulation_depth_db` |
| `sweep_rate` | | `shape`: `sawtooth`, `triangle` or `single` |

A field with `_u_` before its unit is the standard uncertainty of the field
beside it. An `intrapulse` of `unknown` means the pulse is modulated but
fits none of the models tested, which differs from not being measured.

A reader should skip characteristics and fields it doesn't know. New ones can
appear within version 1; a change of meaning gets a new version.

## Pulse table

One CSV row for every pulse found, in time order. A blank field means not
measured or not checked, never zero.

| Column | Meaning |
|---|---|
| `pulse_id` | From 1, in time order |
| `emitter_id` | The emitter the pulse was sorted into. Blank when it joined none: noise, an image, or a pulse cut by the end of the data |
| `toa_s` | Time of arrival: the leading edge at 50% amplitude, in seconds from the table's start |
| `pw_s` | Pulse width between the 50% amplitude points |
| `rise_s`, `fall_s` | 10% to 90%, and 90% to 10% |
| `freq_hz` | Carrier |
| `level_dbfs`, `level_dbm` | Pulse-top level. dBm only with a level calibration |
| `snr_db` | Pulse-top power over the noise in the measured channel |
| `mop` | Modulation on pulse, such as LFM or Barker-13. Only up to 12 pulses per emitter are examined; the emitter's verdict is in its observation |
| `chirp_hz_per_s` | Slope of the frequency inside the pulse. Blank when the pulse is too short to fit one |
| `freq_residual_hz` | Scatter of the frequency about that slope |
| `toa_u_s`, `pw_u_s`, `freq_u_hz`, `level_u_db` | One standard uncertainty each. `level_u_db` covers noise only, not the calibration |
| `interval_s` | Time since the same emitter's previous pulse |
| `clipped` | 1 when the pulse reached full scale, so its level is a lower bound; 0 when not |
| `truncated` | 1 when the start or end of the data cut the pulse, so its width is not the true one; 0 when not |
| `bearing_deg`, `bearing_u_deg` | Reserved for direction finding |

`interval_s` is not the PRI: it is twice the PRI after a missed pulse, and
long between the beam hits of a scanning radar.

Pulse width is measured at half **amplitude**, which is -6 dB. Some equipment
uses half **power** (-3 dB), which gives a slightly narrower pulse when the
edges are slow.

The JSON file beside it has the same name and says what the rows leave open:

| Field | Meaning |
|---|---|
| `format`, `version` | `oss-pulse-table`, 1 |
| `table`, `columns` | The CSV's file name and its columns |
| `start` | The time of `toa_s` = 0. Left out when unknown |
| `sample_rate_hz` | Of the analyzed signal |
| `freq_reference` | `absolute`, or `capture center` when the radio frequency was unknown and `freq_hz` counts from the center |
| `receiver` | Model only. Serial numbers are never exported |
| `recording` | As in an observation |
| `level_dbm_plane`, `level_calibration_u_db` | Where dBm is referred to (`antennaTerminals` or `receiverInput`) and the calibration's standard uncertainty |
| `pulse_width_definition`, `rise_fall_definition` | The definitions above, in words |
| `notes` | Remarks about the analysis |

## Time

A start time is whole seconds since 1970 (`utc_s`) plus a fraction
(`fraction_s`). A single double for both only steps by about 0.24 µs, which
is too coarse for pulses.

`u_s` is the standard uncertainty of the clock time, and `source` says where
it comes from: `hostClock`, `ntp`, `gpsPPS`, or `recording` (SigMF
`core:datetime`, taken as good to 1 s). It applies to the whole table
at once. Times between pulses are far more exact, as `toa_u_s` shows.

## Where it is used

**Analysis > Radar > Save Pulse Table and Reports** writes three files to the recordings
folder:

| File | Holds |
|---|---|
| `radar_<time>_<frequency>.csv` | The pulse table |
| `radar_<time>_<frequency>.json` | What the table's columns refer to |
| `radar_<time>_<frequency>.observations.json` | One observation per emitter |

These replace the earlier files, whose CSV had ten columns and whose JSON
used the code's internal names.

## Known gaps

* `snr` doesn't state the bandwidth it was measured in.
* `fall_time` is per pulse only, in the pulse table.
* `duration`, `modulation`, `modulation_order`, `symbol_rate` and
  `burst_period` are measured elsewhere in the app and not exported in this
  format yet.
* Level uncertainties at the antenna leave out the signal chain's own.
* Still to come: the signature library under these names, observations in
  SigMF annotations, and a database of pulses and observations.

## Code

| Where | What |
|---|---|
| `SIGINTMeasure/SignalCharacteristic.swift` | The dictionary, units and values |
| `SIGINTMeasure/SignalObservation.swift` | Observations, start times, and the mapping from `SignalReport` |
| `SIGINTMeasure/PulseTable.swift` | Columns, rows, per-pulse uncertainties and the JSON file |
| `SIGINTRadar/RadarExport.swift` | Both, from a radar analysis |
