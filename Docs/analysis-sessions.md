# Saved analyses

open-SIGINT-station keeps two kinds of saved state.

**Global preferences** are how the app is set up. They come back at every
launch without asking, and are kept in `Session/session.json` and the other
files under Application Support/open-SIGINT-station.

**Analyses** are your working state for a signal or a session at the radio.
You save them by name, and they come back only when you ask.

## What goes where

| Global (every launch) | Analysis (by name, on request) |
|---|---|
| Receiver in use, its gain, input, and last tuning (to reopen it) | Markers, with names and locks |
| Display: FFT size, window, averaging, colours, dB range, peak hold | Analysis band |
| Sidebar folds, spectrum/waterfall split, status-bar timers, keep awake | Background zones |
| History, detection, carrier inventory and auto-save settings | Zoom (the frequency range on screen) |
| Saved bands and the Recent list | Tuning: centre frequency and sample rate of each tuner |
| Listen volume and output; the last filter width for each mode | Listen: VFO, mode, filter, squelch, AGC |
| Receiver and antenna profiles, signal chain, calibration | Inspector windows: band, FFT size, tab |
| Decoder, propagation and monitoring settings | Scan plan |
| Saved scan results, background surveys, carrier memory | The open recording |
|  | Measured levels: at the antenna or at the receiver input |
| | Notes |

Tuning is in both columns on purpose. The receiver reopens where you left it
at every launch, and an analysis can also retune it when you open the
analysis.

The ⇧-drag selection box and region inspectors point at IQ samples that are
held in memory, and those samples are gone after a restart. A region
inspector therefore comes back as a live inspector on the same band. To keep
the samples themselves, save the region as a recording first, and the
analysis will then reopen that recording.

## Using it

- **File > Save Analysis… (⌘S).** Name it, then pick what to keep with the
  tiles. A tile that has nothing in it is greyed out. Saving under an
  existing name replaces that analysis.
- **File > Open Analysis… (⇧⌘O).** Lists your analyses, newest first. Use
  the tiles to restore only some parts. The trash button deletes an analysis.
- **File > Restore Last Analysis.** Opens the newest analysis.
- **At launch**, a bar above the status bar offers to continue the newest
  analysis. **Choose…** opens the list instead. **No Thanks**
  closes the bar and stops offering that analysis at later launches, until
  you save it again. It is not deleted: Restore Last Analysis and Open
  Analysis… still open it.
- **When quitting** with markers, a manual band, zones, a zoom, inspectors
  or a recording open, a panel asks whether to save them, with the same
  tiles. **Don't Save** quits. Turn the question off with the switch in the
  panel or with Settings > General > Ask to save the analysis when quitting.

Whenever the app quits without a save from that panel, it also keeps
everything in `last-session.analysis.json`, listed as "Last session (not
saved)". So Continue can bring back the last session even if you quit
without saving. The next quit replaces that file.

## Files

Analyses are in the `Analyses` folder of your [save folder](save-folder.md), or in
`~/Library/Application Support/open-SIGINT-station/Session/Analyses/` when you
haven't chosen one, one `<name>.analysis.json` per analysis. Both places are
listed; `last-session.analysis.json` is always in Library. In a file name, any character other
than a letter, digit, space, dash or underscore becomes `_`.

Each file is UTF-8 JSON with sorted keys and ISO 8601 dates:

```json
{
  "analysisBand" : { "mode" : "manual", "span" : { "lowerHz" : 7070000, "upperHz" : 7080000 } },
  "appVersion" : "0.1 (1)",
  "backgroundZones" : [ { "lowerHz" : 7010000, "upperHz" : 7020000 } ],
  "created" : "2026-12-14T01:00:00Z",
  "format" : "open-SIGINT-station analysis",
  "inspectors" : [
    { "fftSize" : 1024, "followsAnalysisBand" : true, "span" : { "lowerHz" : 7070000, "upperHz" : 7080000 },
      "tab" : "Signal", "wasRegion" : false }
  ],
  "listen" : { "agc" : "slow", "filterHz" : 2700, "mode" : "usb", "squelchDB" : null, "vfoHz" : 7074000 },
  "markers" : [ { "frequencyHz" : 7074000, "name" : "FT8", "pinned" : true } ],
  "modified" : "2026-12-14T01:00:00Z",
  "name" : "40 m FT8",
  "notes" : "Busy evening",
  "recording" : { "path" : "~/Library/Application Support/open-SIGINT-station/Recordings/x.sigmf-meta" },
  "scanPlan" : { "ranges" : [ ] },
  "tuning" : { "displayedTuner" : 0, "tuners" : [ { "centerFrequencyHz" : 7100000, "sampleRate" : 2000000 } ] },
  "version" : 1,
  "view" : { "lowerHz" : 7060000, "upperHz" : 7090000 }
}
```

| Field | Meaning |
|---|---|
| `format` | Always `"open-SIGINT-station analysis"`. Files with any other value are refused. |
| `version` | Format version, now 1. It goes up only when an existing field changes meaning. New optional fields don't change it. |
| `name`, `created`, `modified`, `appVersion` | What you typed, when it was first and last saved, and which build saved it. |
| `automatic` | `true` only in `last-session.analysis.json`. |
| `notes` | Free text. |
| `markers` | Name, frequency in hertz, and `pinned`: true for a locked marker. `tuning`, when known, is where the receiver was tuned then: `centerHz`, `sampleRateHz` and `resolutionHz`, how finely the frequency was read. Files without it open as before. |
| `analysisBand` | `mode` `"auto"`, or `"manual"` with a `span`. |
| `backgroundZones` | Spans in hertz. |
| `view` | The frequency range on screen. It is applied when a capture covers it. |
| `tuning` | Centre frequency and sample rate for each tuner, plus which tuner the waterfall showed. It is applied when a receiver is open, or as soon as one opens. |
| `listen` | Mode (`am`, `usb`, `lsb`, `cw`, `nfm`, `wfm`), VFO, filter width, squelch (null when off), and AGC (`off`, `fast`, `slow`). |
| `inspectors` | Band, FFT size, open tab, whether it follows the analysis band, and whether it was a region inspector. |
| `scanPlan` | The scan plan, as in `Session/scan-plan.json`. |
| `recording` | The recording's `.sigmf-meta` path. A path inside your home folder is written as `~/…`. |
| `levelPlane` | Where levels are referred: `antennaTerminals` (signal chain taken out) or `receiverInput`. |

Every element is optional. A file holds only the elements you ticked.

Each element is read on its own. A reader skips a field it doesn't
know. It also skips an element written in a way it can't read, and keeps the
rest. A file from a newer version is opened as far as this version
understands it.

## Privacy

An analysis never holds a receiver serial number, a receiver or antenna
profile, or a site. Tuning is frequencies and rates only. A recording's
path is written relative to your home folder, so your user name is not in
the file. The recording itself is not copied: sharing an analysis file
does not share the samples.
