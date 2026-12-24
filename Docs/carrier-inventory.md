# Carrier inventory, users and the carrier log

The inventory lists every carrier on the band now, measures what each one is
doing, remembers where carriers have been, and keeps a small log you can query
over time. Everything here is measured from the signal ("externals first"):
nothing identifies a system or decodes content.

## Finding carriers

Each display line is averaged into 1,024 columns and lightly smoothed. The
local noise floor is the 25th percentile of blocks of 32 columns, interpolated
between blocks (a block filled by a wide carrier is held to within 6 dB of its
neighbors). A column is **up** when it stands the threshold (default 8 dB)
above that floor. Runs of up columns are carriers; a one-column dip does not
split one. The receiver's roll-off edges are ignored.

| Setting | Default | Effect |
|---|---|---|
| Above floor | 8 dB | Lower finds weak signals but lists noise |
| On at least | 1 s | Shorter catches brief bursts; longer ignores blips |
| Gone after | 3 s | Gaps shorter than this are one transmission |
| Narrowest | 0 kHz | Ignores carriers narrower than this |
| Forget a slot after | 1 hour | After this, a carrier there again is New |

## Slots: new, returning, changed

When a carrier is listed it is matched to a **slot**, a place in the spectrum
remembered across gaps (center within half the carrier's width, or 1.5
columns). The carrier is:

- **New** when no slot is there (or it was forgotten);
- **Returning** when a slot is there with a similar width; the slot keeps its
  start times, so a regular beacon shows "Returning, every ~12 min (9×)". A
  regular slot that is more than half a period late counts as overdue;
- **Changed** when the slot is there but the width differs by more than 2×.

## Modulation class and symbol rate

About a second of raw signal from the IQ buffer is cut down to the carrier
(`Channel`) and classified (`ModulationClassifier`):

| Class | Measured as |
|---|---|
| Carrier | Over 60% of the power in one spectral line, steady envelope |
| On-off keyed | Envelope switches between off and on, single line |
| AM | Carrier line plus a varying envelope |
| PSK (order) | No line in the signal, a line after raising it to the 2nd, 4th or 8th power |
| FSK (tones, shift) | Steady envelope, instantaneous frequency on 2 to 8 discrete tones |
| FM | Steady envelope, continuous spread of frequency, no lines |
| Other | Varying envelope with no carrier line: SSB, OFDM, noise-like |

The symbol rate is the lowest clear line (13 dB above the median) in the
spectrum of the transitions: keying edges, phase changes or tone changes.

## Users in a channel

A "user" is a transmitter system, not a person. Each transmission in a slot
gets a fingerprint: modulation and order, carrier frequency, bandwidth, symbol
rate, FSK shift (with their uncertainties), and duration and level as hints.
A transmission joins the user whose fingerprint agrees within 2.5 combined
sigmas on every feature; a different modulation is always a different user.
If several fit it is shown as "A or B?"; if none, a new user is named (A, B,
C… per slot). Carrier offset is the strongest feature on HF: the receiver's
own error is common to every signal in the capture.

Later, for strong signals: turn-on transients and drift during a
transmission. Phase-noise fingerprints need a better reference oscillator
than the RSPduo's.

## Remembered between launches

Slots (with their start times, so periods survive) and the users of each
slot, with any names you gave them, are kept in
`Application Support/open-SIGINT-station/CarrierMemory/<receiver profile>.json`,
one file per receiver profile. Frequencies are absolute, so retuning and
coming back finds the same slots. The file is written about 10 s after a
change, when you rename a user, when the stream stops and when the app quits.

On the next launch, slots unused for longer than **Forget a slot after**
(counted in real time, including while the app was closed) are dropped, so a
carrier there is New again; with Never, the 10,000 most recently seen slots
are kept. **Forget All** in the carrier settings clears the memory of the
receiver in use (the carrier log is kept). Playing back a recording starts
with an empty memory and saves nothing, so replayed carriers never mix with a
receiver's. The file holds no serial number or location.

## The carrier log and queries

Every carrier coming on and going off is one JSON line (about 200 bytes) in
`Application Support/open-SIGINT-station/Inventory/carriers-YYYY-MM-DD.jsonl`.
The log is always kept. The Carrier Log tab of the Detections window counts, per
window (1 minute to 1 day) over a span (10 minutes to a week), how many
carriers matching a filter (modulation, status, frequency range) were active,
came on and went off, and how many sweeps were measured with Track Sweep.

## Saving data

Raw data is optional. Use **Save I/Q and Waterfall Picture** on a carrier (right-click, or ⋯ in
the sidebar), or add rules in the carrier settings (modulation, status,
frequency range, widest bandwidth). A save writes the raw signal narrowed to
the carrier (twice its width, at least 2 kHz) as SigMF, and a PNG of the
waterfall around it, into `Recordings/Carriers`. Saves are capped per hour,
and the folder has a disk limit (default 2 GB); the oldest files are deleted
past it.
