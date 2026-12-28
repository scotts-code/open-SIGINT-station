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
| Drag on waterfall | Slide the tuner (pans a recording) | Time × frequency box, opens to the inspector; also sets the analysis band | | Pan the view |
| Drag on spectrum | Slide the tuner | Analysis band (no time limits) | | Pan the view |
| Drag a band edge | | Move it | | |
| Drag the cyan passband | Move the listening frequency with it | | | |
| Drag the filter edge | Change the listening filter width (the grips at the top of the display show where; a narrow filter gets an 8-point grab zone each side whatever the zoom) | | | |
| Drag a marker line | Move the marker | | Move the marker | |
| Scroll sideways | Slide the tuner | | | |
| Scroll up/down | Scroll back through the waterfall history | | Fine-tune the listening frequency one step a notch | Zoom at the pointer |
| Pinch | Zoom at the pointer | | | |
| Right-click (or Control-click) | Menu: Listen Here, Tune Here, Zoom In Here, Full Span, markers, Copy Frequency | | | |

## Markers

Markers are vertical lines at a frequency. ⌥-click adds one, named with the
next free letter; there is no limit. Drag a line (plain or ⌥) to move it.

- **Readout.** The pink chip at the bottom left compares two markers: the
  newest (or last moved) against the one placed before it, unless you pick a
  reference marker (Ⓡ in the marker list). It shows Δf, plus Δt (both on the
  waterfall) or ΔdB (both on the spectrum).
- **Marker list.** The chip's list button, Analysis > Marker List…, or the
  right-click menu. Rename a marker, type an exact frequency, pick the
  reference, tune, listen or zoom there, delete it.
- **Pinned markers.** The pin protects a marker from Clear Markers and the
  chip's ⓧ. Markers are not kept between launches on their own; a saved
  analysis carries them.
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
| ⌥⌘J | Tune to Carrier Center: move the listening frequency onto the nearest signal, placed for the mode | Listen |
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

## Listen Zoom

The receiver's center frequency sets what can be heard: listening picks a
frequency inside the span the receiver is tuned to (half the sample rate
either side of the center), shown under the Listen section's VFO field as
"Receiver hears …". A frequency typed there (or picked from a marker) outside
that span is not taken: the VFO stays put and the Listen section offers
Move Receiver There, which retunes the receiver (just below the frequency on
receivers with a center spike) and listens there. If a retune leaves the VFO
far outside the span, Listen follows to the new center. If it leaves the VFO
in the filtered strip at an edge, the section and the zoom's header say
nothing is heard there, with Bring VFO Back.
"Receiver hears" is the clean part of the capture (the receiver's usable
bandwidth, 1.6 MHz at 2 MS/s); the filtered edges are left out. Sliding the
receiver keeps the VFO where it is while it stays in that part, then holds
it just inside the edge with the whole filter in. The zoom is black beyond
the capture's edges.

Back and Forward (with a Recent pop-up button) sit under the Receiver
section's frequency and the Listen section's VFO field. They step through
the receiver and listening frequencies visited this session; a drag or a run
of quick changes counts as one step. Going back to a listening frequency the
receiver no longer covers moves the receiver there too.

The Receiver section's Gain block lists the receiver's gain stages top to
bottom in the order the signal meets them, built from what the receiver
has. The receiver's own stages sit in a light outlined box titled "In the
RSPduo" (or the receiver's model). RSPduo: the notch filters (MW and FM
broadcast, DAB; Hi-Z has its own MW notch), LNA state (the front end),
Receiver AGC and IF gain, then the ADC overload line, last because the
converter is the last stage. HackRF One: RF amp, then Gain (IF plus
baseband). The app adds no gain of its own before the display; Listen's AGC
and volume stay in Listen.

