# Mouse and keyboard controls

open-SIGINT-station groups pointer commands by modifier key, so each kind of
command stays together. Everything works with a trackpad (no middle button).
Hold a key over the display to see its commands: the display gets a colored
outline and a badge, and the status bar lists what the mouse does.

## Pointer

| Input | Plain (navigate, listen) | ⇧ Shift (analyze) | ⌥ Option (measure) | ⌘ Command (view) |
|---|---|---|---|---|
| Click | Set the listening frequency (while listening) | | Place marker A, then B | |
| Double-click spectrum | Retune the receiver there | | | |
| Drag on waterfall | Slide the tuner (pans a recording) | Time × frequency box, opens to the inspector; also sets the analysis band | | Pan the view |
| Drag on spectrum | Slide the tuner | Analysis band (no time limits) | | Pan the view |
| Drag a band edge | | Move it | | |
| Drag the filter edge | Change the listening filter width | | | |
| Scroll sideways | Slide the tuner | | | |
| Scroll up/down | Scroll back through the waterfall history | | | Zoom at the pointer |
| Pinch | Zoom at the pointer | | | |
| Right-click (or Control-click) | Menu: Listen Here, Tune Here, Zoom In Here, Full Span, markers, Copy Frequency | | | |

Markers show Δf, plus Δt (both on the waterfall) or ΔdB (both on the spectrum).
Control is never used as a modifier, because Control-click is a right-click on a Mac.

## Keyboard (menu bar)

| Shortcut | Command | Menu |
|---|---|---|
| ⌘O | Open Recording (SigMF, or a raw IQ file: see [raw IQ import](raw-iq-import.md)) | File |
| ⇧⌘R | Record IQ / Stop | File |
| ⌘= / ⌘- | Zoom in / out | View |
| ⌘[ | Zoom back | View |
| ⌘0, or Esc while zoomed | Full span | View |
| ⌥⌘P | Peak hold | View |
| ⌘R | Rescan for receivers | Receiver |
| ⌘. | Stop the receiver | Receiver |
| ⌘← / ⌘→ | Step down / up one receiver bandwidth | Receiver |
| ⌘L | Listen on/off | Audio |
| ⌥⌘M | Mute | Audio |
| ⌥⌘1 to ⌥⌘6 | AM, USB, LSB, CW, NFM, WFM | Audio |
| ⌥⌘B | Zoom to the analysis band | Analysis |
| ⌘I | Inspect the selection | Analysis |
| (none) | Open the selection as bits ([bits workspace](bits-workspace.md)) | Analysis |
| ⇧⌘I | Inspect the live signal | Analysis |
| ⌥⌘L | Show the event log (in its own window) | Analysis |
| ⌥⌘S | Start or stop a scan | Analysis ▸ Scan |
| ⇧⌥⌘S | Pause or resume the scan | Analysis ▸ Scan |
| ⇧⌘K | Decoders window | Decode |
| Space | Play / pause a recording | |

A recording's SigMF annotations are drawn as thin orange boxes on the
waterfall, with their label; hold the pointer over one for its comment and
frequency edges. Turn them off with Analysis → Detection → Show Recording Annotations on
Waterfall.

## Sidebar

Each sidebar section has a disclosure arrow. A folded section keeps one line
with its key values (for example the analysis band limits or the listening
frequency). The folded sections are remembered between launches. View → Fold
All / Open All changes them all at once.
