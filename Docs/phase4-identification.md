# Identifying signals: how Phase 4 matching works

Phase 2 measures a signal's externals (frequency, bandwidth, sweep, pulse
and scan parameters), each with its uncertainty. Phase 4 adds a name, but
only on top of those measurements, never instead of them. The code is in
`Packages/OpenSIGINTKit/Sources/SIGINTIdentify`. It reads nothing but the
`SignalReport` from `SIGINTMeasure`, so every label can be traced back to
measured numbers, and "unidentified, here are its parameters" is a normal
result.

## What it does

For each measurement report, `Identifier.identify(_:)`:

1. looks up the band in the frequency allocation table, and the user's list
   of known local emitters (requirement F-07);
2. compares the report with every signature in the library, parameter by
   parameter, using the measurement uncertainty (F-08, A-07);
3. returns one of four results, with the full report attached (A-08):

| Result | Meaning |
|---|---|
| identified | exactly one signature matches |
| ambiguous | several match; the result names the parameters (or the unmeasured features, such as an intro tone) that would separate them |
| possible | nothing disagrees, but too little was measured, or measured too coarsely, to call it |
| unidentified | nothing fits; the report is kept in the `IdentificationLog` with every parameter |

## How one parameter is judged

A signature allows a set of values for a parameter: ranges (center
frequency 8 to 38 MHz) or nominal values with a tolerance (50 or 25 sweeps
per second, plus or minus 2%). The tolerance is the library's uncertainty
about its own figure, not the receiver's.

For a measured value `x` with standard uncertainty `u`, the deviation is
the distance from `x` to the nearest allowed interval, in units of `u`
(0 when inside). Then:

| Deviation | Outcome |
|---|---|
| up to 2 | consistent |
| 2 to 3 | marginal: neither confirms nor rules out |
| over 3 | inconsistent |

A value that is only a limit ("at most 1.2 kHz", when a bandwidth is under
two resolution bins) can rule a signature out but never confirms it.

A consistent value is **informative** only when its 95% interval (plus or
minus 2u) fits inside the allowed interval. A sweep span of 17 kHz plus or
minus 6 kHz agrees with a 16 kHz signature, but it would agree just as well
with a 20 kHz one, so it is not counted as support. This is how the
receiver's accuracy (from its profile) limits what can be identified.

## How a signature is judged

* **rejected** if any required parameter is inconsistent, or the signal
  family (continuous, pulsed, swept and so on) or the sweep shape or PRI
  pattern is not one the signature allows;
* **match** if every measured required parameter is consistent and
  informative, at least two numeric parameters (or all, if the signature
  has fewer) are informative, and at least half of the constrained numeric
  parameters were measured;
* **possible** otherwise.

A parameter can be marked optional (`"required": false`): if it disagrees,
it lowers the score but does not reject. The Kontayner's bandwidth is
optional because SigIDWiki notes that pulse splatter makes it hard to
measure.

The score shown with each candidate is the geometric mean of
`2 Phi(-deviation)` over the evaluated parameters: 1 when everything is
inside, about 0.05 for a parameter 2 sigma away. Candidates are ranked by
verdict, then number of informative parameters, then score.

## In the app

Draw a box on the waterfall and choose **Identify** in the selection bar (or
Analysis > Identify Selection). The inspector opens, measures every signal
in the box and compares each one with the library. **Measure** in an open
inspector does the same.

**Inspect** opens the same window without measuring.

The signals are listed one line each, strongest first, with the likely name,
center frequency, 99% width, power and SNR. Click a column heading to sort by
it, high to low, and again to turn the order round. Click a line to open its measurements
and matches; this also picks the signal on the plots, and clicking a colored
signal on the plots opens its line.

