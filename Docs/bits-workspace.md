# The bits workspace

The bits workspace turns a short digital burst into bits: the kind of signal
weather stations, meters and sensors send on 315, 433.92, 868 and 915 MHz.
It follows the same rule as the rest of the app: **measure first**. The
modulation, the chip rate and the burst timing are measured (with
uncertainties) and shown everywhere. Slicing into bits reads content, so it
runs only through the decoder registry and its privacy policy.

The code is in `Packages/OpenSIGINTKit/Sources/SIGINTFrames`. The ideas come
from the [URH and inspectrum assessment](urh-inspectrum-assessment.md); no
code from either project is used.

## Using it

Select the burst on the waterfall (drag a box around it), then choose
Analysis → Open Selection as Bits. An inspector window opens on the Bits
tab and analyses the region. Two tabs belong to the workspace:

* **Traces** shows the region's amplitude, instantaneous frequency and phase
  (phase with the carrier taken out for BPSK) as min/max bands, and a
  constellation of the samples inside the bursts. Nothing here is decoded,
  so it works on every band. Drag across a trace to place the **symbol
  cursors**, then set the number of cells to the number of symbols they
  span. The panel shows the period and rate with their uncertainties next to
  the automatic chip rate estimate, and how many standard uncertainties
  apart the two are. Each cursor edge counts as placed to within one sample
  or one screen pixel, whichever is coarser (r), so one period is known to
  √2·r/√12 divided by the number of cells: spanning more symbols gives a
  better period. Set Cursors from Estimate lays them at the measured rate to
  check it by eye.
* **Bits** has the slicer choices (modulation, automatic by default; line
  code: NRZ, Manchester IEEE or Thomas, pulse width, NRZ-I; chip rate,
  measured unless typed; invert; LSB first) and a Decode button. It lists
  the frames with their time, chip and bit counts and hex, the frame
  structure (preamble, common start, copies, copy gap, packet interval) and
  any preset CRC that fits every frame with its chance of fitting by luck.
  On a blocked band, or when the RF frequency is unknown, it says why and
  decodes nothing.

The **Save decoded bits** switch is at the bottom of the Bits tab. It is
off by default and remembered between launches; turning it on shows the
warning below first. Export CSV and Export for Wireshark work only while it
is on.

## The steps

| Step | Type | What it does | Content? |
|---|---|---|---|
| Traces | `SignalTraces` | Amplitude, instantaneous frequency and phase of the channel, sample by sample | No |
| Bursts | `BurstFinder` | Smooths the amplitude, finds where it rises 10 dB over the noise (with 3 dB of hysteresis), and joins pieces separated by short gaps | No |
| Modulation | `FrameDemodulator.measure` | Guesses OOK, ASK, 2-FSK or BPSK from the evidence (gaps back to the noise, amplitude spread, two frequency clusters, the squared-signal line BPSK leaves) | No |
| Chip rate | `FrameDemodulator.measure` | Thresholds a decision trace (amplitude, frequency, or in-phase after carrier recovery) between its two clusters, and fits a straight line through every edge time against the chip count before it | No |
| Chips | `FrameDemodulator.chips` | Cuts each run into whole chips | **Yes** |
| Line decoding | `LineDecoder` | A chain of steps: invert, Manchester (IEEE or Thomas), pulse width, differential (NRZ-I), LSB first, start at or after a pattern | **Yes** |
| Structure | `FrameStructure` | Preamble length, the bits every frame shares after it (the likely sync word), lengths, copies per packet, copy gap, packet interval | **Yes** |
| CRC | `CRCSearch` | Checks or searches the CRC catalogue presets at the end of the frames | **Yes** |

`FrameAnalyzer.analyze` runs them all. The first four always run. The rest
run inside `BitsDecoder`, a `SignalDecoder` with mode tag `digital-bits`,
which only `DecoderRegistry` can call.

### Bursts

Keyed signals (OOK) break up into many pieces, one per run of "on" chips.
When most gaps are half a chip to four chips long (a chip being the
shortest piece), the finder treats the signal as keyed and joins gaps of up
to four chips. Otherwise it joins only gaps under 2% of a typical burst
(noise dropouts). Set **Merge gap** by hand for odd cases, such as NRZ OOK
with long runs of zeros.

### Chip rate and its uncertainty

Edges are found where the decision trace crosses the threshold. Each run is
first given a whole number of chips (from the median of the shortest fifth
of runs, refined twice). A least-squares line through the edge times
against the cumulative chip count, pooled over every burst, gives the chip
length. The standard uncertainty is that line's slope uncertainty, with the
edge scatter never taken below the 1/√12 sample that whole-sample edges
leave. A rate typed by hand is shown as user-set, with no uncertainty.

### Slicing

Runs shorter than 0.4 chip (noise flicking across the threshold) are folded
into their neighbors. The first and last runs include the burst's rise and
fall, so they need three quarters of a chip to count one; a low edge run of
an OOK or ASK burst needs a whole chip, because it is mostly the ramp up
from the noise. BPSK can't tell 0 from π by itself, so by convention each
burst starts with a 1 (most preambles do); use **Invert** if a protocol says
otherwise.

### CRC search

Each preset is tried with the CRC in the last bits of the frame and the
data starting at every whole byte back from it, at bit 0, and at any extra
start you give (for example right after the sync word). A placement counts
only if it holds for every frame. Each match carries `chanceOfLuck`: the
placements tried times 2^-(width × distinct frames). With one distinct
frame and an 8-bit CRC, a match can easily be luck; with three distinct
frames and a 16-bit CRC, it isn't.

## Privacy

* **Slicing runs through the registry.** It is refused on blocked bands
  (cellular, cordless phones, paging and the rest of the default list), when
  the RF frequency is unknown, and wherever a user blocks the
  `digital-bits` mode in their policy file. The measurements above the line
  still show, so a blocked signal is still characterized.
* **315 and 433.92 MHz are open** (decided 2026-12-13), so a weather station
  can be read.
* **Saving bits is off by default.** The Save decoded bits switch
  (`HistorySettings.saveDecodedBits`, giving `BitsSaving`) is off; every
  export (`FrameExport.csv`, `FrameExport.pcap`) throws `savingOff` until
  it is turned on, and turning it on shows `BitsSaving.warning` first: saved
  bits can identify devices, and the same bands carry key fobs, garage
  remotes and tire pressure sensors. Bits are otherwise kept only while the
  window is open.
* There is no transmit, replay or code generation anywhere.

## Exports

With saving on, frames export as CSV (one row per frame with time, length,
chip and bit counts, line code errors, hex and bits) or as a pcap for
Wireshark ([exporting to Wireshark](wireshark-export.md)).

## Testing

`SIGINTFramesTests` scores the workspace against the synthetic `ism` scene
(`sigint-synth --preset ism`): OOK with pulse-width bits sent three times,
2-FSK with Manchester, ASK and BPSK with NRZ, each with ground truth down to
the bits. For every emitter, cut out as the inspector would:

* the modulation is guessed right;
* the measured chip rate agrees with the truth within 3 standard
  uncertainties, and its uncertainty is under 1%;
* every frame's bits come back exactly, on four noise seeds;
* the FSK tones, the preamble, the sync word, the copies and the packet
  interval match;
* the CRC search finds the preset each emitter uses, at the right start;
* a blocked band or mode stops the bits but not the measurements.
