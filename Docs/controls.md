# Mouse and keyboard controls

open-SIGINT-station groups pointer commands by modifier key, so each kind of
command stays together. Everything works with a trackpad (no middle button).
Hold a key over the display to see its commands: the display gets a colored
outline and a badge, and the status bar lists what the mouse does.

## Pointer

| Input | Plain (navigate, listen) | ⇧ Shift (analyze) | ⌥ Option (measure) | ⌘ Command (view) |
|---|---|---|---|---|
| Click | Set the listening frequency (while listening; snaps onto a signal within 8 points when Settings > Display > Snap Listen clicks to signals is on, placed for the mode: AM/CW on the carrier, NFM/WFM in its middle, USB/LSB at the suppressed carrier beside the voice) | | Add a marker (A, B, C…) | |
| Double-click spectrum | Retune the receiver there | | | |
| Drag on waterfall | Slide the tuner; while zoomed, move the view first (see [Moving a zoomed view](#moving-a-zoomed-view)) | Time × frequency box, opens to the inspector | | Pan the view |
| Drag on spectrum | The same | Analysis band (no time limits) | | Pan the view |
| Drag a yellow analysis band line, on the spectrum | | Move it | | |
| Drag the cyan passband | Move the listening frequency with it | | | |
| Drag the filter edge | Change the listening filter width (the grips at the top of the display show where; a narrow filter gets an 8-point grab zone each side whatever the zoom) | | | |
| Drag a marker line | Move the marker | | Move the marker | |
| Scroll sideways | The same (⇧ with a mouse wheel) | | | |
| Scroll up/down | Scroll back through the waterfall history | | Fine-tune the listening frequency one step a notch | Zoom at the pointer |
| Pinch | Zoom at the pointer | | | |
| Right-click (or Control-click) | Menu: Listen Here, Tune Here, Zoom In Here, Full Span, markers, Copy Frequency | | | |

## Band plan bars

Up to five narrow bars lie between the spectrum and the waterfall. Switch
each with View > Band Plan Bars, or in the sidebar's View tab, under
Spectrum > Band plan bars. The last one, the Memory bar, is described in [Memories](memories.md).

- **Band names** says what a stretch is used for, such as 2 meter amateur.
- **Expected modes** says what is usual there: CW, data, LSB or USB voice, AM, FM. The color
  shows the kind of signal. A solid white line is where the FCC's amateur
  rules change, and a dotted edge is a voluntary band plan.
- **Channels** marks single frequencies such as FT8 or a calling frequency,
  and the oceanic air route frequencies, and every channel of CB, FRS, GMRS, MURS, marine, weather radio and TV. Only the
  best known have names; numbers appear for all when you zoom in. The bar
  shows only when the receiver's span has channels.
- **Mine** holds everything you added or imported in the Band Plan window, so
  it never hides the built-in plan. It shows only when the receiver's span has
  some of it. A built-in entry you changed stays on its own bar, with a thin
  line under it.
- **FRS and GMRS** share channels 1 to 22. A box around a number marks the
  eight channels only GMRS has: 15R to 22R, the repeater inputs.
- **Colors:** View > Band Plan Bars > Band Plan Colors, Spectrum > Band plan bars, or Colors in the
  Band Plan window's toolbar. The schemes are Clear, Light Bands, Vivid, Cool and
  Warm, Color-Blind Safe and Muted. One choice serves the bars and the window.
- **Color key:** View > Band Plan Bars > Band Plan Color Key, or click a tag at the left of the
  bars.
- **They are a guide, not a detection.** Nothing on them comes from the signals
  you receive. The entries are in the [band plan](band-plan.md).
- **Point at a bar** for the range, how binding it is and its source. Click to
  keep that open; Zoom to This shows the stretch without retuning.
- **Listen Here**, in the details, listens with the mode and filter usual
  there. The receiver moves only if it can't hear that frequency now. It is
  off in private bands. Clicking a bar never retunes; only a double-click on
  the Memory bar does.
- **QRP** means low power: by custom, 5 W or less for CW and 10 W peak or less
  for SSB.
- Labels shorten, share one label ("FT8, JS8") or disappear when there is no room. "4 uses, zoom in" means
  several narrow stretches share the space.
- Dragging, ⇧-drag and ⌥-click on the bars work as on the spectrum.

While a decoder is switched on, one more bar, **Decode**, shows the running
decoders' names in violet: filled while reading a signal, outlined while
waiting for one. Click a name to see what it has read in the Decode panel, or the tag
at the left to open the panel. View > Decoder Marks, or the Spectrum section in the sidebar's View tab, hides the
bar and the violet lines; decoding goes on. See [where it is decoding](decoders.md#in-the-app).

## Decode panel

The **Decode** panel is at the bottom of the main window, under the waterfall and the
Listen Zoom. With no decoder running it is one line.

- **Add Decoder** starts a live decoder. Those that can read something now come
  first, each with its place: "FT8, at 7.074 MHz". The others can be started too;
  their tab then says what they need.
- Each running decoder has a tab. Its dot is filled while the decoder reads a signal,
  and a triangle means it cannot read where the receiver is now.
- Under the tabs are the exact band and what the decoder is doing, then its text, newest at the
  top. Scroll down to read older lines and the text stands still; **Show 3 New** goes back to the top. CW, RTTY, PSK31 and MFSK16 flow as one text, with a
  new heading after a minute's pause or a move of 100 Hz or more. Their newest line is at the top too.
- **Listen Here** tunes Listen to the decoder's frequency, **Copy Text** copies the text
  with its times, oldest first, **Show in Window** opens the Decoders window, and **Stop** ends the decoder.
- Drag the panel's top edge to change its height; double-click the edge for the default
  height. The disclosure triangle folds it to its tabs. View > Decode Panel hides it.
  Decoding goes on in both cases.

## Band Plan window

View > Band Plan (⇧⌘B) opens the whole [band plan](band-plan.md), from 10 kHz to
6000 MHz, to look around in. Browsing never moves a receiver.

- **Moving around:** drag the white box in the strip at the top, or use Whole
  Range, HF, VHF, UHF and Show Receiver. In the larger picture, scroll to zoom,
  drag to move, and double-click an entry to zoom to it.
- **Search:** type a name, a channel ("marine 16"), a tag ("railroad") or a
  frequency ("146.52", "518 kHz"). Pick a tag to see everything that has it.
  Matches keep their color and the rest turns gray. Click the empty field, or
  its magnifying glass, for the last 10 searches.
- **Only in view** lists only the results in the stretch shown. Clicking one then
  selects it without zooming, so the list stays; double-click it in the picture,
  or use Zoom to This, to go there.
- **Receivers:** each attached receiver has a row. Gray is what it can tune,
  light blue what it receives now. An
  entry's details say when it is out of range. **Only in range** leaves out
  what no attached receiver can tune: it goes from the list and turns gray.
- **Tune Here** moves the open receiver so that it receives the selected
  frequency. **Listen Here** also listens there, with the usual mode and filter.
- **Editing:** the + button below the list adds a band, an expected use or a
  channel. Edit, in an entry's details, changes that one. The bars above the
  waterfall show the result at once: what you add is in the Mine row, and a changed
  built-in entry stays in its row with a thin line under it. Revert to Built-In
  undoes a change. Both it and Delete ask first.
- **Context menu:** right-click or Control-click an entry, in the list or in
  the larger picture, for Zoom to This, Tune Here, Listen Here, Edit and Delete.
- **Import and Export**, in the … button beside it, share your entries as
  a file: Export Listed Entries saves those of yours in the list now, after the
  search, tag, Only in range and Only in view; Export All My Entries saves every one. Built-in
  entries are not in the file. Import says how many entries it would add or
  replace before it does.

## Selections

⇧-drag draws a box on the waterfall: a selection. Boxes are named Selection
1, Selection 2 and so on, each in its own color, and there can be several.

- **Its edges and size show while you draw.** A label at the box gives its low
  and high frequency, and under them how much time and frequency it covers
  and the space its raw signal will take. Zoom in to set the edges more
  finely: the label then shows more decimals. The space
  depends on the time only, because the whole captured span is kept however
  narrow the box is. The finished box shows its time beside its name.
- **Its signal stays with it.** The box's raw signal is copied out of the raw
  IQ buffer when you draw it, so every tool can use it for as long as the box
  is there, even after you close the receiver or recording.
- **Its details are at the right.** The [details pane](#details-pane) shows the
  active box close up, its measurements and its buttons. With the pane closed
  the same buttons are in a tool bar beside the box. Where this page says the
  box's tool bar, either is meant.
- **The active box** has the details and is the one ⌘I and ⌥⌘A use. Click a
  box's name to make it active. With several boxes, the menu commands list
  them so you can choose.
- **Narrow it down in the Inspector.** ⇧-drag a smaller box on the
  Inspector's waterfall. The plots, measurements, Listen and Save I/Q then use
  only that part. **Back to All of Selection 1** returns to the whole box, and
  **Turn Part into New Selection** turns the part into a selection of its own.
- **Windows** show their box's name. Click the name in a window to go to the
  box. Each box has its own Radar Analysis window.
- **From one tool to the next.** The tool bar and the Inspector have a Radar
  Analysis button, and the Radar Analysis window has an Inspect button. Each
  goes to the same box's window and opens it if needed.
- **Listen and Play in the Inspector.** **Listen** listens live at the box's
  band, with the mode and filter that suit the signal: the type Measure
  matched it to (such as FM broadcast or NOAA Weather Radio), else what the
  band plan says is usual there. **Play** plays the box's saved I/Q instead,
  demodulated the same way, while the receiver keeps running; press it again
  (**Stop**) to stop. Both follow the privacy rules, as listening live does.
  Measure also lists a narrow FM signal's **Access tone (CTCSS)**, the steady
  low tone that opens a repeater, when it can read it for sure.
- **A box can be without raw signal** when it lies below the raw IQ limit
  line, or on lines of a recording you have closed. Its label, its
  name and the menus say "no raw signal". While a recording is open, boxes on
  it read their signal from its file, so there is no limit line. Track Sweep still works on it.
- **While the waterfall is paused**, the raw signal of what it shows is kept
  past the raw I/Q buffer, so a box drawn minutes later still works. The app
  copies what the buffer holds when you pause, and more when you scroll to
  newer lines. **Raw signal kept while paused**, in
  Settings > Files, sets the most it may take: 4 GB unless you change it, up to
  32 GB, or Off. It always leaves 10 GB of the drive free, whatever the limit
  is, and the section says when not everything could be kept. **Live** frees
  it; boxes drawn meanwhile keep their own copy. Signal that arrives and
  leaves the buffer while you are paused on older lines is not kept.
- **Boxes stay** until you discard them or quit, also when you draw another
  or close their windows. The tool bar's **Discard Selection** removes the
  box, and its raw signal 5 minutes later (see [Undo](#undo)); the ✕ beside it only hides the box and keeps its
  signal. You can also discard a box by right-clicking its name, or in
  Analysis > Selections. A discarded box's number is not used again.
- **Hide.** ✕ or Esc takes the box off the waterfall and keeps its signal.
  Analysis > Selections shows it again.
- **Space.** The tool bar says how much the box takes, and all boxes together.
  Analysis > Selections, also under Raw Signal in the sidebar's Signals tab,
  discards one or all of them. The copies are temporary files on the
  internal drive that vanish 5 minutes after the box is discarded, or when
  the app quits. In a
  band where recording is not allowed they are kept in memory only.
- **When you quit**, the app lists the selections so you can tick the ones to
  save as recordings; those already saved are marked. Return, or closing that window, discards the others.

You can also press Save I/Q at any time to keep a selection for good. The
button then reads **Saved**, grayed out, in the tool bar and in the box's
Inspector, and the folder button beside it shows the file in Finder. It is
**Save I/Q** again for another box, for a smaller part chosen in the Inspector,
or when the file is gone. Saving an analysis is separate and always possible.

The file's name gives when the signal was received, in UTC, and its center
frequency. For a box on a recording that you play back, that is the recording's
own time, if the recording says when it was made. The Inspector, Radar Analysis
and the main waterfall use the same time.

## Playing a recording

The bar at the bottom plays and pauses (Space) and has a slider for the place
in the recording. Beside it are when that part was recorded and the time
played. It works like a video player's: while you drag the slider, the
waterfall and the spectrum show the place it is at, and the text says how far
back or ahead you are going and to what time. Let go, and the recording carries
on from there: playing if it was playing, or paused on the new picture until
you press play.

Above the slider is an overview of the whole recording: time from left to right,
the highest frequency at the top, and a white line at the place shown. Click or
drag on it to go to a moment. Of a long recording it is made from short samples
spread over the file, so a short burst can be missing from it; the text beside
it says how much of the file it samples.

In a very wide recording, or with a large FFT, the picture can look rougher
while you drag. It sharpens when the slider rests or you let go.

New lines come in at the top. A dotted line on the waterfall marks where the
part you moved to begins, and where the recording started over by itself: the
times don't carry on across it. You can draw a box on any part of the waterfall
while the recording is open, also on a part you only moved to: its raw signal
is read from the recording's file. A recording that doesn't say when it was
made shows the time from its start instead.

## The Inspector's waterfall

Click for straight cuts through a point, drag a line at any angle to see the
level along it (hold ⌥ to keep it flat or upright), and ⇧-drag to narrow down.
Every line uses all of the signal in its stretch of time, up to 1,200 lines, so
a smaller box also shows finer detail in time. The scale at its left shows the
time of day, or the time since the box starts when the marks are less than a
second apart. The line under the window's title adds the date when that isn't
today, and names the file only while it holds exactly the part shown. Above it:

- **Smoothing** averages neighboring frequencies and times. The noise settles,
  so a faint signal that is wide and lasts a while stands out. Narrow lines
  and short clicks blur. It changes the picture only, not the measurements.
- **Level noise** makes the background equally bright at every frequency, so
  steady lines and slopes don't use up the colors. A signal that is on for more
  than about three quarters of the box's time fades too, so draw the box with
  some time before and after a burst. It changes the picture only.
- **Colors…** opens the color settings, the same ones as for the main waterfall
  (see Waterfall colors below). They are for this waterfall only.
- **Shape** keeps the box's own shape, as it looked on the main waterfall when
  the Inspector opened, or stretches it to fill the window. A very narrow or
  very short box is widened enough to use, and a note says by how much.

**Waterfall colors.** **Auto range** and, next to it, **Colors…** are in the
sidebar's View tab, under Waterfall, for the main waterfall, and above the
waterfall in an Inspector. They are the same controls in both places, and each waterfall keeps its
own settings. They change the picture only, not the measurements.

- **Auto range** fits Darkest and Brightest to the signal. Moving either turns
  it off. The grayed-out sides of a saved box don't count.

**Colors…** opens the rest:

- **Color scheme** is the set of colors. An Inspector starts with the main
  display's. The bar under it shows the colors from darkest to brightest.
- **Darkest** and **Brightest** are the levels of the two ends. Bring Brightest
  down towards the noise to show faint signals.
- **Midtones** is the level that gets the middle color, as the middle handle of
  Levels does in an image editor. Further left, weak signals get more of the
  colors; further right, strong signals do. It keeps its place between the two
  ends when they move.
- **Reset to Defaults** puts back these settings, turns Auto range on and changes
  no others.

Listen Zoom and the scan picture use the main waterfall's scheme and midtones,
and fit their range by themselves.

**Find Repeats**, under the waterfall, looks for a signal that sends the same
thing again and again, such as the sweeps of an over-the-horizon radar, even
when it is weaker than the noise. It gives the length and number of the repeats
and shows one before and after adding them all together
([weak signals](weak-signals.md)). It uses the raw signal of the box, up to
100 kHz wide and the first 30 seconds, and changes nothing else.

**Playing back a saved box.** The file holds the box's own band and, beyond
it on both sides, only what the cutting filter left. Those sides are grayed
out on the spectrum and the waterfall, with a line at each edge, and say
"Processing artifacts: do not use". A new selection or analysis band stops at
the edges. A little real signal can show just past them, but the filter has
already weakened it. Where a side is too narrow for the words, point at it to
read them.

### Zoom, grid and scales

Zoom shows a part of the box closer, worked out again from the raw signal, so
it shows detail that the whole box blurs. It changes only the view: Measure,
Listen and Save I/Q keep to the box. To use only a part, ⇧-drag a smaller box,
which works in a zoomed view too.

- **Pinch** zooms in time and frequency at the pointer. So do **−** and **+**, about
  the middle.
- **⌘-scroll** zooms in frequency only, **⌥⌘-scroll** in time only, as on the
  main waterfall.
- **Scroll** moves a zoomed view.
- **Whole Box** or **Esc** goes back.

The FFT size follows the zoom, so that time and frequency are equally sharp;
you can pick another. With a fixed color range, a closer view can come out
darker or brighter, because the noise in each frequency step changes with the
FFT size. Auto range fits it again. No view can separate two things closer in
both time and frequency than about one cycle, so the zoom stops where there is
nothing more to see.

- **Grid** lays lines at round times and frequencies over the waterfall. The
  steps follow the zoom.
- **Scales** set to Actual shows time of day and frequency. Set to From start
  and center, it shows the time since the box starts and the distance from the
  center of the signal picked in the list, or of the box if none is picked.

## Analysis band

Two yellow lines, with the name "Analysis band" on the spectrum, limit what the
side plot, Inspect Band Live and live radar analysis look at. You need them
only for that: a box on the waterfall has limits of its own.

- **Set it:** ⇧-drag on the spectrum, or use Analysis in the
  sidebar's Signals tab. To take over a box's limits, choose Use as Analysis Band in the
  box's tool bar.
- **Type it:** the same section has the band's edges (From, to), its Center, and
  its Width, a slider with a number field like the Listen filter's. Change any
  one and the others follow. An edge leaves the other edge alone, unless you
  type it past that edge: then the whole band moves and keeps its width. The
  center keeps the width, and the width keeps the center. Edges and center are
  in MHz; a width takes `25k` or `1.2M`, and a number alone is in Hz. Typing in
  the empty fields turns Auto off.
- **Move a line:** ⇧-drag it on the spectrum, where it has a grip at the top.
  On the waterfall a ⇧-drag always draws a box, also over a line.
- **Remove it:** ✕ beside its name, Analysis > Remove Analysis Band, or the
  right-click menu.
- **Without one,** the side plot and Inspect Band Live look at the active box,
  or with no box at everything on screen. ⌥⌘B then zooms to the box.

## Markers

Markers are vertical lines at a frequency. ⌥-click adds one, named with the
next free letter; there is no limit. Drag a line (plain or ⌥) to move it:
the pointer turns into a two-way arrow over a line you can drag, and into a
"not allowed" sign over a locked one. The line is what you drag, not the
measurement bar or its text.

- **Readout.** The dark chip at the bottom left of the spectrum
  compares two markers: the newest (or last moved) against the one placed
  before it, unless you pick a reference marker (Ⓡ in the marker list). It
  shows Δf, plus Δt (both on the waterfall) or Δpk, the difference between
  the two signals' peaks (both on the spectrum), or it says which marker has
  no signal. Levels are averaged over the last second and refreshed twice a
  second, the same reading in the chip, the bar and the list. "No signal"
  comes or goes only once the change has lasted 1.5 seconds. Inside a signal
  that fills most of the display, the level is compared with the quieter part
  of the band. Two markers in one signal each read the part around them
  (1/50 of the display), so you can compare its two ends. The diamonds on
  the trace move with every line. A marker outside what the receiver covers
  reads "not received": then Δf still holds, but there is no measurement bar
  and no power for the band between.
- **Marker list.** A click anywhere on the chip except its ⓧ, Analysis > Marker List…, or the
  right-click menu. Rename a marker, type an exact frequency, pick the
  reference, tune, listen or zoom there, delete it. The list stays open while
  you work on the display or in another app; close it with its ⓧ, Esc, or another
  click on the chip. While zoomed, Esc closes the list first.
- **Clearing markers.** The chip's ⓧ, the marker list and the menus offer two
  clears. Clear Other Markers leaves the two being measured, those with a
  kept measurement bar, and locked ones. Clear All Markers leaves only locked
  ones. Undo Clear Markers in the same places brings them back, also when
  you have changed other things since.
- **Locked markers.** The padlock in the marker list locks a marker: it can't
  be dragged, renamed, retyped, deleted or cleared until you unlock it. Its
  line is solid instead of dashed. Peak Search leaves it and places a new
  marker, measured from it. Markers are not kept between launches on their
  own; a saved analysis carries them.
- **Check Signal.** In a marker's ⋯ menu, or Check Signal Here in the
  right-click menu. It moves the receiver a few kilohertz for about two
  seconds and tells from how the line moves whether it is a false copy the
  receiver makes. See [Is it a real signal?](interference.md#is-it-a-real-signal).
- **Two marks of one line.** A marker remembers where the receiver was tuned.
  Mark a peak, retune, and mark the same peak again: the marker list says how
  far each moved and what that means. Marks from tunings too far apart to show
  the same line are not compared.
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

## Undo

Edit > Undo (⌘Z) takes back your last change on the display, and Edit > Redo
(⇧⌘Z) makes it again. The menu names the change, such as Undo Move Marker.
The last 50 changes are kept until you quit. It works on:

- **Markers and measurement bars:** adding, moving, renaming, locking,
  deleting and clearing them.
- **The analysis band:** setting, moving and removing it.
- **Background zones:** adding, picking, removing and clearing them.
- **Selections:** drawing, hiding and discarding a box, or all of them.
- **Detected events:** clearing the list.

A drag is one change, however far it went. A discarded box keeps its raw
signal for 5 minutes, or less when a new box needs the room. Undo after that
brings back the box without its raw signal, unless the raw I/Q buffer still
has it. Analysis > Selections shows how much space discarded boxes still take.

Opening a saved analysis that replaces the markers, the band or the zones ends
Undo for earlier changes to them. Tuning, gain and other receiver settings are
not part of Undo. While you type in a field, ⌘Z takes back the typing.

## Menus

Between View and Window, the menu bar has five menus:

| Menu | What is in it |
|---|---|
| Receiver | Choosing, starting and stopping a receiver, bands, Scan, Calibration |
| Listen | Listening, its mode, tuning and filter, memories, Listen Zoom |
| Analysis | Boxes, markers and measurements, Detection, Radar |
| Decode | The live decoders, and decoding a box or a recording |
| Tools | Monitoring, Propagation, Ionosphere & GPS, Chirp Finder, Interference, Self-Test, the system log |

A command that can't be used at the moment is gray and keeps its place.

## Keyboard (menu bar)

| Shortcut | Command | Menu |
|---|---|---|
| ⌘O | Open Recording (SigMF, or a raw IQ file: see [raw IQ import](raw-iq-import.md)) | File |
| ⌘S | Save Analysis (markers, bands, zoom and so on, by name: see [saved analyses](analysis-sessions.md)) | File |
| ⌘, | [Settings](settings.md): the save folder, where decoders look, downloads and other choices made once | app menu |
| ⇧⌘O | Open Analysis | File |
| ⇧⌘R | Record I/Q / Stop | File |
| ⌘Z / ⇧⌘Z | [Undo / Redo](#undo) a change on the display | Edit |
| ⌘= / ⌘- | Zoom in / out | View |
| ⌘[ | Zoom back | View |
| ⌘0, or Esc while zoomed | Full span | View |
| ⌥⌘[ / ⌥⌘] | More / less time on screen (the waterfall's time scale) | View |
| ⌥⌘P | Peak hold | View |
| ⇧⌘B | Open the [Band Plan window](#band-plan-window) | View |
| ⌘R | Look for receivers | Receiver |
| ⌘. | Stop the receiver | Receiver |
| ⌘← / ⌘→ | Step down / up one receiver bandwidth | Receiver |
| ⌘1, ⌘2, ⌘3 | Sidebar tab: Radio, View, Signals | View |
| ⌃⌘S | Hide or show the [sidebar](#sidebar) | View |
| ⌥⌘I | Hide or show the [details pane](#details-pane) | View |
| ⌘L | Listening on/off | Listen |
| ⌘D | Save Memory | Listen |
| ⌃⌘↑ / ⌃⌘↓ | Previous / next [memory](memories.md) in the chosen bank | Listen ▸ Memories |
| ⌃⌘1 to ⌃⌘6 | Jump to the memory on a quick button | Listen ▸ Memories |
| ⌥⌘M | Mute | Listen |
| ⌥⌘1 to ⌥⌘8 | AM, USB, LSB, CW, NFM, WFM, D-STAR, FreeDV | Listen ▸ Mode |
| ⌥⌘← / ⌥⌘→ | Tune the listening frequency down / up one step | Listen |
| ⌥⌘↓ / ⌥⌘↑ | Narrower / wider listening filter | Listen |
| ⌥⌘0 | Reset the listening filter to the usual width for the mode | Listen |
| ⌥⌘J | Tune to Carrier Center: move the listening frequency onto the nearest signal, placed for the mode | Listen |
| ⌥⌘Z | Zoom the display to the listening frequency, and back out | Listen |
| ⌥⌘B | Zoom to the analysis band, or without one to the active box | Analysis |
| ⌘I | Inspect the selection | Analysis |
| (none) | Open the selection as bits ([bits workspace](bits-workspace.md)) | Analysis |
| ⇧⌘I | Inspect the live signal | Analysis |
| ⌥⌘L | Show the system log (in its own window) | Tools |
| ⌥⌘S | Start or stop a scan | Receiver ▸ Scan |
| ⇧⌥⌘S | Pause or resume the scan | Receiver ▸ Scan |
| (none) | Listen for chirp sounders, and the Chirp Finder window ([chirp finder](chirp-finder.md)) | Tools ▸ Chirp Finder |
| (none) | Find combs of evenly spaced lines, and the site noise survey ([local interference](interference.md)) | Tools ▸ Interference |
| ⇧⌘K | Decoders window | Decode |
| (none) | Open GNSS observation files, and the Ionosphere & GPS window ([electron content](ionosphere-tec.md)) | Tools ▸ Ionosphere & GPS |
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

## More or less time on the waterfall

The pop-up button at the bottom right of the waterfall, "Time on screen",
says how many lines each row of the waterfall stands for and, in parentheses,
how much time that shows: "4 lines/row (2 min 17 s)". Each choice has twice as
many lines as the one before; the time also depends on the window's height and
the lines per second. Stretched the other way it reads "1 line over 2 rows".
Choose more to see many minutes at a
glance, or less to stretch the lines out. ⌥⌘-scroll over the waterfall does
the same and keeps the moment under the pointer in place, as do More Time on
Screen (⌥⌘[) and Less Time on Screen (⌥⌘]) in the View menu.

- Lines already on screen change too, back as far as the history goes. How
  much history there is depends on the depth setting. What is recorded or
  kept does not change, so going back shows every line again.
- With more time on screen, each row stands for several lines. A row averages
  the power over about a second at a time and shows the strongest of those
  seconds, so a faint signal lasting a second or two stands out and a short
  click stays visible. A row is therefore a little brighter than a plain
  average of its lines.
- Selections, markers, detections, time labels and the pointer readout follow
  the time scale. A live view stays live.

## Finer detail when zoomed

Zooming in on the main display sharpens it by itself: once the part on
screen holds fewer than about 800 FFT bins, that part gets its own finer
analysis, as a larger FFT size would give, and zooming out goes back. The
caption under Spectrum in the sidebar's View tab shows the bin width and resolution bandwidth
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
- To have zooming only enlarge, turn off Spectrum, "Finer detail when zoomed".

## Listen Zoom

The receiver's center frequency sets what can be heard: listening picks a
frequency inside the span the receiver is tuned to (half the sample rate
either side of the center), shown in the sidebar's Listen section as
"Receiver hears …". A frequency typed in the toolbar (or picked from a marker) outside
that span is not taken: the VFO stays put and a bar above the spectrum offers
Move Receiver There, which retunes the receiver (just below the frequency on
receivers with a center spike) and listens there. If a retune leaves the VFO
far outside the span, Listen follows to the new center. If it leaves the VFO
in the filtered strip at an edge, that bar and the zoom's header say
nothing is heard there, with Bring VFO Back.
"Receiver hears" is the clean part of the capture (the receiver's usable
bandwidth, 1.6 MHz at 2 MS/s); the filtered edges are left out. Sliding the
receiver keeps the VFO where it is while it stays in that part, then holds
it just inside the edge with the whole filter in. The zoom is black beyond
the capture's edges.

Back, Forward and the recent frequencies are in the arrow menu beside each
frequency in the toolbar. They step through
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
note under the mode says it was automatic and why ("Set to NFM, 12.5 kHz automatically: measured as FM"); picking a mode
yourself clears it, and nothing changes your pick afterwards.
With D-STAR picked, a signal that could be D-STAR (narrow FM or data, where
D-STAR may be decoded) keeps it, and the note says so. With FreeDV
picked, a signal that measures as USB or LSB keeps FreeDV.

**S meter.** The Listen section shows the strength of the signal in the
filter the way a radio's S meter does, with the exact dBm beside it. S9 is
−73 dBm below 30 MHz and −93 dBm above 144 MHz, and each S unit is 6 dB
(IARU Region 1 recommendation R.1, which says nothing for 30 to 144 MHz;
the app uses −93 dBm there too). Above S9 it reads "S9 + 17 dB".

- The dim part of the bar is noise and the bright part is the signal above
  it. The thin mark holds the peak for a second, then falls. The numbers
  follow that mark and change twice a second.
- "13 dB SNR" is how far the signal is above the noise in the filter,
  judged from the quiet parts of the spectrum on both sides. Dashes mean
  only noise is there.
- The reading stays put when you turn the receiver's gain up or down, by
  hand or with Receiver AGC.
- "about S7" means an estimate, because there is no level calibration at a
  gain near this one. **Calibrate…** opens the Level Calibration tab. See
  [signal chain and calibration](signal-chain-and-calibration.md).
- Receivers that don't report their gain, and recordings without a
  calibration, show dBFS in place of S units.
- **Squelch** sits on the same scale: turn it on, then drag the pointer
  under the bar to where the sound should open. It holds that strength when
  the gain changes. The bar is gray while the squelch is closed.
- "Overload: gain down" shows while the receiver is overloaded and for 3
  seconds after.

A small version follows the frequency in the Listen Zoom line: SNR, bar,
S value. In a very narrow window it gives way to the buttons.

**FreeDV voice.** This is digital voice used on the ham bands, mostly on
14.236 MHz. Pick FreeDV in Listen, then choose a frequency from the FreeDV
Frequencies menu, set its dial frequency, or click the signal: the app finds
the exact middle. It plays FreeDV's RADE voice, V1 and V2 (FreeDV 2.0 and
later), and logs each transmission in the Decoders window. V2 call signs show
5 to 15 seconds into a transmission; V1 call signs are not read. Between
voices Listen is silent, unless "Play sideband between voices" is on.

**Receiver follows Listen** (a switch in the sidebar's Listen section): tune Listen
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

The overload line (and the status bar's Overload) stays on for 3 seconds
after each overload, so a brief one isn't missed. It reads "No ADC overload" in grey, or in red "ADC overload:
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
the main display's peak search); Filter (a pop-up button
showing the width in cyan, with the usual widths for the mode, Narrower and
Wider, with narrower (→|←) and wider (←|→) arrow buttons either side, then the reset arrow); Zoom (zoom out with a bold − button, the span
as a pop-up button, zoom in with a bold + button). Then Snap clicks, Main:
zoom here (zooms the main display in around the listening frequency; Main:
zoom out undoes it) and Window. The names Tune, Filter and Zoom stay at every
width: in a narrow strip Snap, Main zoom and Window drop to icons first, and
then Center, Snap, Main zoom and Window move into a More (…) menu. The span is only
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
| ⌘-scroll or pinch | Zoom the span in or out |
| ⌥ Scroll | Filter width (⇧: ten steps) |
| ← / → (click the zoom first) | Tune one step (⇧: ten) |
| ↑ / ↓ (click the zoom first) | Wider / narrower filter |

Tuning steps: 10 Hz in CW, 100 Hz in USB and LSB, 1 kHz in AM, 2.5 kHz in
NFM, 50 kHz in WFM. Steps land on the step grid.

## Noise blanker and automatic notch

Both are under Squelch in Listen, and both start off. They change what you hear
and what Record Audio saves. Raw recordings, the display, measurements and the
decoders use the signal as it was received ([how they work](weak-signals.md)).

- **Noise blanker** silences short, strong clicks, such as ignition, electric
  fences and switching noise. It does nothing for steady hiss. The
  **Silencing** slider runs from Less to More. The number beside it is how far
  above the average signal a click must rise to be silenced, 12 dB to start
  with; further right the number is lower, so weaker clicks go too. The last
  line says how much of the time is silent now: above about 5% it takes signal
  too, so move the slider left.
- **Automatic notch** takes up to five steady whistles out of voice, about half
  a second after they start, and lists their pitch. It is for AM, USB, LSB and
  NFM; it stays out of CW and WFM. A notch stays for 10 s after its whistle
  stops, so the pitch stays listed that long, and a whistle that returns within
  3 minutes after that is taken out in about 0.2 s.

Both rest in the digital modes (D-STAR, FreeDV), whose decoders read the signal
as it was received, and they don't act on HD Radio sound.

## My Notches

**My Notches**, under Automatic notch in Listen, takes out steady lines that you
choose, in every mode ([how it works](weak-signals.md#my-notches)). A notch stays
on its radio frequency when you retune, and is kept for that receiver.

- **Add one:** right-click a spike in Listen Zoom or on the main display and
  choose **Notch This Spike**. Away from a spike the menu says **Notch Here**.
  **Notch Strongest in Filter** in the list does it for the strongest spike you
  are hearing.
- **Change one:** in Listen Zoom, drag an edge to change the width, or the middle
  to move it. The list has the exact width, a switch for each notch and
  **Remove**. Right-click a notch for **Turn Notch Off** and **Remove Notch**.
- **Receiver's own lines** also takes out the lines saved as made by this
  receiver, 200 Hz wide each.
- **Use for live decoders too** (on to start with) gives live decoders the signal
  without the notched parts. Decoding a box or a file always uses the full signal,
  and so does HD Radio.
- **Hide on the display** (off to start with) covers the notched parts with a gray
  gap, and a label at the top right says how many are hidden.

A notch also removes any real signal inside its width, so keep it narrow.
Raw recordings and measurements always have the full signal.

## Toolbar

The toolbar, across the top of the window, has what is used all the time:

- **Start or Stop.** Start opens the receiver used last, with the settings it
  had. Choose another under Source in the sidebar's Radio tab, or in the
  Receiver menu.
- **Receiver center** and **Listen frequency**, in MHz. Type a value and press
  Return. The arrow beside each opens the frequencies visited this session and
  your markers, and for Listen also the memories in the chosen bank. With two
  tuners, the first is the center of the tuner shown.
- **Listen**, on or off, with its mode, mute and volume.
- **Record I/Q.** The arrow beside it has Save Last N s of I/Q and Record
  Audio (WAV).

The line under it, above the spectrum, has the Zoom buttons. While something
records it says for how long.

While the Listen window is open, its controls and the toolbar's do the same.

## Details pane

The pane at the right of the window tells about the active box on the
waterfall. The last button in the toolbar hides it and brings it back (⌥⌘I);
it never opens or closes by itself. Drag the bar at its left edge to change its
width, and double-click the bar for the usual width.

- **Close-up.** The box's own picture, newest at the top, with each signal
  found marked. Click a signal there or in the list to see what it may be.
- **Numbers.** Center, width, time, signal-to-noise ratio (SNR) and level.
- **Likely matches** and **Decoded from this box**, as in the Inspector.
- **Buttons.** Listen, Measure, Decode, Save I/Q, Radar Analysis, More and
  Discard Selection. ✕ or Esc hides the box and keeps its signal.
- **Open in New Window** (⌘I) opens the full Inspector, with its plots, traces
  and bits.

It tells about detections too. Click a carrier in the sidebar's Signals tab:
the pane follows its frequency, width, SNR and kind while it is on, and offers
Listen, Show Close-Up, Save as Memory…, Add Marker and Check Signal. Show
Close-Up draws a box around it. Clicking an event in the list draws its box
straight away, and the pane says what was detected. Click the carrier again, or
press ✕ or Esc, to let go of it.

A box is cut out and measured as soon as it is the active one. A large one
(more than some 20 seconds at 2 MS/s) waits for **Show Close-Up**, since it
needs much memory for a moment, and a box that is wide and long waits for **Measure**.

## Sidebar

The first button in the toolbar hides the sidebar and brings it back (⌃⌘S), so
the spectrum gets the whole window. Picking a tab with its shortcut brings it
back too. Drag the bar between the sidebar and the spectrum to make the sidebar
wider; a double-click there puts the usual width back. Both are remembered
between launches.

Once you have saved a [memory](memories.md), the previous and next memory
buttons stay in view at the top. Below them, three tabs hold the rest:

| Tab | Shortcut | Sections |
|---|---|---|
| Radio | ⌘1 | Source, Receiver (with the antenna profile), Listen, Memories, Lists, Propagation |
| View | ⌘2 | Spectrum, Waterfall |
| Signals | ⌘3 | Analysis (band and background zones), Detections, Raw Signal |

The tab you used last is remembered between launches. In Spectrum, the first
group of settings (FFT size, Finer detail, Window, Average) also changes what
markers, peak search and detections read. The second group changes only the
picture. Saving the raw signal around detected events is in the Detection
settings (the gear beside Detections). Keeping the Mac awake, and
how the waterfall follows a retune, are in [Settings](settings.md) (⌘,).

**Clear** in the Events list (Signals tab, Detections) empties the list and
takes its marks off the waterfall, for the kinds of events ticked above it.
Recordings and saved files are not deleted. An event still going on stays off
the list; new ones are added as they come. [Undo](#undo) brings back what was
cleared, as long as the waterfall's history reaches back that far.

Each sidebar section has a disclosure arrow. A folded section keeps one line
with its key values (for example the analysis band limits or the listening
frequency). The folded sections are remembered between launches. View → Fold
All / Open All changes them all at once.