The noise is measured on the receiver's signal in the box and around it,
before the box is cut out: the cut-out's filter removes the noise outside
the box, and a floor taken there would be far too low. Carriers and other
signals that are always there are measured first, on their own, and anything
else has to rise above them as well as above the noise. So clicks do not hide
a carrier, and a station whose level swings stays one signal. A carrier's SNR
is taken in its own width, not in the wider channel it was measured in. Clicks as short as the box can show, at
irregular times, are listed as one "Impulse noise" line with no frequency.
Clicks at regular times stay a pulse train with its repetition interval.

**Sensitivity** sets how far a pulse must rise above the noise to be listed
(13 dB to start with, 10 to 30 dB). Moving it measures again, which can take
some seconds for a long box; the list says so while it works. Steady signals
are found either way. Patches too faint to measure are counted in the notes,
not listed.

A weak signal's edges sink into the noise, so its 99% width reads too narrow.
Below a peak of 26 dB in one bin the uncertainty says how much may be missing,
and the list shows "≈". Below 6 dB it shows "too weak". One or two brief sweeps
right beside a wide steady signal, no stronger than it, are taken as its own
modulation. Irregular clicks no stronger than the noise's own highest peaks are
not listed. The notes say when either happened.

An open line shows:

* a headline worded no more strongly than the result: "Likely" for a match,
  "Possibly" when too little was measured, "Impulse noise" for clicks, or
  "Unknown". A frequency alone never suggests a name;
* the ranked candidates, each opening to its evidence: what agrees, what
  disagrees, what was inconclusive and what was not measured. Fit is given
  as a count of confirmed values, because the score is not a probability;
* the closest signals ruled out, and why;
* an offer to turn on the live decoder when a candidate is FT8, FT4 or WSPR.
  A signature can name a decoder the app does not have (HFDL); those are
  not offered.

### Checking the waveform (ALE and MIL-STD-188-110A)

A voice, ALE and a serial tone modem are all 2 to 3 kHz wide, so frequency and
width alone say nothing about which it is. For such types the library names a
`recognizer`: when a signal fits one, the inspector checks the signal itself
right after measuring. Until that check confirms it, the type is never the
headline. The check looks only for the parts that are the same in every
transmission, so it works the same when the traffic is encrypted. Once ALE is
confirmed, its decoder also reads the station addresses, which are sent in the
clear ([decoders.md](decoders.md)). Messages are never read.

| Type | What is checked |
|---|---|
| ALE, second generation (MIL-STD-188-141 Appendix A, FED-STD-1045A) | eight tones 250 Hz apart, 125 a second, and every 49-bit word sent three times in a row |
| MIL-STD-188-110A serial tone modem (8-PSK, 2400 baud) | the preamble, and the known symbols between the data. At 75 bit/s, which has none, the four fixed spreading patterns |

The result is one of three, and the last is not a no:

* **Confirmed**, with what fitted and the upper sideband dial frequency. For the
  modem also the group of speeds: 2400 or 4800, 150 to 1200, or 75 bit/s
  (STANAG 4415 sends the same waveform as 75 bit/s);
* **Not** this type: strong enough, and the fixed parts are missing;
* **Can't tell**: the box is too short (0.8 s for ALE, 0.6 s for the modem) or
  narrower than the signal, the signal is too weak, or the noise is unknown.

Limits, from synthetic signals (SNR in 2500 Hz, 10 of each): in steady noise
both types were found every time from -6 dB. Over two fading paths 2 ms apart,
two ALE words needed 3 dB, six needed -3 dB, and the modem 0 dB. None of ten
other signals was taken for either, among them RTTY, other 8-tone and PSK
signals, a voice-like buzz and a PSK signal with known symbols of its own.
Repeating radar sweeps did fit the modem's pattern at first. So the pattern must
now also stand out from three made-up ones that no one sends.