**Listen picks a mode.** Listen on a carrier in the Detections list, and
Listen Here on the waterfall or a marker, set the Listen mode and filter to
suit the signal: what the app measured first (AM, FM narrow or wide by its
width, a carrier or keying as CW, data or voice as the band's sideband),
then the band plan's usual mode there. Otherwise the mode stays. A short
note under the mode says which ("NFM: measured as FM"); picking a mode
yourself clears it, and nothing changes your pick afterwards.

**Receiver follows Listen** (a switch under the VFO field): tune Listen
anywhere the receiver can reach and the receiver comes along, parked to one
side of the signal (below it by Move Receiver Away's offset; above it at the
receiver's tuning limit) so its center spike stays off it. Moves that stay
clear inside "Receiver hears" leave the receiver alone. Retuning the receiver
carries Listen along by the same shift. Off for recordings.

In NFM the Listen section shows "Access tone (CTCSS)": the steady low tone
(67 to 254.1 Hz, often called PL) many repeaters send under the voice, read
from the audio by itself and shown only when one standard tone is clearly
there, such as "107.2 Hz"; otherwise "none heard".

While Receiver AGC is on, the IF gain slider is greyed out and follows the
gain the AGC is using, as the receiver reports it, with "AGC: 38 dB less"
under it (updated twice a second). Turning AGC off keeps that gain.

IF gain slides right for more gain. Its number is SDRplay's gain reduction
(what SDRplay's own software calls it), shown as "48 dB less", so 48 means
48 dB less than full IF gain. Saved settings and recordings keep the same
number.

The overload line reads "No ADC overload" in grey, or in red "ADC overload:
turn down IF gain" (with Receiver AGC on: "turn down the LNA (state N)",
naming the next state; HackRF: "turn down Gain"). Its tooltip gives the next
step if it doesn't clear (turn down the LNA too, or switch on a notch). It
watches the analog-to-digital converter only: an overload earlier, in the
front end, is not detected. Signs of one are signals where there shouldn't
be any, and signals that drop by much more than the gain change when LNA
state goes up one step. It stays one line either way, so nothing moves.

On the RSPduo, LNA state is a pop-up button listing only the states that
exist at the receiver's frequency and input (10 at 60 to 420 MHz, 7 below
60 MHz, 5 on Hi-Z), each saying what it does: "0: full gain", "3: 18 dB less
gain". The figures are SDRplay's nominal values unless a guided level
calibration covers that state and state 0 at the current frequency and
gain, in which case the measured figure is used; the tooltip says which.
Retuning where the chosen state doesn't exist lowers it to the highest that
does.

While listening, the Listen Zoom sits under the waterfall: a close-up
spectrum and waterfall centered on the listening frequency, computed from
its own FFT (30 Hz bins at a 50 kHz span on a 2 MS/s capture, where the main
display has 490 Hz bins). It uses the same colors as the main display: cyan
passband, orange listening frequency and mode, yellow analysis band. Its
header reads, left to right: the listening frequency and mode; Tune (step
down, the step, step up, Center (⌥⌘J, Listen → Tune to Carrier Center; its tooltip calls it To carrier center): moves
the listening frequency onto the nearest signal in or beside the passband,
at the right spot for the mode: AM and CW on the carrier (CW only on a
narrow tone), NFM and WFM in its middle, USB and LSB at the suppressed
carrier 300 Hz outside the voice; over plain noise it does nothing. It
centres on the signal rather than jumping to the highest point, unlike
the main display's peak search); Filter (narrower, the filter
width in cyan, wider); Span (a pop-up button). Then Snap clicks, Main: zoom here (zooms the main display in around the
listening frequency; Main: zoom out undoes it) and Window. The span is only
how much the zoom shows; the filter is what you hear. Its buttons are
outlined, so it is clear where each one is. Hold the pointer still over a
control for about a second for its tooltip, which starts with the control's
name on a line of its own (useful when a narrow window shows icons only). The span is Auto or a fixed 5 kHz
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
| Click | Move the listening frequency there (snaps onto a signal's center when Snap clicks is on; a click inside the passband of the signal you're already centered on goes to that exact spot). Clicks, drags and steps stop at the edge of "Receiver hears" |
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
