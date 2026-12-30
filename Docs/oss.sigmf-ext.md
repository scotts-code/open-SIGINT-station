# The `oss` SigMF Extension Namespace v0.1.0

This document defines the `oss` extension namespace for the
[Signal Metadata Format (SigMF)](https://github.com/sigmf/SigMF)
specification. It holds what open-SIGINT-station writes in its recordings
that neither SigMF's core fields nor its published extensions cover: receiver
and antenna profiles, calibration, hand-checked radar labels, and the ground
truth of synthetic signals.

Every field is optional, and recordings declare the extension with
`"optional": true`, so any SigMF reader can ignore it. The prefix stays `oss`
even if the application is renamed, so that old recordings stay readable.

The names and units of measured characteristics are in the
[signal characteristics format](signal-characteristics-format.md).

## 1 Global

The `oss` extension adds the following fields to the `global` SigMF object:

|name|required|type|description|
|----|--------|----|-----------|
|`receiver_profile`|false|object|What the receiver can do: ranges, filters, accuracy. The serial number is left out unless the user asks for it|
|`receiver_settings`|false|object|Sample rate, center frequency, gain and input at the start of the recording|
|`antenna_profile`|false|object|The antenna. Its site is left out unless the user asks for it|
|`signal_chain`|false|object|Components between the antenna and the receiver, such as cables, filters and amplifiers|
|`frequency_reference`|false|object|Clock, lock state and frequency correction|
|`level_calibration`|false|object|dBFS to dBm against frequency, how it was made, and its uncertainty|
|`saved_band_lower_hz`|false|double|Lower limit, hertz, of the band a region cut from a wider capture really holds. Outside it there is only what the filter left|
|`saved_band_upper_hz`|false|double|Its upper limit. Regions saved before these two fields give the width in `core:description`, around `core:frequency`|
|`synthetic`|false|bool|`true` when the samples were generated, not received|
|`seed`|false|int|Random seed of a synthetic recording|
|`scene`|false|object|The full description a synthetic recording was made from|
|`noise_power_dbfs`|false|double|Noise power of a synthetic recording, dBFS|
|`receiver_model`|false|object|The simulated receiver of a synthetic recording|

The profile, settings, chain, reference and calibration objects are the
application's own records written as JSON. Readers should skip fields they
don't know, since later versions add some.

## 2 Captures

The `oss` extension adds the following fields to `captures` segment objects:

|name|required|type|description|
|----|--------|----|-----------|
|`dropped_samples`|false|int|Samples the receiver dropped just before this segment. They are missing from the file, not filled with zeros|
|`receiver_settings`|false|object|As in Global, from this segment on|
|`antenna_profile`|false|object|As in Global, from this segment on|

## 3 Annotations

The `oss` extension adds the following fields to `annotations` segment objects.

### 3.1 Radar labels

|name|required|type|description|
|----|--------|----|-----------|
|`radar_emitter`|false|[radar_emitter](#311-the-radar_emitter-object)|A radar emitter labeled by hand, over its first to last pulse|
|`radar_pulse`|false|[radar_pulse](#312-the-radar_pulse-object)|One labeled pulse|

#### 3.1.1 The `radar_emitter` object

|name|required|type|description|
|----|--------|----|-----------|
|`id`|true|int|The emitter's number in this recording|
|`kind`|true|string|`pulsed` or `swept`|
|`confirmed`|true|bool|The user checked this emitter|
|`pulse_count`|true|int|Labeled pulses, without rejected ones|
|`intrapulse`|false|string|Modulation on pulse, such as `Barker-13`|
|`mean_pri_s`|false|double|Mean time between its pulses, seconds|

#### 3.1.2 The `radar_pulse` object

|name|required|type|description|
|----|--------|----|-----------|
|`id`|true|int|The pulse's number in this recording|
|`emitter`|true|int|The `id` of its `radar_emitter`|
|`toa_s`|true|double|Leading edge at 50% amplitude, seconds from the first sample of the recording|
|`pw_s`|true|double|Pulse width between the 50% amplitude points, seconds|
|`frequency_hz`|true|double|Carrier, hertz|
|`amplitude_dbfs`|false|double|Pulse-top level, dBFS|
|`state`|true|string|`detected`, `confirmed`, `added` (by hand), or `rejected` (not a pulse)|

### 3.2 Synthetic ground truth

|name|required|type|description|
|----|--------|----|-----------|
|`emitter`|false|string|The synthetic emitter's id in `scene`|
|`truth`|false|object|The emitter's exact parameters|
|`pulse_index`|false|int|The pulse's number within its emitter|
|`toa_s`|false|double|True arrival time, seconds from the first sample|
|`pulse_width_s`|false|double|True pulse width, seconds|
|`amplitude_dbfs`|false|double|True pulse-top level, dBFS|
|`burst_index`|false|int|The burst's or packet copy's number within its emitter|
|`packet_index`|false|int|The packet's number within its emitter|
|`copy_index`|false|int|Which copy of a repeated packet this is|
|`bits`|false|string|The packet's frame bits, as `0` and `1`|
|`payload_hex`|false|string|The packet's payload, in hexadecimal|

## 4 Collection

`oss` does not extend Collection.

## 5 Example

```json
{
  "global": {
    "core:datatype": "cf32_le",
    "core:sample_rate": 2000000,
    "core:version": "1.2.0",
    "core:extensions": [ { "name": "oss", "version": "0.1.0", "optional": true } ]
  },
  "captures": [
    { "core:sample_start": 0, "core:frequency": 1030000000 },
    { "core:sample_start": 500000, "core:frequency": 1030000000, "oss:dropped_samples": 4096 }
  ],
  "annotations": [
    {
      "core:sample_start": 2000,
      "core:sample_count": 40,
      "core:label": "Emitter 1 pulse",
      "oss:radar_pulse": { "id": 1, "emitter": 1, "toa_s": 0.001, "pw_s": 0.00002,
                           "frequency_hz": 1030000000, "amplitude_dbfs": -22.5, "state": "confirmed" }
    }
  ]
}
```
