# Mouse and keyboard controls

open-SIGINT-station groups pointer commands by modifier key, so each kind of
command stays together. Everything works with a trackpad (no middle button).
Hold a key over the display to see its commands: the display gets a colored
outline and a badge, and the status bar lists what the mouse does.

## Pointer

| Input | Plain (navigate, listen) | ⇧ Shift (analyze) | ⌥ Option (measure) | ⌘ Command (view) |
|---|---|---|---|---|
| Click | Set the listening frequency (while listening; snaps onto a signal within 8 points when Listen → Snap Clicks to Signals is on, placed for the mode: AM/CW on the carrier, NFM/WFM in its middle, USB/LSB at the suppressed carrier beside the voice) | | Add a marker (A, B, C…) | |
| Double-click spectrum | Retune the receiver there | | | |
| Drag on waterfall | Slide the tuner; while zoomed, move the view first (see [Moving a zoomed view](#moving-a-zoomed-view)) | Time × frequency box, opens to the inspector; also sets the analysis band | | Pan the view |
| Drag on spectrum | The same | Analysis band (no time limits) | | Pan the view |
| Drag a band edge | | Move it | | |
| Drag the cyan passband | Move the listening frequency with it | | | |
| Drag the filter edge | Change the listening filter width (the grips at the top of the display show where; a narrow filter gets an 8-point grab zone each side whatever the zoom) | | | |
| Drag a marker line | Move the marker | | Move the marker | |
| Scroll sideways | The same (⇧ with a mouse wheel) | | | |
| Scroll up/down | Scroll back through the waterfall history | | Fine-tune the listening frequency one step a notch | Zoom at the pointer |
| Pinch | Zoom at the pointer | | | |
| Right-click (or Control-click) | Menu: Listen Here, Tune Here, Zoom In Here, Full Span, markers, Copy Frequency | | | |

## Markers

Markers are vertical lines at a frequency. ⌥-click adds one, named with the
next free letter; there is no limit. Drag a line (plain or ⌥) to move it.

- **Readout.** The dark chip at the bottom left of the spectrum
  compares two markers: the newest (or last moved) against the one placed
  before it, unless you pick a reference marker (Ⓡ in the marker list). It
  shows Δf, plus Δt (both on the waterfall) or Δpk, the difference between
  the two signals' peaks (both on the spectrum), or it says which marker has
  no signal. Levels are averaged over the last second and refreshed twice a
  second, the same reading in the chip, the bar and the list. "No signal"
  comes or goes only once the change has lasted 1.5 seconds. The diamonds on
  the trace move with every line.
- **Marker list.** A click anywhere on the chip except its ⓧ, Analysis > Marker List…, or the
  right-click menu. Rename a marker, type an exact frequency, pick the
  reference, tune, listen or zoom there, delete it. The list stays open while
  you work on the display or in another app; close it with its ⓧ, Esc, or another
  click on the chip.
- **Clearing markers.** The chip's ⓧ, the marker list and the menus offer two
  clears. Clear Other Markers leaves the two being measured, those with a
  kept measurement bar, and locked ones. Clear All Markers leaves only locked
  ones. Undo Clear Markers in the same places, or ⌘Z, brings them back.
- **Locked markers.** The padlock in the marker list locks a marker: it can't
  be dragged, renamed, retyped, deleted or cleared until you unlock it. Its
  line is solid instead of dashed. Peak Search leaves it and places a new
  marker, measured from it. Markers are not kept between launches on their
  own; a saved analysis carries them.
- **Use a marker anywhere.** Frequency fields and band edges have a
  marker button (map pin) that fills them from a marker: the tuning and
  VFO fields, the analysis band, antenna ranges, the Scan window's ranges
  (and Add > Between Markers), schedule tune-to and scan ranges, alert rule
  and carrier-filter bands, carrier save rules, calibration's frequency,
  component ranges, stopbands and measured carrier, and the raw IQ import's
  center frequency. A band menu offers the readout's pair, lowest to
  highest marker, or either edge alone.
- **Use Markers** (right-click menu and Analysis menu) sets the analysis
  band, adds a background zone, selects the lines on screen between the
  two markers (ready to save, inspect or decode), or zooms to them.

Control is never used as a modifier, because Control-click is a right-click on a Mac.

## Keyboard (menu bar)

| Shortcut | Command | Menu |
|---|---|---|
| ⌘O | Open Recording (SigMF, or a raw IQ file: see [raw IQ import](raw-iq-import.md)) | File |
| ⌘S | Save Analysis (markers, bands, zoom and so on, by name: see [saved analyses](analysis-sessions.md)) | File |
| (none) | Save Folder: where recordings, reports and analyses go ([save folder](save-folder.md)) | File |
| ⇧⌘O | Open Analysis | File |
| ⇧⌘R | Record I/Q / Stop | File |
| ⌘= / ⌘- | Zoom in / out | View |
| ⌘[ | Zoom back | View |
| ⌘0, or Esc while zoomed | Full span | View |
| ⌥⌘P | Peak hold | View |
| ⌘R | Look for receivers | Receiver |
| ⌘. | Stop the receiver | Receiver |
| ⌘← / ⌘→ | Step down / up one receiver bandwidth | Receiver |
| ⌘L | Listening on/off | Listen |
| ⌥⌘M | Mute | Listen |
| ⌥⌘1 to ⌥⌘6 | AM, USB, LSB, CW, NFM, WFM | Listen |
| ⌥⌘← / ⌥⌘→ | Tune the listening frequency down / up one step | Listen |
| ⌥⌘↓ / ⌥⌘↑ | Narrower / wider listening filter | Listen |
| ⌥⌘0 | Reset the listening filter to the usual width for the mode | Listen |
| ⌥⌘J | Snap the listening frequency to the nearest signal | Listen |
| ⌥⌘Z | Zoom the display to the listening frequency, and back out | Listen |
| ⌥⌘B | Zoom to the analysis band | Analysis |
| ⌘I | Inspect the selection | Analysis |
| (none) | Open the selection as bits ([bits workspace](bits-workspace.md)) | Analysis |
| ⇧⌘I | Inspect the live signal | Analysis |
| ⌥⌘L | Show the system log (in its own window) | Analysis |
| ⌥⌘S | Start or stop a scan | Analysis ▸ Scan |
| ⇧⌥⌘S | Pause or resume the scan | Analysis ▸ Scan |
| (none) | Listen for chirp sounders, and the Chirp Finder window ([chirp finder](chirp-finder.md)) | Analysis ▸ Chirp Finder |
| (none) | Find combs of evenly spaced lines, and the site noise survey ([local interference](interference.md)) | Analysis ▸ Interference |
| ⇧⌘K | Decoders window | Decode |
| (none) | Open GNSS observation files, and the Ionosphere & GPS window ([electron content](ionosphere-tec.md)) | Ionosphere & GPS |
| Click | In the Ionosphere & GPS plot: bring that satellite to the front; click an empty part to show all | |
| Space | Play / pause a recording | |

A recording's SigMF annotations are drawn as thin orange boxes on the
waterfall, with their label. Hold the pointer over one for its comment and
frequency edges, and the rest of the waterfall turns gray; where boxes overlap,
the smallest one under the pointer is meant. Annotations too close together to
tell apart (one per radar pulse, say) share one box, or the box of the whole
signal where the recording has one. Turn them off with
Analysis → Detection → Show Recording Annotations on Waterfall.

## Moving a zoomed view

While zoomed in, a plain drag or a sideways scroll moves the view inside what
the receiver already captures, without retuning. Pushing on past the edge
slides the receiver along. The edge is that of the clean part of the capture
(about 1.6 MHz of 2 MHz), not the outer strip where the receiver's filter
fades signals out; ⌘-drag still reaches that strip and never retunes. At full
span there is nothing to move, so dragging and scrolling retune as before. A
recording's view stops at its edge.

## Finer detail when zoomed

Zooming in on the main display sharpens it by itself: once the part on
screen holds fewer than about 800 FFT bins, that part gets its own finer
analysis, as a larger FFT size would give, and zooming out goes back. The
caption under the Zoom buttons shows the bin width and resolution bandwidth
(RBW) now on screen, with "(zoomed)" while the finer analysis is showing.

- New lines arrive sharp from about 0.2 s after a zoom at the latest. Lines
  already on screen keep the detail they were made with.
- Finer bins need longer samples (up to 0.2 s), so very short signals blur
  in time when zoomed far in.
- Peak Search, marker snapping, marker levels and the pointer readout use the
  finer spectrum where it is shown. Peak Search looks only at the part of
  the spectrum on screen. The receiver's own center spike is left
  out of peak searches and snapping, zoomed or not.
- The FFT size setting, detections, the carrier list and scans stay as they
  are: they work on the whole capture.
- To have zooming only enlarge, turn off Display, "Finer detail when zoomed".

## Listen Zoom

While listening, the Listen Zoom sits under the waterfall: a close-up
spectrum and waterfall centered on the listening frequency, computed from
its own FFT (30 Hz bins at a 50 kHz span on a 2 MS/s capture, where the main
display has 490 Hz bins). It uses the same colors as the main display: cyan
passband, orange listening frequency and mode, yellow analysis band. Its
header reads, left to right: the listening frequency and mode; Tune (step
down, the step, step up, To peak: onto the signal in or beside the passband, placed for the mode as
clicks are); Filter (narrower, the filter
width in cyan, wider); Span (a pop-up button). Then Snap clicks, Main: zoom here (zooms the main display in around the
listening frequency; Main: zoom out undoes it) and Window. The span is only
how much the zoom shows; the filter is what you hear. Hold the pointer still
over a control for about a second for its tooltip. The span is Auto or a fixed 5 kHz
to 1 MHz. Auto starts at four filter widths
and then keeps its span while the passband fits in it with room to spare,
so nudging the filter or switching between modes of similar width doesn't
rescale it; pick a fixed span if it should never change. Lines made before a
filter or span change stay in the zoom waterfall, drawn at their own
frequencies. The waterfall shows one line per screen pixel, newest at the
top. While the zoom is on screen, a white bracket along the top of the main
spectrum marks the span it covers. Listening and the zoom follow the tuner
shown: switching tuners puts the VFO back where it was last used on that
tuner. Fold it to its header line, or drag the grab bar along its top edge
to change its height (double-click the bar for the default). The Window button
on its header moves it, with the Listen controls, into a Listen window of
its own (for a second screen), whose title bar reads what is being heard,
for example "Listen: 103.500 MHz USB · filter 3 kHz · span 250 kHz"; Dock, or closing that window, brings them
back.

| Input on the zoom | Does |
|---|---|
| Point | Crosshair with frequency, offset from the VFO and level |
| Click | Move the listening frequency there (snaps onto a signal when Snap clicks is on) |
| Drag across the spectrum | Set a new passband over what you dragged across |
| Drag inside the passband | Move it |
| Drag an edge | Change the filter width |
| Scroll | Tune one step a notch (⇧: ten steps) |
| ⌥ Scroll | Filter width (⇧: ten steps) |
| ← / → (click the zoom first) | Tune one step (⇧: ten) |
| ↑ / ↓ (click the zoom first) | Wider / narrower filter |

Tuning steps: 10 Hz in CW, 100 Hz in USB and LSB, 1 kHz in AM, 2.5 kHz in
NFM, 50 kHz in WFM. Steps land on the step grid.

## Sidebar

Each sidebar section has a disclosure arrow. A folded section keeps one line
with its key values (for example the analysis band limits or the listening
frequency). The folded sections are remembered between launches. View → Fold
All / Open All changes them all at once.
