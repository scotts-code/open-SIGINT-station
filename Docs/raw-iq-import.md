# Opening raw IQ files

Many programs save IQ samples as a bare file with no description: rtl_sdr
(`.cu8`, often `.bin`), HackRF tools (`.cs8`), GNU Radio (`.cfile`, `.dat`),
gqrx (`.raw`), inspectrum users (`.cf32`, `.cs16`) and SDR#, HDSDR or SDRuno
(stereo `.wav`). File → Open Recording (⌘O) opens all of these, and so does
dropping one on the window.

## What the app asks

A raw file does not say how fast it was sampled or where it was tuned, and
the waterfall is only right if those are right. So the first time a raw file
is opened a sheet asks for:

- **Sample format.** Taken from the extension (`.cu8` unsigned 8-bit, `.cs8`
  signed 8-bit, `.cs16` signed 16-bit, `.cf32`/`.cfile` 32-bit float, `.cf64`
  64-bit float). `.raw`, `.dat`, `.bin` and `.iq` can hold anything, so the
  sheet marks the guess (32-bit float for `.raw` and `.dat`, unsigned 8-bit for
  `.bin` and `.iq`) with a warning. For a WAV file the header settles it and
  the picker is locked.
- **Sample rate.** From the WAV header, or from the file name.
- **Center frequency.** From a WAV file's `auxi` chunk (HDSDR and SDR# write
  one), or from the file name. Leave it empty if it is unknown: the waterfall
  then shows offsets from the center.

The sheet lists where each value came from, and shows the length the file
works out to at the rate entered, which is a quick check: a 10 second capture
that comes out at 5 or 20 seconds has the wrong rate or format.

### File names the app reads

| Pattern | Example | Gives |
|---|---|---|
| gqrx | `gqrx_20231010_123456_433920000_2000000_fc.raw` | start time (UTC), frequency, rate |
| SDR#, HDSDR | `SDRSharp_20200101_120000Z_433920000Hz_IQ.wav` | start time (UTC), frequency |
| Any name with units | `weather_315MHz_250ksps.cu8` | `Hz`, `kHz`, `MHz`, `GHz` give the frequency; `sps`, `ksps`, `Msps` the rate |

A bare number such as `433.92M` is not read, because it could be either.

## The description file

After **Open**, the answer is saved beside the raw file as a SigMF metadata
file, `name.sigmf-meta` (or `name.ext.sigmf-meta` if that name is taken). It
names the raw file in `core:dataset`, which SigMF calls a non-conforming
dataset, and records the WAV header length in `core:header_bytes` and any
bytes after the samples in `core:trailing_bytes`. The raw file itself is
never changed, moved or copied.

Opening the raw file again, or the `.sigmf-meta` file, then plays it with no
questions. Other SigMF tools that support `core:dataset` can read it too. To
correct a wrong answer, delete the `.sigmf-meta` file and open the raw file
again.

Turn off **Save this description beside the file** to use the answer only
until the file is closed. If the folder cannot be written, the app does the
same and says so in the event log.

## Annotations

A SigMF recording's annotations are drawn on the waterfall as thin orange
boxes over the samples and frequencies they cover, with their `core:label`
(or the first line of `core:comment`, or `core:generator`). An annotation
without frequency edges spans the whole width. Hold the pointer over a box
to see its comment and edges. Recordings made by the synthetic signal
generator carry ground-truth annotations for every burst and packet, so this
is also how to see what the generator put where.

Turn the boxes off with Analysis → Detection → Show Recording Annotations on
Waterfall.

## Not supported yet

- RF64 and 24-bit WAV files.
- Big-endian raw files (SigMF `_be` types can still be played from a
  `.sigmf-meta` written by hand).
- Real (not complex) samples.
- Flipper Zero `.sub` RAW files: planned after v1, see the
  [URH and inspectrum assessment](urh-inspectrum-assessment.md).
