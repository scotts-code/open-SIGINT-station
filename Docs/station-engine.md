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
| 1. Contracts and the sample ring | IDs, stream time and tags, data products, commands; `SampleRing`; drivers tag their blocks; sanitizer CI job | Done (PR 75) |
| 2. One source engine under today's screen | Processing and recording move into a source engine that reads the ring | Done (PR 76) |
| 3. Analysis off the main thread | Detection and carrier inventory run on their own queue; large copies and file writes leave the main thread; fixes from the step 1-2 review | Done (PR 79) |
| 4. Channels | One channelizer; listening, Listen Zoom and live decoders use channels | Done (PR 79) |
| Sound path | Listen has a thread and a place in the ring of its own; `RingFollower`, the shared way to follow a ring | Done |
| Sample intake | Samples enter the ring on a thread of their own; a new buffer length without a pause; line times from the sample count | Done |
| 5. Several sources at once | An engine per device, tuner leases, session and analysis format v2 | Planned |
| 6. Commands and the signal log | Commands for every action, one SQLite signal log, a headless build | Planned |

## How samples enter

- A source puts its blocks into a `BlockOutlet` (`SIGINTCore/BlockOutlet.swift`),
  straight from the driver's callback. In the app that is a `BlockQueue`,
  which never makes the driver wait and keeps up to 5 seconds of signal. The
  simulated receiver does wait, so on a slow computer its signal runs slow
  instead of losing samples.
- `SampleIntake` (`SIGINTStation/SampleIntake.swift`) is the thread that takes
  them from there into the ring. It does nothing else and uses none of
  Swift's shared task threads, which decoders and analyses can keep busy.
  The screen gets its blocks from a short queue behind it, which may skip.
- A new buffer length used to copy every sample before the next block could
  come in, which took seconds for a long buffer. `SampleRing.Resize` copies in
  the background while the old ring goes on, and the two are swapped when
  little is left. A longer buffer is there a moment after it is chosen, and
  both rings are in memory until then.
- `SampleClock` gives the waterfall's lines the time their samples came: it
  counts samples and is steered, by at most 2 ms a second, to the time the
  driver noted for its blocks. Before, a line got the time it reached the
  screen. `makeBlockStream` is still there for tests and small tools.

## The sound path

Listen's sound used to be made in the display's loop, from the display's
queue, which skips blocks when it falls behind. A busy display could so put
holes in the sound. Now the sound has its own way from the ring:

- `RingFollower` (`SIGINTStation/RingFollower.swift`) follows one tuner's
  samples at its own pace. Each block it gives sits on one tuning with
  nothing missing inside. It splits at retunes, passes over samples the
  receiver dropped, marks where a recording loops, carries on through a new
  buffer length, notices a stream that started over (every unbroken run of
  sample numbers in a ring has a number of its own), and skips ahead, and
  counts it, when it is more than a set time behind. It can start a while
  back, and can read lost samples as silence, for work that counts on even
  time. `continues` says whether a block carries straight on from the last
  one. It can also start at a given sample, held or to come, and `piece(of:)`
  gives whole spectrum frames with nothing missing. Everything that follows
  the live signal uses it: the sound, the live decoders, HD Radio, FreeDV,
  the Chirp Finder, the link to outside decoders, the site noise survey and
  Check Signal. New code should too, not write another loop. (The comb
  finder picks frames from the last few seconds now and then, so it reads
  the ring directly.) `SourceEngine.tuning` tells what a tuner is on now.
- `SoundPath` (`SIGINTStation/SoundPath.swift`) is one listener: a thread
  that takes samples from its follower, cuts the channel, demodulates it,
  reads the access tone and hands the sound to the `AudioSink` (speakers and
  WAV file). `SourceEngine` wakes it when a block arrives. It gets its tuner
  and settings from outside and knows nothing of what is on screen, so
  several can run at once. The privacy policy is applied in the
  demodulator, as before.
- The noise blanker works on its copy of the capture, before the channel is
  cut, the notches the user placed on the channel before the demodulator,
  and the automatic notch on the sound after it. The ring,
  and everyone else who reads it, keeps the signal as it was received.