Checked too on 100 public sample recordings from the Signal Identification Wiki
(sigidwiki.com; not in this repository): the one ALE recording and 13 of the
14 of 110A serial tone (one of them STANAG 4415) were recognized. The speed
fitted the file's name wherever it gives one. None of the other 85, among them
RTTY, PACTOR, HFDL, STANAG 4285 and 4529, Link 11 and third generation ALE,
was taken for either. In several, the sender's clock was off by up to 850
millionths, which hid the speed at first. So the known symbols are now also
tried with clocks up to 1000 millionths off.
Not handled: lower sideband modems, third generation ALE, the wider waveforms
of 110B and 110C, and frequency hopping.

The code is in `SIGINTDecode/Recognition`. A `SignalRecognizer` runs only
through `DecoderRegistry.recognize(_:in:)`, which checks the privacy policy
first, as for decoders.

### Trying a decoder

An FT8, FT4 or WSPR candidate has a **Try Decode** button. It cuts the signal out
of the raw capture again, searches only the protocol's own bandwidth around
the measured frequency, and reads up to one transmission either side of the
box, so a box over part of a transmission still works. The listening filter
is not touched. The privacy policy is checked first, as for every decode.

| Result | Judged from |
|---|---|
| Decoded | a message passed the decoder's own checks |
| Too short | less was captured than one transmission |
| Looks like it, too many errors | the sync pattern is clear, but nothing decoded |
| Too weak | no clear sync, and the SNR is under what the decoder needs |
| Probably not this protocol | enough signal, but no sync pattern |

Notes are added when the measured width does not fit the protocol or the
receiver was overloaded.

The **SNR** is the power integrated over the protocol's bandwidth, less the
noise, which is the median of a wider strip around it. It is given in
2500 Hz, the convention for these modes. The **bit error rate** is an
estimate: the share of received bits that differ from the decoded message.
Beside it is the rate that SNR alone should give, from the standard formula
for frequency-shift keying received without carrier phase in steady noise.
A much higher estimated rate points to interference, fading or mistuning.

When the capture's center frequency is not known, frequency is left out of
the comparison, because the measured values are only offsets. When no entry
in the library covers the measured frequency, the result says that instead
of implying that the signal is odd. That is the usual answer above HF until
the library grows.

## The signature library format

A library is a JSON file:

```json
{
  "format": "oss-signature-library",
  "version": 1,
  "name": "My signatures",
  "summary": "",
  "signatures": [
    {
      "id": "pluto-ii-oth",
      "name": "PLUTO II OTH radar",
      "category": "oth-radar",
      "summary": "UK over-the-horizon FMCW radar on Cyprus.",
      "families": ["swept"],
      "sweepShapes": ["sawtooth"],
      "constraints": [
        {"parameter": "centerFrequency", "ranges": [{"min": 8000000, "max": 38000000}]}
      ],
      "variants": [
        {"id": "20k", "name": "20 kHz, 50 or 25 sweeps/s", "constraints": [
          {"parameter": "sweepSpan", "values": [20000], "relativeTolerance": 0.1},
          {"parameter": "sweepRepetitionFrequency", "values": [50, 25], "relativeTolerance": 0.02}
        ]}
      ],
      "unmeasuredFeatures": ["often sends an unmodulated carrier before the sweeps start"],
      "sources": [{"title": "Signal Identification Wiki: PLUTO II OTH Radar",
                   "url": "https://www.sigidwiki.com/wiki/PLUTO_II_OTH_Radar",
                   "retrieved": "2026-12-09"}]
    }
  ]
}
```

All values are SI units: hertz, seconds, hertz per second. The parameters
are the externals Phase 2 measures:

