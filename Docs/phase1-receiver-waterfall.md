# Phase 1: receiver and waterfall

Phase 1 of the v1 build plan puts a live receiver on a Metal waterfall. This
page lists what was built, where it lives, and how to run the Phase 1 test
gate on a Mac with the RSPduo.

## What is in the app

| Plan item | Requirement | Where |
| --- | --- | --- |
| Receiver interface and capability profiles | R-01, R-05 | `SIGINTSources/Receiver.swift`, `SIGINTProfiles` |
| RSPduo driver: single and dual tuner, Hi-Z port, fixed gain with AGC off | A-05 | `SIGINTSDRplay`, `CSDRplayShim` ([details](sdrplay-rspduo.md)) |
| Simulated receiver, for running without hardware | | `SIGINTSources/SimulatedReceiver.swift` |
| Antenna profiles, switched in one action | AN-01 to AN-03 | `SIGINTProfiles/ProfileStore.swift`; the Antenna panel |
| Metal waterfall and spectrum: FFT size, window, averaging, color maps, zoom | F-03, N-02 | `SIGINTDisplay`, `SIGINTUI/WaterfallRenderer.swift` |
| Analysis band: drag on the waterfall, type values, or Auto | A-01, A-02 | `SIGINTUI/WaterfallView.swift`; the Analysis band panel |
| IQ recording on demand and from a rolling buffer, with profiles in the metadata | F-14 | `SIGINTSources/IQRecorder.swift`; the Recording panel |

`StationController` (in `SIGINTUI`) ties these together. It is tested on
Linux against the simulated receiver; the SwiftUI and Metal views build only
on Apple platforms.

## Using the station screen

- **Source.** Pick a receiver on the left (the RSPduo once the SDRplay API is
  installed, or the simulated one), or open a SigMF recording. Recordings
  play through the same waterfall.
- **Receiver.** Type a frequency in MHz, or double-click the spectrum to tune
  there. Choose the input, sample rate, gain reduction and LNA state. AGC
  is off by default, and the panel warns when it is on, because measurements
  need fixed gain. Turn on dual tuner to get both RSPduo tuners at 2 MS/s
  each, and choose which one the waterfall shows.
- **Display.** FFT size, window, averaging, color map, lines per second,
  peak hold, and the dB range (automatic or set by hand). Drag the spectrum
  to pan, pinch to zoom, or use the zoom buttons.
- **Analysis band.** Drag across the waterfall to choose a band; drag an edge
  to move it; type exact limits; or switch back to Auto. Notes warn when the
  band falls outside the usable span or the active antenna's range.
- **Antenna.** Choose the antenna on the input in use, or create one. The
  choice is remembered per receiver input and written into recordings.
- **Recordings.** The heading counts the recordings made since the app opened.
  While one runs, the time elapsed shows beside Stop I/Q Recording and in the
  status bar above the spectrum. Record I/Q starts now; Save Last N s of I/Q
  writes what the rolling buffer holds and keeps recording. Recordings go to
  the [save folder](save-folder.md) (which also covers drive speed and space) with the
  receiver profile, settings and antenna in the metadata. The serial number
  and antenna site are left out.

Profiles and recordings stay outside the repository; see CONTRIBUTING.md,
"Privacy".

## Test gate

The plan's gate: a live waterfall from the random wire, and a WWV recording
that replays with the same spectrum as live.

1. Set up the SDRplay API and run the command-line check in
   [sdrplay-rspduo.md](sdrplay-rspduo.md).
2. Open the app and choose the RSPduo. Hi-Z input, 10 MHz, 2 MS/s, gain
   reduction 40 dB. The waterfall should run smoothly; WWV's carrier sits at
   the center (the DC offset correction keeps the center clean).
3. Check the frame rate stays at 30 fps or more with FFT 65536 and 60 lines
   per second (turn on the Metal Performance HUD in Xcode's scheme, Run > Diagnostics).
4. Make an antenna profile for the random wire and assign it to the Hi-Z
   input.
5. Record 30 s with Save Last 30 s of I/Q, stop, and open the recording. Compare the
   replayed spectrum with live: same carrier frequency to the bin and the
   same noise floor within about 1 dB, with the same FFT settings.
6. Try dual tuner with the whip on tuner 2, and drag an analysis band on
   each.

Things to report back: crashes, any dropped samples, overload behavior, the
frame rate, and anything that looks wrong on the waterfall.