- It skips only when it is over 2 seconds behind, which a Mac that keeps up
  never reaches.
- The `AudioSink` passes the sound on three ways: to its `SoundMixer.Input`
  for the speakers, to a sound file (`SoundFile`, written on a queue of its
  own, so a slow drive never holds up the sound), and to `onSound` for
  whoever wants to keep it. The last two get it before volume and mute.
- `SoundMixer` (`SIGINTAudio`) adds up its inputs in stereo on the sound
  card's thread. Each input has a left and a right gain
  (`ChannelList.gains` works them out for channels); changes take 10 ms, and
  a sound that stops short fades. A limiter with 1.3 ms of look-ahead keeps
  the sum from clipping and leaves it untouched below full level.
- A receiver's clock and the sound card's never agree exactly. Each input
  reads its queue a little faster or slower to match (`QueuePace`, by 0.1%
  at most), so no sound is skipped or missing however long it plays, and
  receivers with different clocks can play together. Before, the sound broke
  once the queue had run dry or filled up.
- `ListenSoundSource` (SIGINTAudio) is how sound made elsewhere, such as HD
  Radio, takes the place of the demodulator's.
- Listen Zoom stays with the display, which may skip. It cuts a channel of
  its own, so zooming no longer restarts the sound's filters. That costs a
  second channel (16 to 29 ns per capture sample) while the zoom shows.

A test stops the display for 0.4 s at a time while listening: before, 0.14 s
of sound was left of 3 s; now all of it is there.

Still to do: one mixer for several listeners (volume, balance, mute), and
steering each one's rate to the sound card's clock.

## Selections and their raw signal

`WaterfallSelection.swift` (SIGINTUI) keeps the boxes drawn on the waterfall.
A box used to hold only its bounds, and each tool cut the signal from the
ring when it started, so a box went dead once the ring had moved on.

- Drawing a box copies its whole-span signal with `SampleRing.copy(of:)`:
  the stored format, tunings, gaps and time anchor. The copy is itself a
  `SampleRing`, so tools slice it exactly as they slice the live one. The
  whole span is copied, not just the box's band, because the radar analysis
  compares the box with the signals around it.
- The copy is a file in the system's temporary folder, mapped into memory.
  Its name is removed as soon as it is open, so the system frees it when the
  box goes or the app ends, even after a crash. Memory use stays low because
  the system can drop pages it can read back.
- It stays in memory instead when the captured span touches a band the
  privacy policy blocks for recording (or its frequency is unknown), when
  the drive has under 10 GB to spare, or when the file can't be written.
  Boxes in memory share half of one tuner's buffer limit; a box that does
  not fit keeps its newest part.
- Every tool asks `rawSignal(of:)`, which uses the copy or the ring,
  whichever has more of the box. It comes with `SignalReception`: the
  receiver, settings, antenna and recording at the time the box was drawn.

## Step 4: channels

A channel is a slice of one tuner's capture: a centre, a width and a
lowest output rate (`ChannelSpec`). It is cut by one streaming
down-converter in the C++ core instead of three separate ones.

- `dsp_ddc` (`CDSPCore/dsp_ddc.cpp`, `include/dsp_ddc.h`) mixes the
  channel to 0 Hz, decimates by half-band stages while the band allows
  (the rate before each at least three times the width), then applies one
  low-pass at the channel's width for the rest of the decimation. Its
  delay is an integer number of capture samples, so every channel sample
  knows the capture sample it came from. The filter building blocks it
  shares with the demodulator are in `dsp_blocks.hpp`.
- `ChannelTap` and `Channelizer` (`SIGINTStation/Channelizer.swift`) run
  channels block after block: a capture retune, a new rate or a gap starts
  a channel again; moving a channel keeps its phase.
- Live decoders cut their bands through a `ChannelTap` instead of a
  full-rate filter of up to 8,191 taps. Their automatic decimation now
  favours powers of two (FT8 at 2 MS/s: 256 instead of 266). Measured on
  the Linux CI machine for one band: FT8 56 to 16 ns per capture sample,
  WSPR 39 to 16 ns, Meshtastic 250 kHz 69 to 29 ns.