| Parameter | Report field |
|---|---|
| `centerFrequency` | center frequency |
| `bandwidth3dB`, `bandwidth26dB`, `occupiedBandwidth` | x-dB and 99% bandwidths |
| `sweepSpan`, `sweepRate`, `sweepRepetitionFrequency` | sweep span (what signal guides call an FMCW radar's bandwidth), slope, sweeps per second |
| `pulseWidth`, `pri`, `prf`, `dutyCycle`, `intrapulseChirpRate` | pulse train |
| `scanPeriod` | antenna scan |

`variants` hold operating modes whose parameters go together; each
variant's constraints replace the base constraint on the same parameter,
and the best variant is reported. `unmeasuredFeatures` are things the
pipeline does not measure yet (an intro tone, a modulation type): they are
shown as things to check and never change the score. `decoder` names a
decoder that can go further once the signal is identified. `recognizer` names
the waveform check a signal needs before it is named.

`SignatureLibrary.merging(_:)` adds your own library to the bundled one; a
signature with the same `id` replaces the bundled one.

## The bundled library

`Resources/signatures-hf.json` covers the v1 focus (HF, including OTH
radar): PLUTO II, ROTHR, JORN, the 29B6 Kontayner and its sounder, CODAR,
Digisonde, chirp sounders, SuperDARN, WWV/WWVH, FT8, FT4, WSPR, HFDL, DRM,
AM broadcasting, ALE and MIL-STD-188-110A modems. CHU was removed after it left the air on 2026-06-22.
Radar figures come from the
[Signal Identification Wiki](https://www.sigidwiki.com/wiki/Category:Radar)
as read on 2026-12-09, one source link per signature. The wiki states no
content license, so only the parameter values are used (facts), never its
text. Where an entry widens a figure beyond the source, its `note` says so.

`Resources/signatures-vhf-up.json` adds 24 US signals from 88 MHz to 7 GHz:
broadcast FM and TV, aircraft voice, data and transponders, APRS, AIS, NOAA
Weather Radio, short-range devices, weather and data satellites, emergency
beacons, cell towers, Wi-Fi and S-band and L-band radars. They are matched
only on frequency, bandwidth, pulses and scan, so a match says "this fits",
not "nothing else could". Aircraft voice and ACARS bursts, for example, have
about the same width. Cell towers and Wi-Fi are named and measured, never
decoded. `SignatureLibrary.bundled()` joins both files.

## The allocation table

`Resources/allocations-us.json` is a simplified extract of the US table of
frequency allocations (FCC 47 CFR 2.106): amateur, broadcasting,
aeronautical and maritime mobile, standard frequency and time, oceanographic
radar and a few VHF and UHF bands that matter for monitoring (marine and
air band, radiosondes, 902-928 MHz). Fixed and mobile services that share
much of HF are left out, and a frequency outside the listed bands is
reported as "not in the table" rather than guessed. Each detection's
center frequency, widened by its bandwidth and 2 standard uncertainties, is
looked up, so a signal near a band edge is reported as touching both bands.

Known local emitters (`LocalEmitter`) are entered by the user and kept in
the user's settings, never in the repository, because they can reveal
where the station is.

## Testing

`SIGINTIdentifyTests` checks the matcher on hand-built reports (precise and
coarse measurements, limits, optional parameters, ambiguity) and end to
end: synthetic scenes from `SIGINTSynthesis` go through the Phase 2
pipeline and the identifier. A 20 kHz, 50 sweeps/s FMCW signal is
identified as PLUTO II, a 100 kHz, 42 sweeps/s one as ROTHR, a 16 kHz, 32
sweeps/s one is reported as ambiguous between ROTHR and JORN (both fit
every measured external; the intro tone would separate them), and a
25 kHz, 30 sweeps/s sweep is logged as unidentified. A 10 MHz carrier is
identified as WWV and 533 us pulses at 200 per second as a Digisonde.
`RegionNoiseTests` checks SNR, width and a steady line among clicks in a cut-out box.
`SignalMatchingTests` (in `SIGINTUITests`) checks what the inspector shows, and
`DecodeTrialTests` and `SignalTrialTests` check trial decodes and their reasons.

The synthetic receiver has no frequency error. With a real receiver,
identifying a time station by its carrier (5 Hz allowed for ionospheric
Doppler) needs frequency calibration first (A-09); until then its
uncertainty makes the result "possible", which is the intended behavior.
