# Station engine

The station engine is the part of the app that runs sources, keeps their
samples and hands results to the screen. It is being rebuilt in six steps so
that several receivers can run at once, and so that the multi-span view,
decoder hand-off, one signal log, direction finding, workflows and iPad
clients can be added later without another rebuild. The plan, the options
weighed and the reasons are in the
[core engine refactor plan](https://claude.ai/artifact/CPFNj8dUyBFDd2PJd7hT6L).

The engine has no SwiftUI or AppKit in it. It builds and is tested on Linux,
and a headless station can run it with no window. Apple-only frameworks are
not imported below the screen layer unless they sit behind a check with a
portable fallback (the way `CDSPCore` uses Accelerate on Apple platforms and
its own FFT elsewhere), so the Mac keeps the fast path.

## Steps

| Step | What it does | Status |
|------|--------------|--------|
| 1. Contracts and the sample ring | IDs, stream time and tags, data products, commands; `SampleRing`; drivers tag their blocks; sanitizer CI job | This step |
| 2. One source engine under today's screen | Processing and recording move into a source engine that reads the ring | This step |
| 3. Analysis off the main thread | Detection, carrier inventory, scan and monitoring run on the tuner thread | Planned |
| 4. Channels | One channelizer per tuner; listening, Listen Zoom and decoders use channels | Planned |
| 5. Several sources at once | An engine per device, tuner leases, session and analysis format v2 | Planned |
| 6. Commands and the signal log | Commands for every action, one SQLite signal log, a headless build | Planned |

## Step 2: one source engine under today's screen

The screen looks and works as before; what feeds it has moved into the
engine.

- `SourceEngine` (`SIGINTStation/SourceEngine.swift`) replaces the app's
  old capture sink and its block-list buffer. Every block from the source
  goes into a `SampleRing` for its tuner (the RSPduo's second tuner too,
  shown or not). A ring is allocated once per sample rate; a new buffer
  length (History settings) copies the newest samples that fit into a ring
  of the new size, in the stored format. Memory per tuner is still capped
  at 4 GB.
- Slices for the inspector, decoders, inventory and radar come from the
  ring with the same rules as before: only the newest tuning, dropped
  samples as zeros and counted, older samples counted as too old. A test
  checks the slices match the old buffer's for the same stream.
- Recording lives in the engine. A recording started from the buffer is
  written from the ring outside the lock and goes live once it has caught
  up; samples the receiver dropped are left out of the file, so its
  metadata notes the gap as a live recording does.
- `SpectrumLineMaker` (`SIGINTStation/SpectrumLineMaker.swift`) makes the
  waterfall lines that the processing task used to make inline: lines by
  samples, not the clock, and no faster than real time for a recording
  played fast. It has its own tests on Linux.

Listening and Listen Zoom still run on the shown tuner's blocks; they move
to channels in step 4. Detection and the other analyses still run on the
main thread until step 3.

## Step 1: what is in place

Nothing visible changed in the app in this step.

### IDs (`SIGINTCore/StationIdentity.swift`)

- `SourceID`: one receiver (with all its tuners), recording or network
  stream. Local to the Mac; it never holds a receiver serial.
- `TunerRef`: a source and a tuner number, the same number as
  `IQBlock.channel` (the RSPduo has tuners 0 and 1).
- `ChannelID` and `ChannelSpec`: a tuned slice of a tuner's capture, with
  its centre, bandwidth and output rate.

### Stream time and tags (`SIGINTCore/StreamTime.swift`)

- `TimeAnchor` ties a sample index to a time, with an uncertainty and where
  the time came from (`TimeSource`: host clock, NTP, GPS PPS or the
  recording's metadata).
- `StreamTag` marks an event at an exact sample: stream start, retune, rate
  change, other setting changes, input change, overload, reference lock,
  dropped samples, or a new time anchor. The idea comes from GNU Radio's
  stream tags; no GNU Radio code is used.
- `IQBlock.tags` carries the tags for a block, empty for most blocks.

### Tags from the drivers (`SIGINTSources/StreamTagger.swift`)

The SDRplay, HackRF and simulated receivers tag their blocks through
`StreamTagger`: a stream start on the first block (and after a restart), a
retune or rate change when the block's frequency or rate differs from the
last, a short description when gain, LNA state or other driver options
change, input changes, overload from the hardware, the HackRF's CLKIN
reference at start, dropped samples when the indices jump, and a host-clock
time anchor about once a second. Recordings start with a stream-start tag
and, when the SigMF metadata has `core:datetime`, a time anchor from it
(1 s uncertainty assumed, since SigMF doesn't state one).

### Data products (`SIGINTProfiles/SweepCapability.swift`)

`DataProduct` now also has `audio` (radios without I/Q) and `packets`
(devices that decode for themselves, like the Flipper Wi-Fi board), next to
`iq` and `powerSweep`.

### Commands (`SIGINTCore/StationCommand.swift`)

`StationCommand` values (tune, sample rate, start and stop recording, open,
move and close a channel) and `CommandEnvelope` with who sent it
(`CommandOrigin`: user, scanner, schedule, workflow, radio, remote,
station). Defined only; nothing sends or handles them until step 6.

### Sample ring (`SIGINTStation/SampleRing.swift`)

One tuner's recent samples, allocated once and indexed by the stream's own
sample index.

- Stored in the device's own format: `int8` (HackRF, half the memory of
  16-bit), `int16` (RSPduo) or `float32`. Values beyond full scale are
  clipped.
- One writer, many readers. Each `Reader` keeps its own place and says what
  happens if it falls behind: `lossless` (the recorder) reports an
  `Overrun` with the number of samples lost; `skipAhead(maxLag:)` (the
  display) jumps to recent samples and says how many it skipped.
- Readers get floats copied in chunks of at most 32,768 samples under a
  short lock, or the stored bytes lent without a copy
  (`withStoredSamples`).
- A short gap in the incoming indices reads as zeros and is tagged as
  dropped samples; a jump backwards or a gap longer than the ring starts it
  over.
- It keeps the tags of the samples it holds, the centre frequency and rate
  in force at each sample (`segment(at:)`), and the newest time anchor
  (`timeAnchor(atOrBefore:)`).

In a debug test build on a Linux container, writing 16-bit storage and
reading it back as floats takes about 50 ns per sample; the app's release
build is faster.

### Finer detail when zoomed

`ZoomDetailMaker` adds a finer spectrum of the part on screen to each
waterfall line (`WaterfallRow.detail`), from the same samples. The line's own
levels do not change, so detection, the inventory and scans see no
difference and nothing restarts when the view moves.

- `ZoomDetailPlan` picks the band, decimation and FFT size: at least 800 bins
  across the view (1.5 views are analyzed, so small pans carry on), FFTs of
  at most 0.2 s and never more than 8,192 points.
- `dsp_zoom` (C++) shifts the band to 0 Hz, low-passes it (Kaiser, flat over
  the band, 90 dB down where it would fold) and decimates.
- When the view needs another plan, the old analysis goes on until the new
  one has the samples for its first line.
- The display history keeps the detail of the newest 27,000 lines (15
  minutes at 30 a second), one byte per bin, with its own dB scale.

Cost in a release build on a Linux container, on top of the lines: 2 to 5%
of a core at 2 MS/s and 12 to 14% at 10 MS/s, at any zoom; nothing at full
span. When channels go through one channelizer, this can use it instead of
`dsp_zoom`.

### Sanitizer CI job

The "Sanitizers" job in `.github/workflows/build.yml` runs the tests of the
modules that use C and C++ (the DSP core, demodulator, detection, decoders,
LoRa, the HackRF and SDRplay shims with their fake libraries) and the
sample ring under the address and undefined-behavior sanitizers. They catch
out-of-bounds reads and writes and use after free while the tests run. The
app's own builds are unchanged.