- Listening and Listen Zoom use channels around the VFO, so the demodulator
  and the zoom's FFT work at a low rate instead of each mixing the whole
  capture. They shared one until the sound got its own path (above).

Not yet: a polyphase filter bank for many channels at once, channels on a
tuner that is not shown (step 5), and the inspector and multi-span child
waterfalls as channel users.

## Step 3: analysis off the main thread

The screen works as before; less of the work behind it runs on the main
thread, and the ring and recorder no longer wait on each other.

- `LineAnalysis` (`SIGINTStation/LineAnalysis.swift`) runs the event
  detector and the carrier tracker on a serial queue of their own, one
  waterfall line after another. The screen side takes the results in
  batches (new events, carrier changes, and copies of the carrier list and
  slots when they change or every sixth line). Anything that reads or
  changes the detector or tracker (settings, carrier memory, saving) waits
  for the lines already queued, then works on the state under its lock.
  Scan and monitoring rules still read the results on the main thread;
  they are cheap.
- The ring is fed by a task that does nothing else. The screen work (lines,
  Listen Zoom) reads its own short queue of the newest 16 blocks
  and skips blocks when it falls behind, so a busy screen can no longer
  make the receiver drop samples.
- In the engine, ring appends and the recorder share their own lock, and
  the lock the screen reads through is never held across a disk write, a
  ring copy or an allocation. A new buffer length copies the ring outside
  every lock.
- Slices that can be tens of megabytes (region extract, auto-save around
  events, carrier data saves, the live inspector, radar, decode of a box)
  are cut and written off the main thread. Recording from the buffer writes
  the buffered part off the main thread too; stopping while that is under
  way ends the file cleanly.
- Each source keeps its samples in its own format: an 8-bit HackRF in int8
  (half the memory of int16), the RSPduo in int16, a recording at its
  receiver's resolution when the file names it, else in the file's format.
  Full scale matches the drivers (code 32768 or 128 is magnitude 1), so
  driver samples come back exactly.
- The memory cap per tuner follows the Mac: two tuners' buffers together
  take at most about 35% of its memory, never more than 4 GB each (a 48 GB
  Mac keeps 4 GB per tuner; an 8 GB Mac about 1.4 GB). History settings
  say when the buffer is capped.
- Smaller fixes: a jump backwards in a stream forgets the old stream's
  tags; a slice ending inside a gap counts its missing samples; a recording
  from the buffer takes its start time from the stream's time anchor; lines
  are held to the clock only for a recording played faster than real time,
  so a burst of live blocks after a hiccup still gives one line per stretch
  of samples.

## Step 2: one source engine under today's screen

The screen looks and works as before; what feeds it has moved into the
engine.

- `SourceEngine` (`SIGINTStation/SourceEngine.swift`) replaces the app's
  old capture sink and its block-list buffer. Every block from the source
  goes into a `SampleRing` for its tuner (the RSPduo's second tuner too,
  shown or not). A ring is allocated once per sample rate; a new buffer
  length (History settings) copies the newest samples that fit into a ring
  of the new size, in the stored format. Memory per tuner was capped at
  4 GB (step 3 makes the cap follow the Mac's memory).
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

Listening and Listen Zoom still ran on the shown tuner's blocks; they moved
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
- One writer, many readers. Whoever follows the live signal does it with a
  `RingFollower` (see "The sound path"), which keeps its own place.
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
span. It does not use the channelizer (step 4): a view is not a channel, and
its spectrum needs the flat, sharply filtered band `dsp_zoom` gives.

### Sanitizer CI job

The "Sanitizers" job in `.github/workflows/build.yml` runs the tests of the
modules that use C and C++ (the DSP core, demodulator, detection, decoders,
LoRa, the HackRF and SDRplay shims with their fake libraries) and the
sample ring under the address and undefined-behavior sanitizers. They catch
out-of-bounds reads and writes and use after free while the tests run. The
app's own builds are unchanged.
