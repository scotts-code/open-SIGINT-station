# Mac test checklist

Everything merged so far has passed its tests on Linux and compiled on the Mac
CI runner, but most of the app has never been seen running on a screen, and
nothing has been tried on the RSPduo since PR 13. This list covers every
merged feature that still needs a try on the MacBook, plus the open hardware
test gates from the v1 build plan.

The list starts with the quickest checks that need no antenna, then the
RSPduo checks on the bench, then everything that needs the antennas, then an
overnight run, then the HackRF One for when it arrives. Each step says where to click, what you should see, and what
to report. Tick the boxes as you go and send back the **Report** lines (a
copy of this file with notes is fine).

Covers main up to PR 43 (commit `d55db1a`): PRs 10 to 43.

**Before you start**

- Pull main and build the `OpenSIGINTStation` scheme in Xcode (Product >
  Run). If the SDRplay API is already installed, do Product > Clean Build
  Folder first so the driver is built against it.
- Keep the system log open in a corner (Analysis > Show System Log, ⌥⌘L).
  It opens in its own window, so move it aside and keep using the main
  window. Its first line names the build, and most of the steps below write to it.
  **Copy All** in that window is the easiest way to send a log back.
- If anything crashes, the crash report from the macOS dialog (or
  Console.app > Crash Reports) is the most useful thing to send.

---

## Part A: no receiver needed (about 45 minutes)

These run on the simulated receiver or a synthetic recording. They test the
whole interface before any hardware is involved.

### A1. Launch, build version and menus (PR 15)

- [ ] Open **open-SIGINT-station > About open-SIGINT-station**.
  Expect "build N · commit" with a short commit hash that matches
  `git rev-parse --short HEAD`.
- [ ] Check the menu bar has File, Edit, View, Receiver, Listen, Analysis,
  Radar, Calibration, Monitor, Decode, Ionosphere & GPS, Window and Help.
  Analysis should contain the Detection, Propagation, Scan, Chirp Finder and
  Interference submenus. File should have
  Export Wi-Fi Capture for Wireshark….
- [ ] **Help > Mouse and Keyboard Controls** opens the controls page in its
  own window inside the app (no browser), and still works with Wi-Fi off.
- [ ] **Help > Signal Catalog** opens a window with the guide. Click each
  entry: its picture shows, and links between entries open in the window.
  Back returns. Search for "warbling" finds FT8 only.
- [ ] In it, **My Entries > New Entry** makes a page and opens it in a text
  editor. Change its title, save, and go back to the app: the new title is
  listed under My Entries. Right-click it and choose Move This Entry to Trash: it leaves
  the list, and Put Back in the Finder's Trash brings it back.
- [ ] On Start from What You See, "the template" near the end opens the blank page.
- [ ] Turn on Live FT8: **About This Signal** in the Decode panel opens the
  catalog at FT8. A likely match in the inspector has the same button when
  the catalog has an entry for it.

**Report:** the About text; any menu missing, misnamed or doing nothing.

### A2. Simulated receiver, waterfall and pointer controls (PRs 10, 13, 15)

- [ ] In the sidebar's Source pull-down, choose the simulated receiver. A
  waterfall should start at once with a carrier at 10 MHz.
- [ ] Hold each modifier over the display: ⇧ (analyze), ⌥ (measure), ⌘
  (view). Each should give a colored outline, a badge, and a status-bar
  line saying what the mouse does.
- [ ] At full span, plain drag slides the tuner; ⇧-drag on the waterfall draws a box;
  ⌥-click three times places markers A, B and C (the chip shows C−B Δf and
  Δt); dragging a marker line moves it and updates the readout; ⌘-scroll and
  pinch zoom at the pointer; ⌘0 or Esc returns to full span; ⌘[ zooms back.
- [ ] Zoom in on a signal to about 15 kHz across with FFT size 4,096. The
  spectrum should turn from wide steps into a fine trace within a fraction
  of a second, new waterfall lines should be sharp, and the caption under
  the Zoom buttons should read bins of about 10 Hz and "(zoomed)". Keep
  zooming and panning: no stall, no blank lines, and no "FFT" change mark on
  the waterfall. ⌘0 goes back to the normal view with unchanged colors.
- [ ] While zoomed, scroll sideways and drag: the view moves smoothly, the MHz
  field keeps its value and no "retuned" mark appears. Keep going past the
  edge: the receiver follows. At full span both retune at once.
- [ ] The display draws only when something changes. With the mouse still, the
  waterfall, its time labels and the strip beside it move together, line by
  line. Scroll back and leave it: nothing flickers. While scrolled back,
  change the color map, zoom, drag the divider and draw a box: each shows at
  once. Resize the window, switch to another app and back, and let the
  screen sleep and wake: the picture is right every time.
- [ ] Make the window narrow while listening: the status bar drops the key
  hint first, then the timers, the clock and the listening summary, each
  whole. The receiver's name and "Overload" (raise the gain to see it) stay
  readable, and nothing moves when Overload comes and goes.
- [ ] While zoomed, the frequency labels are evenly spaced round numbers and
  none covers a dB label. Peak Search puts the marker on the tip of the fine
  trace.
- [ ] On the RSPduo (single tuner), zoom in around the dashed "receiver
  center" mark: Peak Search never lands on the spike inside it, and its
  caption stays above the frequency labels at every zoom.
- [ ] The marker chip sits at the bottom left of the spectrum, above the
  frequency labels, and its list opens down over the waterfall. Rename a
  marker and pick a reference (Ⓡ).
- [ ] With the marker list open, switch to another app and back, then add and
  drag a marker: the list stays open and follows. Its ⓧ, Esc (after a
  click in the list, and after one on the display) and a click on the chip
  each close it. While zoomed, the first Esc closes the list and the next
  returns to full span. While a marker's level
  comes and goes, neither the chip's buttons nor the open list move.
- [ ] Measure to a weak line, barely over the noise: the numbers change about
  twice a second and can be read, don't flicker to "no signal", and are the
  same in the chip, on the bar and in the list.
- [ ] Lock a marker (padlock): its line can't be dragged, and its name,
  frequency and Delete are grey until you unlock it. Clear Others leaves it
  and the two in the readout; Clear All but Locked leaves only it. Undo Clear
  and ⌘Z bring the rest back.
- [ ] Move the pointer over marker lines: a two-way arrow over one that can be
  dragged, including both ends of the measurement and one inside the Listen
  passband; a "not allowed" sign over a locked one, and dragging there does
  nothing. The measurement follows the drag.
- [ ] The help text at the top of the marker list wraps and can be read to the
  end.
- [ ] With two markers placed, the map-pin button beside the analysis band
  fields sets the band; in the Scan window, Add > Between Markers adds a
  range; right-click > Use Markers > Select on Screen makes a selection.
- [ ] Peak search and the measurement bar (PR for delta markers): with two
  or more signals on screen, Analysis > Peak Search > Marker to Highest Peak
  on Screen (⇧⌘P) puts a marker on the strongest you can see; ⌃⌘← and ⌃⌘→ step it to the next
  peak left and right, skipping the ripples on one wide signal. ⌥-click a
  few points beside a carrier: the marker should land on its peak (turn
  Settings > Display > Snap markers to peaks off and it lands where clicked).
- [ ] With two markers, a dashed bar should join them near the top of the
  spectrum, labelled B−A Δf, Δpk and Δavg; the text holds still while the
  levels change, and a marker on plain noise reads "no signal". The bar,
  the chip and the marker list give the same Δpk. Zoom until one marker is off screen: the bar ends in an
  arrow, with "A is off screen at …" by it. There is a diamond on each peak, a
  dashed line at each signal's average level, and "pk … avg …" at each
  end. Keep Measurement Bar (right-click or the marker list) makes it solid
  and it stays while a third marker is compared; dragging its markers moves
  it; deleting one removes it. Peak Search > Measure Two Strongest
  Peaks on Screen does it in one go. Check the levels match the trace, and
  read dBm when a level calibration is active.
- [ ] Save an analysis with Markers ticked and reopen it: kept bars should
  come back between the same marker names.
- [ ] Right-click the spectrum: Listen Here, Tune Here, Zoom In Here, Full
  Span, markers and Copy Frequency should all work.
- [ ] Scroll up and down over the waterfall (mouse wheel and trackpad), then
  drag the history bar's handle on the right edge. The waterfall should move
  smoothly with no pause in the live spectrum, no torn or garbled rows at the
  top, and the "samples dropped" count in the status bar should stay at zero.
  The time labels on the left sit on round times (every few seconds) and
  scroll down with the waterfall, live or scrolled back; they don't stay put
  and change their text.
- [ ] Drag the tuner left and right for a few seconds and step bands up and
  down: the display should follow without lag and no samples should drop.
  Each retune leaves a white dotted line; a burst of retunes shares one label
  ("retuned to … (+N more)"). Hover a white line on the history bar: a popup
  gives its time and what changed. Old lines show black where they were
  tuned outside the current span.
- [ ] Scroll back, then watch the Live button: its dot should be green while
  lines arrive, with how much new data has come in since the top line. Drag
  the history bar's handle to the bottom (oldest end) and wait: the view
  stays on the oldest lines and moves along as they age out, never blank.
  Press Stop and start the source again: the waterfall returns to live.
  On the history bar, the part with raw IQ is green and the part with only
  display data (older than I/Q kept in memory) is near black.
- [ ] Drag the divider between spectrum and waterfall (the grip in the
  middle of the line): the bar should stay under the pointer going up and
  down, the cursor should stay the up-down resize arrow, and no crosshair
  or readout should appear on the waterfall while dragging. The time labels,
  history bar and trace strip should line up with the new split.
  Double-click the divider to reset it. Resize the window: the waterfall should redraw after you stop, with
  no lag while dragging.
- [ ] Set FFT 16384, turn Audio on (AM on the 10 MHz carrier) and leave it
  running for 10 minutes: no samples dropped and no clicks in the audio.
  (The scheme's Run now builds Release; an unoptimized Debug build is
  several times slower and can fall behind at large FFT sizes.)
- [ ] Turn on the Metal Performance HUD (Product > Scheme > Edit Scheme > Run
  > Diagnostics), set FFT 65536 and 60 lines per second.

**Report:** the frame rate with those settings (the gate needs 30 fps or
more); any samples dropped while scrolling, dragging or tuning; any control
that doesn't do what Docs/controls.md says.

### A2b. Band plan bars

A simulated receiver is enough; tune it to 14.2 MHz, then 146 MHz.

- [ ] Three narrow bars lie between the spectrum and the waterfall. At 14.2 MHz
  the first says 20 meter amateur, the second CW, data and SSB stretches, each
  kind in its own color, the third marks FT8, WSPR and the calling
  frequencies. Labels never overlap or run under the tags at the left.
- [ ] At 146 MHz, FM and SSB stretches have different colors. Click a tag at the
  left: the color key opens, and Close or a second click closes it.
- [ ] Tune to 27.2 MHz: every CB channel has a mark, channels 9 and 19 a name.
  Zoom in: all numbers appear together. Point at one for its details.
- [ ] Tune to 467.64 MHz and zoom in until the numbers show: 15R to 22R have a
  box (GMRS only), 8 to 14 do not. At 462.64 MHz no number has a box.
- [ ] Tune to 177 MHz: the channels bar shows TV channel numbers from 7 up. Point at
  one for its edges and pilot frequency.
- [ ] Click FT8, then Listen Here: Listen goes to 14.074 MHz in USB. Channel 19
  gives AM. A click on a bar without Listen Here never retunes.
- [ ] Point at a bar: details appear below it and end with "Expected here, not
  detected". Click: they stay, and Zoom to This and Close work. A second click
  on the same place closes them.
- [ ] View > Band Names, Expected Modes and Channels each remove one bar, and
  the waterfall fills the space with no gap or black line. The choices survive
  a restart. At 99 MHz the channels bar goes away by itself.
- [ ] With all bars on: ⇧-drag a box on the waterfall and it lands exactly
  under the pointer. ⌥-click a short signal: the marker's time is the one the
  pointer read. The history bar's marks line up with the waterfall.
- [ ] Drag the divider up and down, also from just above the first bar.
  Double-click it to reset.
- [ ] Drag sideways and ⌘-scroll with the pointer on a bar: the view moves and
  zooms, and the bars follow without lagging behind the spectrum.
- [ ] Tune to 882 MHz: the band says Cellular and the modes LTE, 5G. Its details
  say private band, Listen Here is off, and recording and listening are still
  refused.

### A2c. Band Plan window

Open the simulated receiver first, then View > Band Plan.

- [ ] The strip at the top shows the whole range and a white box. Drag the box:
  the larger picture follows. Whole Range, HF, VHF and UHF jump there.
- [ ] In the larger picture: scroll up zooms in around the pointer, sideways
  scrolling and dragging move, double-click zooms to an entry. No label runs
  over another or under the tags at the left.
- [ ] The search field has a magnifying glass, and an x that clears it once there
  is text. It is not active when the window opens.
- [ ] Search for two things, pressing Return each time, then clear the field and
  click it: both are listed, newest first, over the controls below. Click one: it
  runs again. The magnifying glass has the same list. Reopen the app: they are
  still there. Clear Recent Searches empties the list.
- [ ] Search for "marine 16", "railroad" and "146.52": the right entries are
  listed, matches keep their color and the rest turns gray. Click a row: the
  picture goes there and the details appear.
- [ ] Search for "mars": 12 entries. 13.927 MHz names MARSRADIO as its source, and
  a MARS ALE entry says it comes from listeners' logs.
- [ ] Pick the tag Science project, then sort by name. Click a tag button in the
  details: the list changes to that tag.
- [ ] The receiver has a row: gray for what it can tune, light blue for what it
  receives. Nothing so far has moved the receiver.
- [ ] Go to 1500 to 3000 MHz with an RSPduo. The receiver's row says "Out of
  range for" above 2000 MHz, and so do the details of an entry there. Nothing
  else looks different.
- [ ] Turn on Only in range: entries above 2000 MHz leave the list and turn gray.
  It works together with a search and a tag, and is remembered. With no receiver
  attached the checkbox is dimmed, and its tooltip says why.
- [ ] Click VHF, search for "marine" and turn on Only in view: the list keeps only
  what is on screen and follows as you move. Click through the results: each is
  outlined and gets its details, and the list and the picture stay.
- [ ] Click FT8 at 7.074 MHz, then Tune Here: the receiver moves there. Listen
  Here listens in USB. Close the receiver: both buttons are off and say why.
- [ ] The + and … buttons at the lower left are small and have tooltips.
- [ ] + > Add Channel: name it, 146.55 MHz, 16 kHz wide, Save. A fourth row,
  Mine, appears here, and above the waterfall when the receiver's span has it.
- [ ] Add a band of 144 to 146 MHz and a use of 145 to 145.5 MHz: all are in the Mine row,
  names don't overlap, and a click on each gives its details. The other rows
  look the same as before.
- [ ] Zoom the main display to where Mine has nothing: the waterfall doesn't move.
  Turn off My Entries in the sidebar's View tab, under Band plan bars: Mine goes away
  there and stays in the Band Plan window. Delete all: the row is gone.
- [ ] The bars start in the Clear scheme. Pick each of the six under Colors in the
  Band Plan window's toolbar: the window, the bars above the waterfall and the
  color key change together, and every name is easy to read. Quit and reopen:
  the choice is kept. Reset Settings to Defaults lists it.
- [ ] Click an entry on each row: its outline shows in every scheme.
- [ ] Right-click an entry of yours in the list, then in the Mine row: the menu has
  its name, Zoom to This, Tune Here, Listen Here, Edit and Delete. Delete asks
  first and names the entry; Cancel keeps it. A left click still selects.
- [ ] Right-click a built-in entry: there is no Delete. The + and … menus both
  have the header My Entries.
- [ ] Edit 20 meter amateur, change its name, Save: it stays in the Band row with
  a thin line under it. Then Revert to Built-In.
- [ ] Letters without a number for a frequency give a message, and nothing is
  saved. Return saves, Esc cancels.
- [ ] In the … menu, Export Listed Entries counts only your own entries in the
  list, follows a search, and is dimmed at 0. Export All My Entries counts all.
- [ ] Add an entry, quit and reopen the app: it is still there. Export all,
  delete it, then Import the file: it says "1 new" and brings it back.
- [ ] Select Cellular: there is no Edit button, and Listen Here is off.

### A2d. Memories

The [memories](memories.md) page says how they work. Use the simulated receiver
or the RSPduo.

- [ ] **Save:** turn on Listen, set a frequency, mode and filter, and press ⌘D. Name it
  and save. It should be M01 in the sidebar's Radio tab, under Memories, and a
  flag with its name should lie on the Memory bar at its frequency.
- [ ] **Jump and Go Back:** save a second one in another mode, then tune away and click
  the first. Frequency, mode, filter, squelch and AGC should be as saved, the
  volume unchanged, and a bar above the spectrum should say what changed. Go
  Back should undo all of it.
- [ ] **Change on purpose:** jump to a memory and tune away. Only Return should be offered.
  Right-click the memory, choose Edit, press Use Current Settings and then Cancel: it
  should keep its frequency. Do it again with Save: it should have the new one. ⌘Z should
  bring the old one back, and ⇧⌘Z the new one. Delete a memory and press ⌘Z.
- [ ] **Step and quick buttons:** the arrows above the sidebar's tabs, and ⌃⌘↑ and ⌃⌘↓,
  should go through the chosen bank. Put a memory on quick button 1 and press ⌃⌘1.
- [ ] **Banks:** add a bank, rename it, and put one memory in two banks. Delete the bank:
  its memories should stay.
- [ ] **Memory bar:** point at a flag, click it, then double-click it. Only the
  double-click should tune. Zoom out until names turn into numbers and "2 here".
- [ ] **Import:** choose a CHIRP or RT Systems file. The window should list its stations,
  point out unusual modes row by row, and add nothing until you press Import. Import it once
  to a bank and once as a list.
- [ ] **Lists:** open the list, search it, jump to a station, and copy one to your memories.
- [ ] **Tone squelch:** on an NFM station that sends an access tone, edit its memory and
  choose that tone. Jump to it: the sound should open about half a second after the
  station starts sending. Choose another tone: it should stay silent and say what it waits for.
- [ ] **Where it came from:** edit an imported memory, and click its flag on the Memory bar.
  Both should name the file.
- [ ] **Save a detected signal:** in the Signals tab, open ⋯ beside a carrier and choose Save
  as Memory. The sheet should hold its frequency and a fitting mode, and Listen should not
  move. Right-click an event: the same. An impulse should not offer it.
- [ ] **Export:** export a bank and open the file in CHIRP.
- [ ] Quit and open the app again: memories, banks and lists should still be there.

### A3. Sidebar folding and session restore (PRs 11, 15)

- [ ] Fold a few sidebar sections with their arrows. Each folded header
  should keep its key values (for example the analysis band limits).
- [ ] View > Fold All Sidebar Sections, then Open All.
- [ ] Change the frequency, FFT size and color map, fold two sections, and
  quit (⌘Q). Relaunch: the same receiver should reopen with the same
  settings and folds. Audio should start off.
- [ ] Press Stop (⌘.), quit and relaunch: this time the receiver should
  **not** reopen.
- [ ] Open Radar Analysis, Decoders and System Log, then quit with them
  open and relaunch: only the main window should open. Do it again with
  Xcode's Stop button instead of ⌘Q. (The first launch of a new build can
  still bring back windows the build before it left open.)

**Report:** anything that didn't come back after the relaunch.

### A3b. Sidebar tabs

- [ ] The sidebar should show Zoom and Listen at the top, then the tabs Radio,
  View and Signals. Scroll a tab: the top part should stay put. All three tab
  names and the Listen mode and frequency should fit.
- [ ] Press ⌘1, ⌘2 and ⌘3: each opens its tab, from the top. View should have
  the same three, with a check mark on the open one.
- [ ] Open the View tab. Zoom with the buttons and switch Listen on and off
  without leaving it. Mute with the speaker button; nothing should move.
- [ ] Spectrum > Band plan bars: open the menu while the spectrum runs and
  switch each bar off and on, and pick another color scheme. The menu should stay open until you click.
- [ ] Scroll back in the waterfall with the Radio tab open and press End: the
  waterfall should go live.
- [ ] Radio: the antenna profile is in Receiver, after the antenna input. Keep
  Mac awake is in the Receiver menu only.
- [ ] Signals: Analysis has the band, Inspect Band Live and the background
  zones. Raw Signal has one Raw I/Q buffer setting and the Selections menu.
  Saving around events is behind the gear beside Detections.
- [ ] Spectrum and Waterfall each have their own Reset, which leaves the other
  alone.
- [ ] Quit on the Signals tab with a section folded and relaunch: the same tab
  and fold should come back.
- [ ] Open a recording: Radio has no Receiver section, and Raw Signal has no
  record buttons. Listen still works from the top.

**Report:** any control you looked for in the wrong tab, and where you
expected it.

### A4. Recordings, annotations and raw IQ files (Phase 0 gate, PR 36)

- [ ] In Terminal, make the synthetic scenes used in Part A:

  ```
  mkdir -p ~/Desktop/synth && cd ~/Desktop/synth
  for p in oth radar ism mesh sband intrapulse chirps; do ~/path/to/open-sigint-station/Tools/sigint-synth --preset $p --out synthetic_$p; done
  ```

  (Use your clone's path. `sband` is 20 MS/s, about 160 MB.)
- [ ] File > Open Recording… (⌘O) and pick `synthetic_oth.sigmf-meta`.
  Expect the HF sweeps to play as a live waterfall. Space pauses and plays.
  Each sweep repeats every 12 to 40 ms, faster than one waterfall line
  (about 33 ms at 30 lines/s), so on the waterfall each sweep shows as a
  solid band as wide as it sweeps, not as slanted lines. The slants show in
  the inspector (A5). The file is 1 s long and loops.
- [ ] Thin orange boxes should mark each signal: these are the file's SigMF
  annotations. Hover one for its label, its full description (one item a
  line, with numbers such as "-20 kHz" and "6.88 MHz/s") and its edges. Near
  the right edge the hover tag should sit to the left of the pointer. Analysis > Detection >
  Show Recording Annotations on Waterfall hides them.
- [ ] Raw file: copy `synthetic_oth.sigmf-data` to `oth_test.cf32` and open
  that. A sheet should ask for the format (32-bit float, from the extension),
  sample rate and center frequency; enter 500 kS/s and 14 MHz (the values in
  the `.sigmf-meta`). The length shown should be 1 s. After Open it should
  play like the original, and a `oth_test.sigmf-meta` should appear beside
  it. Open it again: no sheet this time.
- [ ] Drag a raw file onto the window: the same sheet should appear.

- [ ] Shift-drag a box on the waterfall that spans the point where the file
  loops back to its start. Inspect should open on the whole box.
- [ ] Open `synthetic_radar.sigmf-meta`: each radar's pulses are inside one
  thin orange outline with one label over it, and the pulses show through.
  Hold the pointer on each radar in turn: only that one keeps its colors, also
  at 100.6 MHz, whose box reaches over two others. The orange tag and the white
  time, frequency and level do not cover each other, also near the edges. Where the green "raw IQ limit" line crosses the
  time axis (set the buffer to 5 s to see it soon), its label is in front.

**Report:** whether playback was smooth and the sweeps show as steady bands;
whether the annotation boxes line up with the signals; any
trouble with the raw-file sheet.

### A5. Inspector, measurements and Track Sweep on a recording (PRs 12, 14)

With the `oth` recording playing:

- [ ] ⇧-drag a box around one sweep, then **Inspect** in the tool bar under
  the box. An inspector window should open on that region.
- [ ] Press **Measure**. Expect measured values with ± uncertainties, or a
  reason for each value that couldn't be measured.
- [ ] ⇧-drag a box over a sweep again and choose **Track Sweep**. Expect a
  sweep rate near 43 or 86 sweeps per second (the scene's two OTH sweeps).
- [ ] ⇧-drag a box around the whole 40 kHz wide sweep (13.82 to 13.86 MHz)
  and choose **Identify**. The inspector should open and measure by itself.
  Beside the swept signal's name expect "Unknown": the test signal is made
  up, and no radar is reported with that width and rate together. Open the
  line. Under "Over-the-horizon radar?" expect a ranking that says what fits
  and what doesn't, with "Other explanations" below it.
- [ ] Do the same around the 80 kHz wide sweep (13.94 to 14.02 MHz). Expect
  "Likely Chinese OTH-SW radar", whose published width and rate it copies.
- [ ] In the inspector's **Signals** list, expect one line per signal,
  strongest first. Click a line: it should open to its measurements and
  matches, and the signal should light up on the plots. Click it again to
  close it. Click a colored signal on the waterfall: its line should open and
  scroll into view.
- [ ] Move the **Sensitivity** slider to the left. After a moment the list
  should update, with fewer or the same number of pulsed signals. **Reset**
  should bring the first list back. While it works, the list should be dimmed
  with "Measuring again…" and a spinner beside it.
- [ ] Click each column heading twice. The list should sort high to low, then
  low to high, with an arrow in the heading, and each heading should line up
  with its numbers. **Strongest First** should bring back the first order.
- [ ] Inspect a packet radio burst (144.390 or 145.050 MHz) and press **Decode**.
  The top of the window should name the modulation as FSK with 2 tones at about
  1,200 Bd on an FM carrier, then say "Confirmed" with the packet's text. The
  Decoders window should not open.
- [ ] Press **Decode** on an FM broadcast station or a voice. It should say that
  no protocol was found, or that it is probably FM voice, and offer **Try the
  Others**. Press that, then **Stop** while it runs: it should stop, and keep what
  it found so far.
- [ ] Press **Decode** on a two-tone signal that no decoder reads, such as an
  encrypted teletype broadcast on HF. It should say "2-tone FSK" with the shift and the speed in
  baud, and that the exact system is unknown.
- [ ] Press **Decode** on a PSK31, RTTY or Morse signal. The text should be shown
  as read, but not proven.
- [ ] ⇧-drag a smaller part after decoding: the result should clear.
- [ ] Open Decode > Decode Selection: the decoders should be grouped under their
  modulation, such as "Frequency shift keying (FSK)".
- [ ] Inspect a faint, wide burst. Set **Smoothing** to Medium: it should stand
  out from the noise. Open **Colors…** and move **Brightest** down: **Auto
  range** should turn off and the colors change at once. The main waterfall
  should not change.
- [ ] In **Colors…**, drag **Midtones** left: weak signals should get more of the
  colors, and the bar at the top should show it. **Reset to Defaults** should put
  everything in the popover back, but leave **Smoothing** alone. Do the same with
  **Colors…** under Waterfall in the sidebar's View tab: the same controls should change
  the main waterfall and Listen Zoom, and not the open inspector's midtones.
- [ ] **Auto range** should be on the same line as **Colors…** and before it, in
  the sidebar's View tab, under Waterfall, and above the inspector's waterfall, and no
  longer in the popover. The sidebar's should change only the main waterfall,
  the inspector's only that inspector.
- [ ] With **Auto range** on, open the sidebar's **Colors…** and wait 20 seconds
  with a signal on: the popover should stay open and its numbers follow.
- [ ] In **Colors…**, drag **Darkest**, turn **Auto range** on and click outside
  the popover. The colors should not change as it closes. Open it again: **Auto
  range** should still be on. Do the same in an inspector.
- [ ] Box a signal that shows on the main waterfall as repeating stripes for
  20 s or more, and inspect it. It should stand out from the noise at least as
  well as on the main waterfall. ⇧-drag a second or two of it in the
  inspector: the single sweeps should show.
- [ ] Inspect a tall, narrow box. The inspector's waterfall should have the
  same shape as the box, only larger, with a time scale at its left. Set **Shape** to Fill window: it should stretch to the
  full width. Try a very narrow box: a note should say how much wider it is
  drawn.
- [ ] In a box with a steady line and a short burst, turn **Level noise** on:
  the line should fade and the burst stay. Turn it off: the line should be back.
- [ ] ⇧-drag a smaller box on the inspector's waterfall. The plots should show
  only that part, and a bar above them should say so. **Measure** should list
  only what is in it. **Back to All of Selection 1** should bring the rest
  back, and **Turn Part into New Selection** should open a second inspector on the part.
- [ ] Box a faint repeating burst, such as radar sweeps on shortwave, with a
  second before and after it. Press **Find Repeats** under the waterfall. Each
  burst should be listed with the length of one repeat, how many there were and
  how strong it was, and **All added** should show the sweep far clearer than
  **One as received**. ⇧-drag to a smaller box: the list should empty.
- [ ] Inspect a saved over-the-horizon radar recording with two or more bursts
  and press **Find Repeats**. Each burst of sweeps should have a line
  "Over-the-horizon radar?" with an answer such as "Likely ROTHR (AN/TPS-71)".
  Open it: the pause between the bursts should be listed with what fits and
  what doesn't.
- [ ] Press **Find Repeats** on plain noise or a steady carrier: it should say
  that nothing repeats.
- [ ] Press **Save I/Q** in an inspector, then ⇧-drag a smaller box in it. The
  line under the window's title should name the file only for the whole box:
  it should go when you narrow down, and be back with the whole box.
- [ ] Play back a recording from another day, box a signal and inspect it. The
  line under the title should show that day's date and time. Press **Save I/Q**:
  the file's name should have that date and time (in UTC) and the signal's
  frequency, not "unknown".
- [ ] In an inspector, pinch on the waterfall. It should zoom at the pointer, and
  turn from blocky to sharp a moment after you stop. ⌘-scroll should zoom in
  frequency only, ⌥⌘-scroll in time only, and a plain scroll should move the
  view. **Esc** should bring the whole box back. The measured signals should not
  change, and their marks should stay on the signals.
- [ ] Zoom in and ⇧-drag a smaller box. The inspector should narrow to exactly
  that part.
- [ ] Turn **Grid** on. The lines should meet the labels at the left and below,
  and take finer steps as you zoom in. The lines should be easy to see in every
  color scheme, solid at the labels and dashed between them, and the signal
  should still show. Set **Scales** to **From start and
  center**: the middle should read 0 and a line below should name the center.
- [ ] Scroll the inspector with the pointer over the waterfall, not zoomed. The
  window should scroll as before.
- [ ] Move the pointer over the inspector's waterfall. A tag should show time,
  frequency and level, as on the main waterfall. Drag a line along a sweep: the
  first point should keep its time and frequency, and the pointer's tag should
  add Δf, Δt and the slope. The Slice line below should show the same slope.
- [ ] Drag a slice line with ⌥ held. It should stay flat or upright.
- [ ] Leave an inspector open, quit the app and start it again. No empty
  inspector window should open.
- [ ] In an inspector, open the **Background** tab and press **Compute**.
  Expect the percentile spectrum, occupancy, floor over time and the
  APD/CCDF plot.

**Report:** the measured sweep rates and bandwidths; screenshots of anything
blank or obviously wrong.

### A5b. Several selections, each with its own signal and windows

Play `synthetic_radar.sigmf-meta` with the raw IQ buffer at its shortest.

- [ ] ⇧-drag a box over one radar. While you drag, a label at the box should
  show its low and high frequency, both changing as you drag, and under them
  count its time, its width and the space it will take, such as "1.8 s, 400.0
  kHz wide, 29 MB". Near the top of the waterfall it should stay readable,
  over the radar labels. When you let go, "Selection 1 · 1.8 s" should show in the
  box's corner, and the tool bar should say in green that the raw signal
  stays with the box, with its size "on disk".
- [ ] Draw a box across the green raw IQ limit line and press **Inspect**. The
  inspector should say in orange, under its title, how many seconds the raw
  signal covers, in the same words as the tool bar. It should still say so after
  **Measure**.
- [ ] Press **Inspect**, wait until the box has left the buffer (below the
  green raw IQ limit line), then press ⌥⌘A. The radar analysis should run
  all the same. Both windows should show the Selection 1 badge.
- [ ] Close both windows. Press **Radar Analysis** in the tool bar: the
  results should show again. Press **Inspect** there, then **Radar Analysis**
  in the Inspector: it should bring the first window forward, not open a
  second one. Make the main window narrow: Discard Selection should move to a
  row of its own in the tool bar, with no button cut off.
- [ ] Draw three boxes in a row without using a tool on any of them. All three
  should stay on the waterfall. A tiny ⇧-drag should not make a box.
- [ ] Scroll back a little so the waterfall pauses, and wait until it has been
  paused for longer than the raw I/Q buffer. The sidebar should say how much
  raw signal the paused view keeps. Draw a box: it should have its raw signal,
  and Radar Analysis should work. Press Live: the line in the sidebar goes.
- [ ] Press **Change…** beside Kept while paused (Settings > Files) and set it to 1 GB with a 2 min buffer, let the buffer
  fill, and pause: the sidebar should say in orange that the limit was reached. A
  box on lines that were not kept should say so in its tool bar.
- [ ] Open a recording. Beside the playback slider at the bottom are the time
  it was recorded and the time played, such as
  "Dec 29, 2026, 01:36:35 · 0:03.2 of 0:09.8".
  Drag the slider left without letting go: the waterfall and the spectrum
  follow it, and the text says "Back", how far, and the time. Let go: it plays
  on from there, with no jump in the picture. Drag right: it says "Ahead". The
  slider keeps its length throughout, and no "samples dropped" appears.
- [ ] Above the slider is a small picture of the whole recording, with a white
  line that stays in line with the slider's knob from one end to the other.
  Click or drag on it: that does the same as the slider. For a long recording
  the text beside it says how much of the file it samples.
- [ ] Pause the recording and drag the slider: the picture follows. Let go: it
  stays paused on the new picture. Press play: new lines carry on above it.
  Try it zoomed in, and with a long recording at 2 MS/s or more: the picture
  may be rough while you drag, and sharpens when you stop.
- [ ] The times down the left of the waterfall, at the pointer and on a box are
  when the signal was recorded, the same as in the inspector. Let the recording
  run past its end: a dotted line says "recording starts over", and the times
  begin again above it. Then open a receiver: new lines show the time now.
- [ ] Scroll the waterfall back after moving the slider: a dotted line says
  "recording moved back" or "ahead" and how far, where the new part begins.
- [ ] Move the recording's slider back, then draw a box on the older lines, and
  another on a part you only moved to without playing. Both should have their
  raw signal: press ⌘I, and the Inspector shows the same signal as the
  waterfall, at the same times. No raw IQ limit line shows on the recording.
- [ ] Close the recording and draw a box on its lines. The label, the box's name
  and the tool bar should say it has no raw signal. The quit window should list
  it grayed out. The boxes drawn before still have theirs.
- [ ] While the waterfall is paused with a box on it, nothing should be drawn
  half over something else: the Live button, the radar labels, the box's name
  and frequencies, the tool bar, the "raw IQ limit" label and the pointer's
  time and frequency each stay readable, near the top of the waterfall too.
  Scroll back past the raw IQ limit: the "Display data only" line should be
  clear of the Live button.
- [ ] Press ✕ (or Esc): the box should leave the waterfall. Choose it in
  Analysis > Selections: it should come back, with its signal.
- [ ] In the sidebar's Signals tab, fold Raw Signal: the title and "raw 30 s"
  should fit on one line.
- [ ] Open the sidebar's Detections section. Its name and count should stay
  beside the arrow, uncut, with Events and Carriers On Now below. The same
  with Carriers On Now chosen.
- [ ] Draw a second box over another radar. It should be Selection 2 in
  another color, with Selection 1 still there. Inspect it and analyze it as
  radar: you should have two Inspector and two Radar Analysis windows, each
  pair with its own name and results.
- [ ] Click the Selection 1 name on the waterfall: its tool bar should show.
  Click the badge in a Selection 2 window: the waterfall should go to that
  box. Press Live: the names should scroll down with their boxes.
- [ ] Analysis > Inspect Selection, Radar > Analyze Selection as Radar, and
  **Analyze Selection** in the recent-signal radar window should each list
  both boxes.
- [ ] Close Selection 1's windows. The box should stay, and open again with
  Inspect. Close the recording: Inspect should still work.
- [ ] Analysis > Selections, and the same menu under Raw Signal in the
  sidebar's Signals tab, should show the space used. Press **Discard Selection** in
  one box's tool bar: the box should go, its space should move to the line "Discarded, kept for Undo up to 5 minutes",
  open windows should keep their results, and the next box should get a new number.
- [ ] Discard a box and press ⌘Z: the box should come back with its number, and
  Inspect should still work on it. ⇧⌘Z should take it away again. Discard All
  Selections and ⌘Z should bring back all of them at once.
- [ ] ⌘Z after moving a yellow analysis line, after removing the band, after
  Clear under Background zones, and after dragging a marker: each should go
  back in one step, and the Edit menu should name the change.
- [ ] Signals tab, Detections, Events: press **Clear**. The list and its marks on
  the waterfall should go, and ⌘Z should bring them back. In a text field,
  ⌘Z should still take back typing.
- [ ] Press **Save I/Q** in the box's tool bar. The button should turn into a
  grayed-out **Saved**, there and in the box's Inspector, with a folder button
  that shows the file in Finder. ⇧-drag a smaller part in the Inspector: **Save
  I/Q** should be back there, and **Saved** again after **Back to All of
  Selection 1**. Delete the file in Finder and click the app: **Save I/Q**
  should be back in both places.
- [ ] Quit with one box saved and one not. Both should be listed, the saved one
  with a checkmark. With only saved boxes, the boxes alone should not make the
  window appear.
- [ ] Quit with two or more boxes, one hidden. The window should list them all
  with time, frequency and size, none ticked. Tick one and press **Save and
  Quit**: a file starting with "selection-" should be in the recordings
  folder. Quit again with a box and press Return: the app should quit without
  saving it. Try closing the window too.

### A6. Propagation feeds (PR 24)

Needs only the network.

- [ ] Analysis > Propagation > Fetch Propagation Data. Within a minute the
  sidebar's Propagation section should show Kp, the X-ray class and F10.7
  with plain-language notes.
- [ ] In Propagation settings, pick an ionosonde (the nearest one). foF2 and
  MUF(3000) should appear.
- [ ] A colored Kp strip should appear beside the history bar. Hover it for
  the values at that time.
- [ ] Open **Propagation Timeline…**. Try 6 hours and 7 days.
- [ ] Quit and relaunch with Wi-Fi off: the fetched data should still be on
  the timeline.

**Report:** any feed that shows an error (the sidebar names it), and whether
the notes read sensibly for today's conditions.

### A7. Notifications and the Monitoring window (PR 23)

- [ ] Monitor > Monitoring Window… (⇧⌘M). Go to the Alerts tab and press
  **Send Test Notification**. macOS should ask for permission, then show
  the notification.
- [ ] Press **Send Test Notification** again with the app in front: a
  banner and sound should appear each time. If a line under the button says
  notifications are off or have no banners, use **Open Notification
  Settings** and set the alert style to Banners.
- [ ] Add Rule > the "Noise floor up 6 dB" example. Leave Unattended
  Monitoring off for now.

**Report:** whether the permission prompt and the test notification appeared.

### A8. Calibration window and profiles (PRs 20, 21, 32)

- [ ] Calibration > Signal Chain…. Make a new chain on the displayed input
  and add the MW broadcast reject template from Add Component. Expect the
  gain, level correction, its uncertainty and the system noise figure at
  the tuned frequency.
- [ ] Calibration > Component Library…: import any `.s2p` file (a NanoVNA
  sweep of one of your filters if you have one). The component should switch
  to "measured" inside the sweep's span.
- [ ] Calibration > Frequency Reference…: choose External reference, set
  24 MHz, then **Fill In from a Known GPSDO** > LBE-1421. The ratings should
  fill in.
- [ ] Check the receiver library lists the RSPduo, HackRF One, the ham radio
  profiles and the tinySA Ultra+ (wherever profiles are picked).

**Report:** anything in the Calibration window that's confusing or doesn't
save.

### A9. Bits workspace (PRs 31, 34, 37)

With `synthetic_ism.sigmf-meta` playing (433.92 MHz on-off and FSK packets):

- [ ] ⇧-drag a box around one burst and choose Analysis > Open Selection as
  Bits. An inspector should open on the Bits tab.
- [ ] Press **Decode** with the automatic settings. Expect frames with their
  time, chip and bit counts and hex, the frame structure (preamble, copies,
  packet interval) and any CRC that fits, with its chance by luck.
- [ ] Traces tab: amplitude, instantaneous frequency and phase, and a
  constellation. Drag across a trace to place the symbol cursors, set the
  number of cells, and compare with the automatic chip rate. **Set Cursors
  from Estimate** should line them up with the symbols.
- [ ] Traces tab, **Carrier and symbol lock**: with Symbol timing on
  Automatic, expect a Gardner timing loop readout (symbol centers, symbol
  rate next to the edge fit, timing jitter). Zoom in on a burst: thin blue
  lines should sit in the middle of each chip. Set Carrier to **BPSK Costas
  loop** on the BPSK burst: the Phase plot should flatten to two levels and
  a Carrier loop frequency plot should appear. Drag the loop bandwidth
  sliders and watch the jitter change.
- [ ] Bits tab: set Chip timing to **Gardner loop** and press Decode. The
  frames should match the ones from Run lengths.
- [ ] Export CSV… and Export for Wireshark… should be greyed out. Press
  **Change…** and turn on Allow saving decoded bits: a warning should appear first. Then
  export both, and open the pcap in Wireshark with
  `Tools/wireshark/oss_bits.lua` (see Docs/wireshark-export.md).
- [ ] Quit and relaunch: Allow saving decoded bits should still be on. Turn it off.

**Report:** whether the decoded hex repeats across the copies of a packet;
how far the cursor rate is from the automatic rate; whether Wireshark shows
the frames.

### A10. Radar workspace (PRs 39, 40, 42)

- [ ] Open `synthetic_radar.sigmf-meta`. Radar > Radar Analysis Window
  (⌥⌘R), then **Analyze Recent** in the window (or Radar > Analyze Recent
  Signal as Radar).
- [ ] The emitter list should show the scene's radars. For each, the Summary
  tab gives measured rows, PRI and scan details, and derived parameters
  (unambiguous range, duty cycle, rotation rate, beamwidth) with
  uncertainties. One radar in this scene should come out near 149.9 km
  unambiguous range, 2% duty cycle, 120 rpm and 14.4° beamwidth.
- [ ] Plots tab: PW, frequency and amplitude over time, PRI sequence,
  delta-TOA, CDIF and SDIF. Pulses tab: the pulse table.
- [ ] ⇧-drag a box over one radar and use Radar > Analyze Selection as Radar
  (⌥⌘A).
- [ ] Radar > Save Pulse Table and Reports: a `.csv`, a `.json` and an
  `.observations.json` should appear in the recordings folder. Radar > Clear Radar Results empties the
  window.
- [ ] Repeat with `synthetic_sband.sigmf-meta` (airport radar on two
  carriers, NEXRAD, marine radar). NEXRAD should be reported as a volume
  scan.

- [ ] With a noisy or crowded band on screen, ⇧-drag a box over a wide,
  random stretch a few seconds long and choose Analyze Selection as Radar.
  A clock counts beside the spinner, and it should finish within a minute
  or so. If some signals were left out, an orange line says how many.
- [ ] Run it again and press **Stop** (or Esc): the spinner goes at once and
  the header says it was stopped. Run it once more and close the window:
  in Xcode's debug navigator, CPU and memory should fall back within a few
  seconds.
- [ ] Play `synthetic_radar.sigmf-meta` and, before drawing any box, open the
  Radar menu: Analyze Recent Signal as Radar should be available.
- [ ] ⇧-drag a box from about 99.22 to 100.07 MHz, a second or so long, and
  choose Analyze Selection as Radar. Exactly two radars should be listed:
  99.4 MHz (20 µs, constant) and 99.8 MHz (10 µs, stagger).
- [ ] The recording is 2 s long and loops. Let it run for 20 s: the green
  strip down the left edge should keep growing past each loop. Then ⇧-drag a
  box 5 to 10 s tall over nearly the whole width, wait another 5 s, and
  choose Analyze Selection as Radar. Four radars: 99.4 MHz (20 µs, constant),
  99.8 MHz (10 µs, stagger), 100.2 MHz (40 µs, jitter, LFM) and 100.6 MHz
  (13 µs, dwell-and-switch, Barker-13).
- [ ] Draw a box, drag the playback slider back to the start, and analyze
  the box. It should be analyzed all the same, from the signal kept with the
  box.
- [ ] With results showing, start another analysis and press **Stop**: the
  title should start with "Earlier result".

**Report:** a screenshot of the Summary tab for each scene; any plot that is
empty or unreadable.

### A10b. Intrapulse and labeling (radar steps 2 and 3)

- [ ] Open `synthetic_intrapulse.sigmf-meta` (nine radars, one per
  intrapulse modulation, 20 MS/s). ⇧-drag a box around one radar at a time
  and choose Radar > Analyze Selection as Radar (⌥⌘A).
- [ ] The emitter list's Intrapulse column and the **Intrapulse** tab should
  name it: unmodulated, LFM, Barker-13, Frank 16, P1 25, P2 16, P3 32,
  P4 64 or Costas 10, going left to right across the band. Pick pulses in
  the pop-up button and switch the Frequency, Phase and Amplitude plots:
  the phase plot should show flat chips with the orange code over them;
  Costas should show a frequency staircase in a scrambled order.
- [ ] **Labels** tab: Start Labeling, name the emitter, reject one pulse,
  add one by hand, Confirm All, then Save Labeled Clip. A
  `radar-labels_...sigmf-meta` should appear in the recordings folder.
- [ ] Open that clip. The waterfall should show orange boxes for the
  emitter, and one for each run of pulses that are too close together to draw
  one by one. ⇧-drag a box over the radar, Analyze Selection as Radar, then Radar > Score
  Against Recording Labels: every confirmed pulse found, the rejected one
  counted as a known false pulse, the added one missed.

**Report:** any modulation named wrongly (with the Intrapulse tab's model
list), and a screenshot of the Labels tab after scoring.

### A11. Decode a recording and import a Flipper scan (PRs 29, 43)

- [ ] Decode > Decode Recording… and pick `synthetic_mesh.sigmf-meta`. Neither of a
  recording's two files should be gray; pick `synthetic_mesh.sigmf-data` another time, with the same result. Open
  Decode > Decoders Window… (⇧⌘K). The Messages tab should list Meshtastic
  packets as header only, "on a channel you have not added".
- [ ] In the Meshtastic tab press **Add Default LongFast Channel** and decode
  the recording again. The synthetic nodes' names and texts should now show,
  and the node list should fill in.
- [ ] Copy a Marauder capture (`.pcap`) or serial log off the Flipper's SD
  card. Decode > Import Flipper Marauder Scan… and pick it. The Wi-Fi tab
  should list access points (network, BSSID, channel, security, level);
  probing devices are only counted.
- [ ] File > Export Wi-Fi Capture for Wireshark…, pick the same pcap, leave
  **Include probe requests** off, and save. An alert should say what was
  kept. Open the file in Wireshark: beacons and probe responses only.
- [ ] Messages tab: Export CSV… writes the list; Clear empties it.
- [ ] Messages tab: every line has a UTC and a Local time column, and the local
  one agrees with the Mac's clock. While the UTC date is another one (after
  7 PM Eastern in winter), both show their date. Hold the pointer over either
  for both times in full. The exported CSV has `time_utc` and `time_local`.

**Report:** how many packets and nodes the mesh recording gave; how many
access points the import listed; whether Wireshark opened the export.

### A11b. Chirp finder on a recording

- [ ] Analysis > Chirp Finder > Search Recording for Chirps… and pick
  `synthetic_chirps.sigmf-meta` or `.sigmf-data`. The Chirp Finder window should open and list
  three chirps on its Chirps tab: 100 kHz/s and about 80 kHz/s ending in
  "≥ 10.2" MHz, and 50 kHz/s ending near 10.10 MHz with no ≥.
- [ ] Sounders tab: three rows, each "Heard once". Highest Frequency tab:
  three points in different colors.
- [ ] Sweep Rates… opens a popover. Add 80, search the recording again, and
  the third chirp should read exactly 80 kHz/s. Restore Defaults puts the
  list back.
- [ ] Turn on Listen for Chirps with the simulated receiver running. The
  window should say which frequencies it is listening to, and add a "Heard
  once" row about every 2 seconds: the simulated band has a sweep of its own
  from 9.5 to 10.1 MHz (300 kHz/s). Turn it off again.

**Report:** the three rows (a screenshot is best), and anything in the window
that is cut off or hard to read.

### A11c. Electron content from observation files

- [ ] Download the storm file and the quiet file named in
  [electron content](ionosphere-tec.md) (days 131 and 129).
- [ ] **Ionosphere & GPS > Open GNSS Observations…**, pick both. The
  Ionosphere & GPS window should open with both files at the left and a plot of many curves.
- [ ] ROTI plot, storm file: median 0.039, 95% below 0.66, highest 24.7 (G18,
  22:17). Quiet file: 0.027, 0.07 or 0.08, 0.4.
- [ ] Point at a curve: a small label should name the satellite, time and
  value, with no lag. Click it: the others should fade, the satellite's name
  should appear above the plot, and the list should scroll to its highlighted
  row. Show All Satellites brings the others back.
- [ ] Waves: the curves should fill most of the height. Set Vertical axis to
  ±1 TECU: the curves should stop at the edge of the plot, clear of the labels.
- [ ] Drag the slider under the ROTI plot: the points should change.
- [ ] Drop a text file on the window: it should say that it is not a RINEX
  observation file.
- [ ] Export CSV… and open the result in Numbers.

**Report:** a screenshot of each plot for the storm file, in the appearance you
use (light or dark), and anything cut off or hard to read.

### A11d. Interference: combs and the site noise survey (needs the RSPduo)

- [ ] Tune to 103.2 MHz at 2 MS/s with the antenna connected and AGC off.
  Within about 10 seconds colored ticks should appear along the foot of the
  spectrum, labeled about "8.00 kHz comb". After five minutes there should
  still be only one comb at that spacing, with ticks at full span. If a red
  Overload warning shows, raise the LNA state until it goes and look again.
- [ ] With **Auto range** on, tune to a busy cellular band (881 MHz): the dB
  labels and colors hold still through the traffic's bursts. A much stronger
  signal is on scale within a second, and a gain change is followed at once.
- [ ] There, crowded impulse marks share one label ("12 impulses, up to
  +8.7 dB") with a short tick each, clear of the clock times. Pointing at a
  tick shows that impulse; the Detections list still has them all.
- [ ] Still there, after about six bursts the marks give way to one "bursty
  signal" outline with its band, count and share of time on, and one row in
  the Detections list. No impulse marks stay on top of it, also in strong
  bursts or when only a part of the signal is loaded. Clicks across the
  whole band (a light switch) stay separate impulses.
- [ ] Tune to the middle of that signal at 2 MS/s, so it fills the span. After
  some seconds of traffic the impulse marks give way to one outline, "across
  the whole span: … bursts", and the Detections list says "Bursts across the
  span".
- [ ] Still there, put two markers inside the wide signal: both keep reading
  levels while the traffic comes and goes. One beside the signal, on the dark
  part, reads "no signal". Put them where the signal is stronger and weaker:
  Δpk and Δavg show the difference, and each diamond stays near its marker.
- [ ] At 6 MS/s there, with a second signal at the lower edge: no impulse marks
  when both signals burst at the same time.
- [ ] Set two markers, then tune so far away that only one is still in the
  span. The chip and the marker list say the other is "not received", the
  list says the band between can't be measured, and no bar crosses the
  spectrum. Tune back: bar and levels return.
- [ ] Set a marker. In the sidebar's Receiver section the stepper sits right
  against the MHz field and the marker button to its right. Point at each of
  the three: each shows its own help, and the stepper's gives its step.
- [ ] Save a selection with Save I/Q and open that recording. Both sides,
  beyond the band you saved, are gray on the spectrum and the waterfall, with
  a line at each edge and "Processing artifacts: do not use". Zoom until a
  side is narrow: the words wrap, then turn sideways. ⇧-drag across an edge:
  the box stops there. Lines from before you opened it are not gray.
- [ ] ⇧-drag a box on the waterfall: no yellow lines appear, and the side plot
  shows the box's band. ⇧-drag on the spectrum: two yellow lines appear, named
  "Analysis band". Now ⇧-drag on the waterfall starting right on a line: it
  draws a box. ⇧-drag the line on the spectrum: it moves, and with ⇧ held the
  pointer over it is a two-way arrow. ✕ beside the name removes both lines.
- [ ] Type the analysis band: in the sidebar's Signals tab, type a center in the
  empty Center field and press Return: two yellow lines appear around it. Type
  `25k` for Width: the lines close in on the same center, and From and to change
  with them. Drag the Width slider: the lines follow smoothly. Type a new From:
  only the lower line moves. Type a From above the upper edge: the whole band
  moves there, as wide as before. Turn Auto on: all four fields go empty.
- [ ] Time on the waterfall: let it run for five minutes, then choose the
  longest time from **Time on screen** at the bottom right. All five minutes
  show at once, new lines still come in at the top, and the clock times, boxes
  and detections sit where they belong. Choose the shortest: lines are tall
  and sharp. ⌥⌘-scroll steps through the times; scrolled back in the history,
  the moment under the pointer stays put. Scrolling and menus stay smooth.
- [ ] With **Auto range** on and an FM station on screen, open each menu in the
  menu bar and move down it slowly for 20 seconds. The highlight should stay
  and every item should click. Then hold **Analysis > Peak Search** open for
  30 seconds: the submenu should stay, also when combs would have changed.
- [ ] Click the comb's name on the spectrum. A popover should show the likely
  cause. Leave it open for a minute: it should stay. Close it with the X.
  Try Zoom to Comb, then View > Zoom Back.
- [ ] Sidebar > Detections > Carriers On Now: every comb on the spectrum should
  be there as one row. The FM stations must still be listed by themselves.
- [ ] Analysis > Interference > Interference Window…: expand a comb, check the
  spacing, the causes and the level chart, then collapse it. Press Set Reference, then switch off or unplug
  one thing at a time (charger, monitor, hub, LED lights), waiting 15 seconds
  each. Note what makes the change drop below about -3 dB.
- [ ] Repeat at 7.15 MHz. Each spacing should be listed once, such as one
  8.000 kHz and one 66.66 kHz comb, with the number of sets when expanded.
- [ ] Turn AGC on and open Analysis > Interference > Site Noise Survey….
  It should offer Turn AGC Off. Press it, then follow both steps at
  103.2 MHz. Expect "Your noise comes in through the antenna.", the comb
  under Local interference, and the stations under Arrives by the antenna.
- [ ] Press Redo Unplugged with the antenna connected. Only that half should be
  measured again, and it should say that nothing changed. Change the gain and
  redo both halves, unplugged first: after the first, the other should say
  "Out of date"; after the second there should be a report. Restart Survey
  should clear both. Save Report… should suggest a name with the frequency,
  date and time.

**Report:** the comb spacings at 103.2 and 7.15 MHz; which item made a comb
drop; Save Report… from the survey; any real signal that vanished from the
carrier list.

### A11e. Check Signal (needs the RSPduo)

- [ ] Tune to 226.300 MHz at 2 MS/s, AGC off. A line should stand at about
  226.400 MHz. Right-click it and choose Check Signal Here. In about two
  seconds the marker list should say "A false copy made by the receiver", with
  the 7th multiple and 66 × 24 MHz, and the center should be back at 226.300.
- [ ] Press Label This Line Automatically. The receiver moves once more, further. Then tune to
  222.800 MHz: within 10 seconds the line near 222.400 MHz should be labeled
  "Made by the receiver".
- [ ] Do the same check on a steady station, such as WWV at 10 MHz. It should
  say "Moves like a real signal".
- [ ] By hand: mark a peak, retune by 100 kHz, mark it again. The marker list
  should compare the two.
- [ ] Nothing you can click in the marker list moves while results come in.
- [ ] Analysis > Interference > Interference Window lists it under Noise
  Sources. Press Remove: the label goes.

### A11f. Birdie hunt (needs the RSPduo)

- [ ] Unplug the antenna. Open Analysis > Interference > Birdie Hunt…, choose
  220 to 230 MHz and press Start Hunt. The bar should fill in about the time
  shown, and the receiver should end where it was.
- [ ] It should list the pattern "7 × tuning against the 24 MHz clock".
- [ ] Press Save Birdies, connect the antenna and tune to 226.300 MHz. The line
  near 226.400 MHz should be labeled "Made by the receiver" within 10 seconds.
- [ ] Start another hunt and press Stop. The receiver goes back at once.
- [ ] The window says Interference in its title bar. Under Noise Sources the
  list starts at the top, with or without combs. Switch to Site Noise Survey
  and back: expanded cards and the hunt's range should be as you left them.

### A11g. Naming a noise source (needs the RSPduo)

- [ ] Tune to about 7.15 MHz at 2 MS/s with a known noise source on, such as an
  LED light. Click its comb's label, type a name and press Name Source. The
  label should read, for example, "16.000 kHz comb: LED light?".
- [ ] Leave the source on for two minutes: its comb stays listed and is never
  "Gone", also at 6 MS/s, and there is one row for its spacing. Switch it
  off: "Gone" follows within about 15 seconds.
- [ ] Switch the source off for more than a minute, then on again. It should be
  named again by itself, also after you move its cord or retune.
- [ ] In Analysis > Interference, under Noise Sources, rename it, then quit and
  start the app: the new name is there. Remove it: the label goes back to the
  spacing alone.
- [ ] Click a strong comb's label and press Check Signal. The receiver moves for
  about two seconds and goes back, and the answer stays in the comb's details.
- [ ] In a quiet gap between two strong cellular signals (880.689 MHz at
  6 MS/s), no comb should be listed unless there is one.

### A12. Saved analyses (PR 54)

- [ ] Open a recording, ⌥-click three markers, rename one and lock it, set a
  manual analysis band, add a background zone, zoom in, and open a live
  inspector.
- [ ] File > Save Analysis… (⌘S). Each element should have a tile with a
  short summary; tiles with nothing in them are greyed. Switch off
  Background zones, type a note, and save.
- [ ] Quit (⌘Q). A panel should ask whether to save, with the same tiles.
  Press **Don't Save**.
- [ ] Relaunch. Markers, band, zones and zoom should **not** be back, but
  the display settings and folds should. A bar at the top should offer
  "Continue where you left off?". Press **Continue**: everything, the zones
  included, should come back, with the inspector window open.
- [ ] File > Open Analysis… (⇧⌘O): your named analysis should be listed with
  tiles for what it holds. Open it with only Markers ticked.
- [ ] Save an analysis from the quit panel and relaunch. Press **No Thanks**
  in the bar, quit with nothing open to save, and relaunch: the bar should
  stay away. File > Restore Last Analysis should still open that analysis.
- [ ] Settings > General > Ask to save the analysis when quitting off, then quit: no panel.

**Report:** anything missing after Continue or Open; whether the quit panel
fits on screen.

### A13. Save folder

- [ ] Open the simulated receiver, Record for a few seconds, then stop. A
  sheet should ask where your files should go. Press **Decide Later**: the
  sheet should say where the file is, in Library, with Show in Finder.
- [ ] Record and stop again. This time press **Use "SIGINT Station" in Your
  Home Folder**. The sheet should say where the file is. Press Show in
  Finder: this recording's two files should be in `SIGINT Station/Recordings`. Earlier recordings should
  still be in Library (Settings > Files > Change… > Show Older Files in Library).
- [ ] Record once more: no question. The Raw Signal heading in the sidebar
  should say "3 this session" and a size, open or folded.
- [ ] File > Save Analysis… (⌘S), then look in `SIGINT Station/Analyses`. Your
  older analyses should still be listed in File > Open Analysis….
- [ ] In Finder, rename `SIGINT Station`, then record again. The app should
  follow the renamed folder.
- [ ] Settings > Files > Change… > Choose Another Folder…, and pick a folder in iCloud
  Drive (and in Documents, if iCloud syncs yours). A warning should say that
  the folder is copied to the internet. Press Choose a Different Folder.
- [ ] If you have a USB disk: choose a folder on it, eject it, and record. The
  recording should work, go to Library, and a red message should say so. Plug
  it back in and record: that one should go to the disk.
- [ ] Start a recording with ⇧⌘R. The time and size should count up in red
  beside Stop I/Q Recording, without anything shifting. The status bar above
  the spectrum should show only a red dot and "Recording", with no numbers.
  Fold the Raw Signal section (Signals tab): it should stay. Then try Save Last, and Record
  Audio: the same beside Stop Audio Recording, and the status bar should say
  "Recording audio".
- [ ] Settings > Files > Change… and press **Measure**. After about two seconds it
  should show the drive's speed, a rating for Recording, free space, how long
  there is room for in hours and minutes, and how much is left free. The Raw Signal section should show the same room.
- [ ] If you have an external hard disk: choose a folder on it and compare the
  rating at 2 MS/s and at your highest sample rate. If it says Too slow, a
  note should appear beside Record, and recording should still work.
- [ ] Leave that disk idle until it stops spinning, then record for 20
  seconds. The waterfall shouldn't stop and nothing should be missing.

**Report:** whether the question came at a good moment; whether iCloud folders
were recognized; what happened with the disk ejected; the measured speed and
rating of each drive.

---

## Part B: RSPduo on the bench, no antenna (about 20 minutes)

### B1. SDRplay API and command-line check (Phase 1 gate, part 1)

- [ ] Install the SDRplay API for macOS from sdrplay.com/api if it isn't
  installed. Clean the build folder in Xcode, or delete
  `Packages/OpenSIGINTKit/.build`.
- [ ] `Tools/sigint-rx list` should list the RSPduo.
- [ ] `Tools/sigint-rx stream --frequency 10e6 --input hiz --seconds 10`:
  about 2.000 MS/s each second, no gaps.
- [ ] Repeat with `--rate 6e6` and `--rate 10e6`.
- [ ] `--dual 145e6 --input hiz`: two channels at 2 MS/s.
- [ ] `--gain-reduction 20 --lna 0` with any signal on the input: an overload
  message should appear.
- [ ] `--agc`: a warning that measurements need fixed gain.

**Report:** the sample rate printed for 2, 6 and 10 MS/s and any gaps; the
`list` output (leave out the serial number).

### B1b. Self-Test

Runs by itself for about three minutes and covers much of B2, B3 and C1 to
C3. See [the self-test](self-test.md).

- [ ] Open the RSPduo with an antenna on it, turn on Listen so that Listen
  Zoom shows, and note your frequency, gain and notch switches.
- [ ] Choose Receiver > Self-Test…, set Checks to *By itself* and press Run
  by Itself. Keep the main window partly in view and leave the mouse still.
- [ ] No sound should come from the speakers while it runs.
- [ ] When it finishes, the frequency, gain, notch switches and Listen should
  be as they were.
- [ ] If Frequency accuracy says *Needs a look* and that a second station
  agrees, run that check again at other times. Do step C7 only if it always
  reads the same. Its report should name the input, list one reading for each
  tuning, and say whether another signal is close to the station.
- [ ] Set the waterfall to 60 lines a second and run Display alone. The report
  says in how many groups the lines were shown.
- [ ] Make the window as narrow as it goes: the checkboxes, the three choices
  and the buttons should all stay in view.
- [ ] Press Run Again beside Display: only that check runs, and the other
  results stay in the list, marked "earlier run".
- [ ] Untick two checks: the button counts the rest, and the copied report
  names the two that were left out. Tick All brings them back.
- [ ] Run it again and retune by hand in the middle: the test should stop at
  once, and your settings from before it should be back.

**Report:** press Copy Report and paste it.

### B1c. Self-Test, guided steps

About five minutes at the radio. It covers the unplug and sleep steps of B2.

- [ ] Save anything you need first: this step pulls the receiver's cable
  while it runs.
- [ ] In Receiver > Self-Test…, set Checks to *Guided, with you at the
  radio* and press Run Guided Steps.
- [ ] Follow the five steps: listen, watch the waterfall, unplug the antenna,
  unplug the USB cable, sleep and wake. The text and buttons should fit in
  the window, and each step should go on by itself once it is done.
- [ ] When it finishes, your frequency, gain and Listen should be as they
  were.

**Report:** press Copy Report and paste it. If the app quits, open it again:
the Self-Test window should show the report up to that step.

### B2. RSPduo in the app: stop, stall and sleep (PRs 11, 13)

- [ ] Choose the RSPduo in the Source pull-down. Hi-Z input, 10 MHz, 2 MS/s,
  IF gain 40 dB less.
- [ ] Press Stop and start again a few times. PR 11 fixed a crash on Stop;
  it should not come back.
- [ ] Unplug the RSPduo's USB while streaming. Within about 3 s the status bar
  should say the receiver stalled and try to restart it (3, 6 and 12 s
  apart), then offer a **Restart** button. Plug it back in and press Restart.
- [ ] Close the lid for a minute (or Apple menu > Sleep), then wake. The
  receiver should be released before sleep and come back on its own, with
  the steps in the system log. Watch Activity Monitor for the SDRplay service
  using lots of CPU afterwards.
- [ ] **Short gap:** while streaming, run `sudo killall -STOP sdrplay_apiService`
  in Terminal, and as soon as the status bar says the receiver stalled,
  `sudo killall -CONT sdrplay_apiService`. Samples should come back without
  quitting the app. The System Log (⌥⌘L) should say "Service check passed";
  note its time in ms. No second icon should show in the Dock.
- [ ] **Sick service:** run the first command again and leave it. Within about
  15 s the message bar should say the service stopped responding, with a
  Restart button. Run `sudo killall -9 sdrplay_apiService`, wait 5 s and click
  Restart: the receiver should start again with the same settings.
- [ ] Leave it streaming for 30 minutes. The first live run stalled after
  about 13 minutes.

**Report:** whether it recovered from the unplug and from sleep without a
relaunch; the dropped-samples count after 30 minutes; the system log.

### B3. Notch switches and filter stopbands (PRs 21, 41)

- [ ] Tuner 1 50 ohm, about 98 MHz, with any antenna or a short wire. In
  the box under the Antenna input buttons in Sidebar > Receiver there should
  be two switches: "MW and FM broadcast notch" and "DAB notch".
- [ ] Turn on Settings > Display > Shade frequencies a filter blocks, then the MW and FM
  broadcast notch. FM stations should drop 30 to 50 dB, a dashed outline
  should cover about 77 to 115 MHz, and the system log should say "MW and FM
  broadcast notch: on". The waterfall colors should not change.
- [ ] The same switches should be in Calibration > Signal Chain… under
  Receiver filters, and follow the sidebar.
- [ ] Tune below 30 MHz first (the Hi-Z input covers up to 30 MHz only),
  for example to 10 MHz, then click the Hi-Z button: only "MW notch
  (Hi-Z)" should be offered.
- [ ] Record a few seconds of IQ with a notch on. The recording's
  `.sigmf-meta` should list the filter under `oss:signal_chain`.

**Report:** how far FM stations dropped; a screenshot of the outline.

### B3b. Antenna input buttons

- [ ] Sidebar > Receiver should show "Antenna input" with three buttons in a
  row: Tuner 1 50 Ω, Tuner 1 Hi-Z, Tuner 2 50 Ω. The chosen one is filled
  in the accent color. There is no Input pop-up menu any more.
- [ ] Tune to 100 MHz: the Hi-Z button greys out and shows "to 30 MHz".
  Tune to 10 MHz: it comes back.
- [ ] Click each button. The box underneath should change: coverage and
  impedance on the first line, then that input's own switches (notches for
  tuner 1, "Bias-T (4.7 V)" only for tuner 2), then its signal chain. Do not
  turn the bias-T on with a passive antenna connected.
- [ ] Turn on Dual tuner. With Tuner 1 selected in Sources there should be two buttons
  (50 Ω, Hi-Z); with Tuner 2, one (50 Ω).
- [ ] Hover over a button: the tooltip gives the input's full name and
  coverage.

### B3c. Sources list

- [ ] The section reads "Receiver" both folded and open, with no "Sources"
  heading or one-row list in it: in single-tuner mode the Dual tuner switch
  is followed straight by the band and frequency controls. The Detections
  section also reads "Detections" both ways.
- [ ] Turn on Dual tuner. A list appears with the device line and two rows, Tuner 1 and Tuner 2,
  each with frequency, rate and input. The selected row is filled, the
  main waterfall shows that tuner, and the controls under the list are
  headed "Tuner 1 settings" or "Tuner 2 settings" and set it up.
- [ ] Click the other row: the main waterfall switches to that tuner.
- [ ] Each row shows its frequency next to its name ("Tuner 2  145.000 MHz").
  With Tuner 2 shown, type a new frequency: only Tuner 2's row changes.
- [ ] Turn Dual tuner off, then on again: Tuner 2 comes back on the frequency,
  input and gain it had, not on Tuner 1's. (The very first time, it starts on
  Tuner 1's.)
- [ ] With Tuner 2 shown, turn Dual tuner off: Tuner 2 keeps running alone on
  its own frequency, input and gain. Turn it on again: Tuner 2 stays shown as it
  was, and Tuner 1 comes back on its own settings.
- [ ] With one tuner at 6 MS/s, turn Dual tuner on (2 MS/s each), then off: the
  Sample rate pop-up button is back at 6 MS/s. Do it again, but quit and reopen the
  app while Dual tuner is on: turning it off still goes back to 6 MS/s.
- [ ] Give the two tuners different frequencies and gains, turn Dual tuner off,
  quit and reopen the app, then turn Dual tuner on: both tuners are back on
  their own frequency and gain.
- [ ] With Tuner 1 on an FM broadcast station and Tuner 2 on another band
  (1090 MHz, say), turn Dual tuner off and on and show Tuner 2 straight away,
  without retuning it: it shows its own band at once, not Tuner 1's stations
  or interference. (Before, the SDRplay API started tuner 2 with tuner 1's
  settings until its first retune.)
- [ ] Press Record I/Q, stop, wait a few seconds, record again. The grey line
  under the buttons reads "Recording since …" while recording, then "Last
  saved: 11:43:47 PM · 7.15 MHz" in local time, and changes with each
  recording. Hover over it for the file name. Record Audio's line does the
  same.

### B3d. Receiver center spike

With the RSPduo in single-tuner mode (antenna connected or not):

- [ ] A faint dashed grey band runs down the middle of the spectrum and
  waterfall, with a small "receiver center" caption beside it, over the
  spike. Turn on Dual tuner: the mark goes away (that mode has no center
  spike). The simulated receiver shows no mark either.
- [ ] Turn on Detections and the carrier list (Detections window) and let
  them run a minute: the center spike never shows as a detection or a
  carrier. A real signal elsewhere still does.
- [ ] Place a marker near the center and press Peak Search, Next Peak and
  Center in the Listen Zoom header: none of them land on the spike.
- [ ] Turn on Listen and put the VFO on the center (Listen Here on it). An
  orange note under the VFO says you are listening on the receiver center,
  with a Move Receiver Away button, and an orange "Check Listen" badge
  shows in the Listen Zoom header (and in the Listen window). Press the
  button: the receiver retunes at least 125 kHz lower (more for a filter
  wider than 240 kHz), the VFO stays on the same frequency, the grey center
  band is outside the cyan passband even in WFM, the note and badge go
  away, and the System Log says what happened.

### B3e. Notch warning

- [ ] On Tuner 1 50 ohm, tick "MW and FM broadcast notch" and tune to an FM
  station (for example 103.5 MHz). An orange note under the frequency says
  the frequency is inside the MW and FM broadcast notch, which cuts it by
  50 dB or more, with a Turn Off button. While listening there, the Listen
  Zoom header shows the "Check Listen" badge too. Press it: the notch unticks, the
  station gets stronger, and the note goes away.
- [ ] Tune to 14 MHz with the notch on: no note. With the receiver at 14
  MHz but listening (Listen Here) inside the notch, the note shows under
  the VFO instead.

---

## Part C: with the antennas

Random wire on the Hi-Z input, whip on tuner 2. Best done in daylight, when
WWV at 10 MHz and the 20 m band are strong.

### C1. Live waterfall and a replayed recording (Phase 1 gate)

- [ ] RSPduo, Hi-Z, 10 MHz, 2 MS/s, IF gain 40 dB less. WWV's carrier
  should sit at the center.
- [ ] Make an antenna profile for the random wire (New Antenna Profile…) and
  assign it to the Hi-Z input.
- [ ] File > Save Last 30 s of I/Q, stop the receiver, and open the new
  recording (File > Show Recordings in Finder). With the same FFT settings,
  compare it with live: same carrier frequency to the bin, noise floor
  within about 1 dB.
- [ ] Turn on dual tuner with the whip on tuner 2 (try 145 MHz), and ⇧-drag
  an analysis band on each channel.

**Report:** whether replay matched live (frequency and floor); any dropped
samples or overloads in dual-tuner mode. This passes the Phase 1 gate.

### C2. Listening (PR 11)

- [ ] Audio on (⌘L), mode AM (⌥⌘1), click on WWV's carrier. You should
  hear the time announcements.
- [ ] Try USB/LSB on a 40 m or 20 m SSB signal, and CW. Drag the filter edge
  to change the width. Try squelch and AGC.
- [ ] Record Audio and play the WAV from `Recordings/Audio`.
- [ ] In AM on shortwave, find a station with a steady whistle on it and turn on
  **Automatic notch** (under Squelch). The whistle should fade within a second,
  with its pitch listed, and the voice should stay. Listen for two minutes: a
  whistle that fades and comes back should stay out. WWV on 5 or 10 MHz, in USB
  tuned 1 kHz below it, is a good test.
- [ ] On a frequency with sharp clicks, turn on **Noise blanker**. The clicks
  should get quieter, more so as you move **Silencing** to the right, and the
  last line under it should show a small percentage. The
  waterfall should look the same with it on and off.
- [ ] **My Notches**: in Listen Zoom, right-click a steady spike inside your filter
  and choose **Notch This Spike**. Its tone should stop at once, and a pink
  notch should show in both displays. Drag its edge wider and narrower, then
  its middle to move it. Turn it off and on in the list under Automatic notch.
- [ ] Retune by a few kHz: the notch should stay on its radio frequency. Quit and
  open the app again: it should still be listed.
- [ ] Turn on **Hide on the display**: a gray hatched gap should cover the notch, with
  "1 notch hidden" at the top right. Click **Show** there.
- [ ] If you have saved lines as the receiver's own, turn on **Receiver's own lines**:
  the line under it should say how many are saved for this tuning.

**Report:** how the audio sounds in each mode; clicks, dropouts or lag.

### C2s. S meter

- [ ] Listen to a steady signal (WWV in AM). The Listen section shows its S
  value, dBm and SNR, and the Listen Zoom line shows the same in short.
  Nothing should jump sideways while the numbers change.
- [ ] Turn the IF gain down by 10 dB, then back up. The reading should settle
  within about 2 dB of where it was.
- [ ] Change the LNA state by one step. Write down the reading before and
  after: without a calibration it can move by several dB ("about").
- [ ] Turn Receiver AGC on. The reading should stay near the same value.
- [ ] Tune to an empty frequency: dashes in front of "dB SNR".
- [ ] Turn Squelch on and drag the pointer under the bar above and below the
  signal. The bar goes gray and the sound stops, then comes back. Change the
  gain: the pointer stays and the squelch still opens at the same place.
- [ ] Make the window narrow: the small meter leaves the Listen Zoom line
  before any button does.
- [ ] Look at it in light and dark appearance.

**Report:** the readings at each gain, and anything cut off or moving.

### C2x. Listen, Play and access tone in the Inspector

- [ ] Draw a box around an FM broadcast station, open its Inspector and
  Measure, then **Listen**: Listen switches to WFM and the note under Mode
  says "Set to WFM automatically: identified as FM broadcast".
- [ ] **Play**: the box's few seconds play through the speakers while the
  live waterfall keeps running; the button reads **Stop** while it plays.
  Its tooltip then says how long it played and in which mode.
- [ ] Box a repeater or simplex transmission that uses an access tone (a few
  seconds long) and Measure: the list has "Access tone (CTCSS)" with the
  tone, such as 107.2 Hz. A signal without one shows no such row.
- [ ] In a private band, Play plays nothing and its tooltip says why.

### C2a. No recording or listening in private bands

Any band on the list works; no signal is needed.

- [ ] On tuner 2, tune to 881 MHz and press Record I/Q (⇧⌘R). It should refuse,
  name the band, and suggest a center frequency, both by the Record I/Q button
  and in an orange message bar under the status bar. No file should appear.
- [ ] Fold the Raw Signal section (Signals tab), press ⇧⌘R, and check the message bar still
  shows it. The × should close it, and so should retuning.
- [ ] Turn on Listen there. It should stay silent, with "Private band: no
  audio" in the status bar and the reason in the Listen section. The
  waterfall and Listen Zoom should keep running.
- [ ] Leave Listen on and type 868 MHz in the Receiver's MHz field. The VFO
  should move there with the receiver, and you should hear noise at once,
  without switching Listen off and on.
- [ ] The Raw Signal section should give the whole span it saves. The
  Listen section should say Record Audio (WAV) saves only what you hear.
- [ ] Start an I/Q recording at 860 MHz and 2 MS/s, then tune to 881 MHz. The
  recording should stop with the reason, and the file should open.
- [ ] Tune to 868.5 MHz at 2 MS/s with an NFM filter. Listening should work
  there and go silent above about 868.99 MHz.

**Report:** anything that recorded or made sound in a private band, and
whether the messages made sense.

### C2b. Tuning while listening: Listen Zoom and fine tuning

- [ ] With listening on, check the sidebar section is called Listen and no
  sidebar text is cut off on the left.
- [ ] The Listen Zoom shows under the waterfall. At full span on the main
  display, tune to a carrier: the zoom shows it sharp, with the cyan
  passband, the orange VFO line and mode label, and (if set) the yellow
  analysis band edges.
- [ ] On the zoom: click a signal, drag across a signal to set a new
  passband, drag inside the passband to move it, drag an edge. Scroll and
  ⌥-scroll; click the zoom and use the arrow keys (⇧ for ten steps).
- [ ] On the main display at full span: drag the narrow cyan passband to move
  it, and grab just outside it to change the width. ⌥-scroll fine-tunes.
- [ ] ⌥⌘Z zooms the main display to the VFO and back; ⌥⌘J (Tune to Carrier Center) moves to the
  nearest signal; ⌥⌘← ⌥⌘→ ⌥⌘↑ ⌥⌘↓ step the VFO and filter.
- [ ] Click Window on the zoom's header: the zoom and the Listen
  controls move to a Listen window and leave the main window. Its title bar
  reads the listening frequency, mode, filter and span, and follows changes. Dock (or
  closing the window) brings them back.
- [ ] Change the zoom's span, fold it, change its height; relaunch and check
  they are remembered.
- [ ] The zoom's header has labelled Tune, Filter and Span groups: the
  filter's − and + sit either side of its cyan width, and Span is a pop-up
  button. Center, Main: zoom here and Window carry text labels. Hold the
  pointer still over each control: a tooltip should show after about a
  second (report if none do).
- [ ] The header's buttons (tune arrows, Center (always as a word), filter − + and
  reset, Main: zoom here, Window) each have an outline. Each tooltip starts
  with the button's name on its own line.
- [ ] Narrow the main window: the zoom's header stays on one line, dropping
  its group labels and button titles to icons (tooltips still work).
- [ ] Center (to carrier center) and Snap clicks by mode: AM and CW land on the carrier (CW
  only on a narrow tone); NFM/WFM in the middle of the signal; USB 300 Hz
  below the voice and LSB 300 Hz above it. Over plain noise Center does
  nothing and a click lands where it falls.
- [ ] The grab bar along the zoom's top edge (with a grip in the middle)
  resizes it; double-click it for the default height.
- [ ] Turn listening on and watch the zoom waterfall fill: it scrolls at the
  same rate the whole time (no squeezing once it reaches the bottom).
- [ ] With the span on Auto in USB, step the filter between about 1.5 and
  3 kHz: the span stays put. Switch to NFM: the span widens once, and the
  older waterfall lines stay, drawn at their own frequencies.
- [ ] Point at the zoom: a crosshair with frequency, offset from the VFO
  and level. On the main spectrum, a white bracket marks the zoom's span.
- [ ] Under the Listen section's VFO field, "Receiver hears …" shows the
  span the receiver is tuned to. Type a frequency inside it: listening
  moves there. Type one outside it (for example 10 MHz above): the VFO
  stays, an orange note says it is outside, and Move Receiver There retunes
  the receiver and listens on it; Cancel keeps things as they were. Type
  one the receiver can't tune to (5000 MHz on the RSPduo): no Move button.
- [ ] Type a receiver frequency far from the VFO: Listen follows to the new
  center. Then type a receiver frequency 0.9 MHz from the VFO (at 2 MS/s),
  so the VFO lands in the filtered strip at the edge: the Listen section and
  the zoom's header say nothing is heard; Bring VFO Back returns it inside.
- [ ] "Receiver hears" covers the clean 1.6 MHz at 2 MS/s, not the whole
  2 MHz. Drag the receiver away from the VFO: the VFO stays put, then is
  held just inside the edge (not at the very edge). With the VFO near an
  edge, the zoom is black beyond the capture (no wrapped-around signal),
  in the strip and the pop-out window, at either edge, with a 1 MHz span.
- [ ] Drag, click, scroll or step (⌥⌘←/→) the VFO towards an edge: it stops
  at the edge of "Receiver hears", not the raw edge. Typing a frequency
  further out still works and shows the note with its two buttons.
- [ ] With Snap clicks on: click near a carrier, then Center. Click again
  inside the passband: the VFO goes to the exact spot. Click outside it, or
  on another signal: it snaps. Snap clicks' tooltip reads "Click near a
  signal to tune to its center…".
- [ ] In the Listen window, with another window in front, one click on Center
  (or a step button) acts at once. The Filter field shows its whole unit
  ("199.4 kHz") at wide filters.
- [ ] Retune the receiver a few times (type, drag, Up/Down), then Back and
  Forward under its frequency: each drag is one step. Recent lists them,
  newest first. Same under the Listen VFO field, after clicking a few
  signals; Back to a frequency outside the receiver's span moves the
  receiver.
- [ ] Last in the Gain box, "No ADC overload" in grey. Turn the gain up
  until Overload shows in the status bar: that line turns red with "ADC
  overload: turn down IF gain" (only "turn down", never "raise"), its
  tooltip names the next LNA state to try, and nothing in the sidebar moves. Nothing in the Receiver section
  is cut off at the right edge (MHz stepper, Turn Off, dB, Tuner 2).
- [ ] Turn the gain up just until Overload flashes now and then: the red line
  and the status bar's Overload stay on for about 3 seconds after each flash,
  and the System Log shows "ADC overload reported N times".
- [ ] Dual tuner on. Drag the IF gain hard back and forth for a few minutes,
  on Tuner 1 and then on Tuner 2: the waterfall's noise follows the slider
  while you drag (within a fraction of a second), and the receiver keeps
  running. If a step is slow, the System Log says "Gain change slow: …"
  with the time the driver and the confirmation took.
- [ ] Dual tuner on. Drag the IF gain and stop: "Applying gain…" shows under
  the slider while you drag, nothing changes at the receiver until the slider
  rests, and the waterfall changes once, about 1.5 s after you stop; the note
  then goes away. With one tuner the waterfall still follows the slider
  while you drag, with no note.
- [ ] Detections, Carriers: the window and gear buttons show at the top
  right, and Sort has its own labelled row.
- [ ] Leave it streaming for a minute with Signal History's trace on and
  the Detections list open (Carriers, then Events): nothing in the sidebar
  nudges up or down as the lists and the repetition text update. The lists
  keep room for six rows inside a light outline.
- [ ] The Receiver section has one Gain block; inside an outlined box titled "In the RSPduo", top to bottom: the notches,
  LNA state, Receiver AGC, IF gain, the ADC overload line. The antenna input
  box no longer has the notches.
- [ ] LNA state (RSPduo) is a pop-up button: at 100 MHz it lists 0 to 9,
  each like "3: 18 dB less gain", with the pop-up arrows showing. Tune below 60 MHz: 0 to 6; pick
  Hi-Z: 0 to 4. Set 9 at 100 MHz, then tune to 7 MHz: it drops to 6.
- [ ] IF gain (was Gain red.): sliding right gives more gain, and the number
  reads as "48 dB less".
- [ ] With the Detections list showing carriers, pick an FM broadcast
  station and Listen: the mode becomes WFM with a note under it saying why.
  Listen on an AM or CW carrier likewise. Then pick another mode yourself:
  the note goes and your mode stays.
- [ ] Listen Zoom header, docked, at several main window widths: Tune,
  Filter and Zoom always show their names. Filter is a pop-up button of
  usual widths (2.7 kHz for USB) with narrower (→|←) and wider (←|→) arrow buttons either side; Tune, Filter and Zoom each sit in an outlined box; Zoom has bold − and + buttons either side of
  the span. Narrow the window: the extras turn to icons, then go into the …
  menu. ⌘-scroll and pinch over the zoom change the span.
- [ ] Switch on Receiver follows Listen. Click or step Listen inside
  "Receiver hears": the receiver stays put. Drag or step past its edge, or
  type a frequency 10 MHz away: the receiver retunes, parked beside the
  signal (receiver center mark off the passband), and Listen goes exactly
  there with no orange note. Retune the receiver (Up/Down or type): Listen
  moves by the same amount. With a recording open the switch is greyed out.
- [ ] Listen in NFM to a local 2 m repeater (for example its output near
  146.6 MHz): within a couple of seconds of someone talking, or in the tail
  after, "Access tone (CTCSS)" shows a tone such as "107.2 Hz". With no
  tone (a simplex call, or noise) it says "none heard". The line stays put.
  NOT YET TRIED on the Mac (2026-12-30, PR 123): no repeater with a tone was
  on the air during the test. Try it when one is.
- [ ] Turn Receiver AGC on: the IF gain slider greys out and follows the
  AGC, with "AGC: N dB less" under it changing as signals come and go (at
  most twice a second). Turn AGC off: IF gain stays at the last AGC value
  instead of jumping. The Overload flag clears after changing tuner, rate
  or filter (it stuck on before).
- [ ] Dual tuner: listen on Tuner 2, switch the main display to Tuner 1 and
  back. The VFO (and zoom) follow the tuner shown and return to where they
  were on each.

**Report:** whether tuning a narrow signal is now easy at full span; the
zoom's frame rate and CPU use (Activity Monitor) while listening.

### C2c. Reset to defaults

- [ ] Listen in NFM and drag the filter to about 25 kHz. The curved arrow
  beside the Filter slider lights up; click it: the filter is 12.5 kHz and the
  frequency has not moved. Try the arrow in the Listen Zoom's header and
  ⌥⌘0 the same way, and in WFM (180 kHz).
- [ ] Narrow the USB filter, switch to AM and back: USB keeps the narrow
  width. Reset it, switch away and back: it stays at 2.7 kHz.
- [ ] Change the FFT size and colors: Reset shows on the Spectrum heading and
  on the Waterfall heading, and each tooltip lists its own change. Click each:
  the setting goes back and that Reset disappears. Check the Listen heading, the gain controls and the two gear popovers under
  Detections too.
- [ ] Change a few settings in different sections, then app menu > Reset
  Settings to Defaults…: each is listed with its value now and its default.
  Reset one, then Reset All. Frequency, mode, volume, antenna input, sample
  rate and bias-T have not changed.

**Report:** any setting you expected in the list that was missing, and
whether the sidebar's Filter row still fits.

### C3. Band navigation, timers and the system log (PR 13)

- [ ] Receiver > Band (and the Band menu in the sidebar's Receiver section):
  bands sit in submenus by service (Broadcast, Shortwave broadcast, Amateur
  HF, Amateur VHF/UHF, Aviation & marine, Personal radio, ISM & data, Time
  signals), and each shows its centre frequency, for example
  "SW 31 m (9.65 MHz)". Pick a few amateur and broadcast bands, then check
  your last five picks appear under Recent at the top, newest first, and are
  still there after quitting and reopening. Save one of your own with Save
  Current as Band….
- [ ] With an HF-only receiver profile (one of the ham radios), VHF/UHF
  bands are greyed out and can't be picked; a whole submenu greys out when
  none of its bands can be tuned. With the RSPduo (1 kHz to 2 GHz) every
  band is enabled.
- [ ] Step through a band with ⌘← and ⌘→; slide the tuner by scrolling
  sideways at full span.
- [ ] Check the Stream and Since change timers reset when they should.
- [ ] Open the system log from the timer menu and with ⌥⌘L. It should open
  as a separate window you can move and resize, and the main window should
  keep working while it is open. New lines appear at the bottom as they
  happen.

**Report:** any band preset in the wrong place.

### C4. Carrier inventory and memory (PRs 17, 18)

On 40 m or 20 m in the daytime, or a busy part of the HF broadcast bands:

- [ ] Switch the sidebar list to **Carriers On Now**. Carriers should be
  listed within a second or two, each with a modulation class after about
  a second of signal.
- [ ] Check that WWV reads as Carrier or AM, and that an FT8 or RTTY signal
  reads as FSK with a sensible shift and symbol rate (FT8: 8 tones, 6.25 Hz
  spacing, 6.25 baud).
- [ ] Open the Detections window (the window button beside Carriers or
  Events in the sidebar's Detections section) and look at all three tabs: carriers,
  events, and the carrier log chart.
- [ ] Rename a user on a steady carrier (⋯ in the sidebar), quit, relaunch
  and come back to the same frequency. The carrier should come back as
  **Returning** with the name kept.
- [ ] Use Save I/Q and Waterfall Picture on one carrier. A SigMF file and a PNG
  should appear in `Recordings/Carriers`.

**Report:** the modulation classes and symbol rates you saw on known signals;
any signal clearly classed wrong (a screenshot of the row helps).

### C5. Background tools (PR 14)

- [ ] On a quiet band, press **Pick Quiet Zones**. Teal zones should be drawn
  away from carriers.
- [ ] In an inspector's Background tab, Compute, then **Save Survey**. Change
  the antenna or turn on a noisy device nearby, Compute again and
  **Compare with** the saved survey.
- [ ] Analysis > Detection: toggle detection (⇧⌘D) and the marks (⇧⌘E).

**Report:** the kurtosis and Vd you see on a quiet band (Gaussian noise is 3
and 1.05 dB); whether the comparison picked up the change.

### C6. Automatic scanning (PR 22)

- [ ] Analysis > Scan > Scan Ranges, pick an HF preset (or Add Current Span to
  Scan Plan), then Start Scan (⌥⌘S).
- [ ] Open Scan Plan and Results…. Watch the step in progress move across the
  stitched spectrum. A step with carriers should stay longer (about 2.5 s)
  than an empty one (about 0.55 s).
- [ ] Pause and resume (⇧⌥⌘S). Retune by hand during a scan: it should stop
  and leave the receiver where you put it.
- [ ] After a pass or two, look at the Bands tab (floor, occupancy, P.372
  comparison) and the Carriers tab. Double-click a carrier to tune there.

**Report:** time per pass shown versus real; whether known carriers appear in
the Carriers tab; anything odd in the P.372 verdicts.

### C7. Frequency calibration against WWV (Phase 2 gate, part 1)

At midday, when WWV is strongest:

- [ ] Tune 10 MHz. Calibration > Frequency Reference… > Correct Frequency
  Against a Known Signal…. ⌥-click the WWV carrier to fill in the measured
  frequency, choose WWV 10 MHz and **Apply Correction**.
- [ ] ⇧-drag a box on the carrier, Inspect, Measure. The center should be
  within its stated uncertainty of 10.000000 MHz after the correction.
- [ ] Repeat on WWV 5 or 15 MHz without changing the correction.

**Report:** the measured offset in ppm, the corrected center frequency and
its uncertainty at both frequencies.

### C8. Ionosonde and OTH radar sweeps (Phase 2 gate, part 2)

HF sweeps are easiest to see with a wide span: 10 MS/s on the Hi-Z input,
a slow waterfall and a few minutes of history.

- [ ] Look for an ionosonde: a fast diagonal line crossing the whole span,
  often on the hour or quarter hour. ⇧-drag a box over it and **Track
  Sweep**.
- [ ] Look for an OTH radar: repeated short sweeps in a 10 to 40 kHz wide
  band, often between 6 and 25 MHz. Track Sweep on a box over several of
  them, then Inspect and Measure.
- [ ] Compare the sweep rate and bandwidth with the SigIDWiki entry for the
  radar it looks like.

**Report:** the frequency, sweep rate and bandwidth of each sweep you tracked,
with a screenshot. This is the Phase 2 gate, so these are tracked by hand.

### C8b. Chirp finder on the air

- [ ] In daytime, tune 12 MHz at 6 MS/s with the HF antenna, turn on
  Analysis > Chirp Finder > Listen for Chirps, and leave the tuning alone for
  an hour. After dark, repeat around 6 MHz.
- [ ] Note the app's CPU use in Activity Monitor with the finder off, on, and
  on with "Also search for other rates" turned off in Sweep Rates….
- [ ] When a sounder shows a "Next here" time, watch the waterfall at that
  moment for a faint slanted line starting at the left edge.

**Report:** the Sounders tab after each hour and the exported CSV; the three
CPU figures. No chirps in an hour is a result too: say what you were tuned to.

### C8c. A box on a saved region

- [ ] Save a region that holds a signal you know (⇧-drag a box, **Save
  I/Q**), then open the saved file. Draw a box over all of the waterfall's
  width and choose **Identify**. The box stops at the gray sides, and the list
  should show the same signal as a box on the signal alone.
- [ ] For a carrier that wanders in frequency, expect a "Frequency drift" row
  with the lowest and highest frequency, and where it started and ended.
- [ ] For a data or voice burst a few kHz wide, expect a −3 dB bandwidth of
  that order too, not a small part of it, even when the burst is faint.
- [ ] Press **Try** on a match after the box has left the raw signal buffer
  (30 s by default). It should run on the box's own copy, not say that the
  signal is no longer in memory.

**Report:** the list and the notes for both boxes.

### C8d. ALE and MIL-STD-188-110A on the air

Not tried on the air yet (2026-12-30).

- [ ] HF antenna, 2 MS/s, centered at 11.6 MHz by day or 7.6 MHz after dark,
  with a waterfall slow enough to see bursts of a second. ALE is a burst
  about 2 kHz wide made of eight tones, 1 to 10 s long. The modem is an even
  block about 2.7 kHz wide.
- [ ] ⇧-drag a box over a whole burst, a little wider than the signal, and choose
  **Identify**. A second or so after the measurements, the line should read
  "ALE" or "MIL-STD-188-110A modem" with the speed, and the opened line should
  say what fitted and the USB dial frequency. For ALE it should also list who
  sounds or calls whom ("Sounding from …", "Call to … from …"), never a message.
- [ ] Do the same on an SSB voice. It must not read as either.
- [ ] Save each box with **Save I/Q**, right or wrong.

**Report:** the headline and the check's text for each box, and the saved files.

### C9. Live FT8, FT4, WSPR, Meshtastic, D-STAR, P25, System Fusion, CW, RTTY, FSK, PSK31, MFSK16, APRS, SSTV, SELCAL, ADS-B, FreeDV and HD Radio (Phase 3 and 4 gates, PR 43)

Open the Decoders window (Decode > Decoders Window…, ⇧⌘K) for these, except the first
three steps, which need only the main window.
The Decode menu is right after the Listen menu.

- [ ] **Decode panel:** with the Decoders window closed, tune to 7.1 MHz at 2 MS/s. A
  line named Decode should be at the bottom of the main window. In Add Decoder, FT8 should be
  under "Can run now" with "at 7.074 MHz", and ADS-B under "Nothing to read here
  now". Choose FT8: a violet tab should open and messages should come every 15 s,
  the newest at the top, and no window should open. Scroll down in the text: it should stand
  still when new messages come, and "Show 3 New" should appear and go back to the top. Same in
  the Decoders window's Messages list. Add RTTY, go back and forth between the tabs, press
  Listen Here on FT8 (Listen should go to 7.074 MHz), then press Stop.
- [ ] **Decode panel, size:** drag its top edge, double-click the edge, fold it with the
  triangle, hide it with View > Decode Panel, then click a violet name above the waterfall:
  the panel should come back open at that decoder. Quit and open the app: the height
  should be as you left it. The edge of the Listen Zoom should still drag as before.
- [ ] **A box's result:** ⇧-drag a box over some FT8 signals, at least 15 s tall, and
  choose Decode > FT8 in the box's tool bar. The messages should show under the
  buttons, beside the box. Try Copy Text, then CW on the same box, then Close Result. Repeat with
  a box low on the waterfall and with a narrow window: the whole result
  should stay in view and no button should be cut off.
- [ ] **FT8:** Hi-Z, 14.074 MHz, 2 MS/s. Turn on Decode > Live FT8. The
  Messages tab should list "FT8 14.074 MHz" as a live band, and decodes
  should appear at the end of each 15 s slot with UTC times. Run WSJT-X on
  another radio at the same time if you can and compare a few minutes.
- [ ] **FT4:** Hi-Z, 14.080 MHz, 2 MS/s. Turn on Decode > Live FT4. The
  Messages tab should list "FT4 14.080 MHz" as a live band, with messages
  every 7.5 s while FT4 is on the air (busiest in contests and on weekends).
  With Live FT8 on too, both should go on. Then ⇧-drag a box over one FT4
  signal, at least 5 s tall, and use Decode > Decode Selection > FT4.
- [ ] **Long call signs:** with Live FT8 on, look for a call with a slash or a
  special event call, such as "CQ PJ4/K1ABC". Replies to it show the other
  station in angle brackets, as `<W9XYZ>` if it was heard on that band in the
  last hour and as `<...>` if not. "<i3=4 message>" should not appear.
- [ ] **WSPR:** tune 14.0956 MHz and turn on Live WSPR. Decodes should appear
  at the end of each even-minute slot.
- [ ] **Decode Selection:** ⇧-drag a box over a few FT8 signals and use
  Decode > Decode Selection > FT8. The result beside the box should say
  how many messages it read. Then choose D-STAR on the same box: it should say
  none was found.
  There should be one Decoders window, however it is opened. Make the window
  narrow: a long message should wrap, so all of it can be read.
- [ ] **Identify and try:** ⇧-drag a box around one clear FT8 signal, at
  least one 15 s slot tall, and choose **Identify**. When FT8 is among the
  matches, press **Try FT8 Decode**. Expect the message, an SNR and a bit
  error rate, or a reason it did not decode. The listening frequency and
  filter should not change.
- [ ] **Meshtastic:** with your own node on LongFast, put tuner 2 on 906.5 MHz
  at 2 MS/s and turn on Live Meshtastic. Before adding a channel, packets
  show header only. After Add Default LongFast Channel, your node should
  show with its ID, name, hops and level. At 2.048 MS/s the window should
  say the rate must leave a whole multiple of 250 kHz.
- [ ] **D-STAR:** put the Listen frequency on a D-STAR repeater or your own
  radio's frequency and turn on Decode > Live D-STAR. For your own radio use
  its lowest power (1 W or less) from at least 20 m away, and never connect it
  to the receiver by cable. Each transmission should list your callsign and
  the called one, then your 20-character message if the radio sends one.
  Key up before turning Live D-STAR on once too: the callsign should still
  show, marked "joined after the start". The line at the top should change
  from "listening, no D-STAR signal now" to "D-STAR signal, reading it".
- [ ] **D-STAR from a recording:** open a recording of a D-STAR transmission,
  put the Listen frequency on it and turn on Live D-STAR. The callsigns should
  appear while it plays, with the recording's times, and be listed once
  however often it loops. Pause it: the window should say so.
- [ ] **D-STAR as a Listen mode:** turn on Listen, set NFM with a 10 kHz filter,
  then press D-STAR on the Digital row. The sound should stop, the filter show
  12.5 kHz, and callsigns and messages appear in the Listen section. Press NFM:
  the sound and the 10 kHz filter come back. ⌥⌘7 also picks D-STAR.
- [ ] **D-STAR and carriers:** with D-STAR picked, right-click a narrow signal in
  the 2 m band and choose Listen Here: D-STAR stays, and a note says "Kept
  D-STAR". Do the same on an FM broadcast station: the mode changes to WFM.
- [ ] **P25:** put the Listen frequency on a P25 Phase 1 channel (NFM sounds
  like a steady harsh buzz on it) and turn on Decode > Live P25. Each call
  should be one line, such as "Radio 1234567, to talkgroup 4660, not encrypted,
  network 293", that fills in during the call. An encrypted call says ENCRYPTED
  with the cipher and key number. There is no sound from the decoder. On a control
  channel the line says so.
- [ ] **System Fusion:** put the Listen frequency on a System Fusion repeater or
  radio in an amateur band and turn on Decode > Live System Fusion. Each
  transmission should be one line with the call sign and the repeater.
- [ ] **P25 and System Fusion from a box:** ⇧-drag a box at least 1 second tall
  over the signal and choose P25, then System Fusion, under Decode. The right
  one should show the call; the other should say none was found.
- [ ] **FreeDV voice:** set 14.236 MHz in the daytime, turn on Listen and
  press FreeDV on the Digital row (or ⌥⌘8). While someone transmits, the
  Listen section should say "Hearing a FreeDV V2 signal", give its middle
  (about 14.2375 MHz) and play the voice; the call sign follows in 5 to 15
  seconds and the Decoders window gets one line per transmission. Between
  transmissions Listen is silent; "Play sideband between voices" brings back
  the hiss. Record Audio should save the voice. Press USB: sideband sound
  comes back at once.
- [ ] **Third-party notices:** Help > Third-Party Notices opens a window with
  the licenses of RADE, Opus, freedv-backend and ft8_lib.
- [ ] **CW to text:** put the Listen frequency on a Morse signal (mode CW, for
  example near 7.030 or 14.030 MHz; W1AW sends practice code on 7.0475 and
  14.0475 MHz at the times on arrl.org) and turn on Decode > Live CW to Text. The Decoders window
  should open, the line at the top should change from "listening, no Morse
  found now" to "Morse signal, reading it", and the text should grow on one
  line, about 5 s behind the sound. Tune to a voice signal: no text should
  appear.
- [ ] **CW in a box:** draw a box over 10 s or more of one or several Morse
  signals and use Decode > Decode Selection > CW (Morse). Each signal should
  give a line with its own frequency.
- [ ] **RTTY to text:** W1AW sends bulletins Monday to Friday at 6 PM and 9 PM
  Eastern on 3.5975, 7.095 and 14.095 MHz, in RTTY, PSK31 and MFSK16, about 1.5 kHz
  above those frequencies. RTTY comes first on Monday and Thursday, second on
  Wednesday and Friday, and last on Tuesday (check arrl.org/digital-transmissions).
  RTTY shows as two lines 170 Hz apart; during PSK31 (one line) and MFSK16 (a band
  250 Hz wide) no text should appear. Set mode LSB, put both tones inside the Listen
  filter and turn on Decode > Live RTTY to Text. The Decoders window should say
  "RTTY signal, reading it", and each line sent should be a line in the log,
  2 to 3 s behind the sound. In LSB with a 2.7 kHz filter, a Listen frequency
  3 kHz above those published puts the signal in the middle of the filter. Weekends bring contest stations near 14.080-14.100 MHz.
- [ ] **RTTY while tuning:** with text coming in, move the VFO by 100 Hz a few
  times, both tones still inside the filter. The line should go on, without
  pieces on lines of their own.
- [ ] **Where a decoder looks:** turn on Live FT8 and Live RTTY on 80 m. The top of
  the Messages tab should name both in one line, closed. Open it with its triangle: each has a line with a Looks in pop-up button and its exact
  frequencies. In Settings > Decoders, set FT8 to Listen filter and move Listen: its frequencies and violet
  mark should follow. Set it to Analysis band with none set: the window should say so.
  Drag one on the spectrum: FT8 should read only between the yellow lines. Turn
  Listen off: RTTY's line should say that decoding goes on.
- [ ] **Settings window:** press ⌘,. It should open with five tabs, and Settings…
  should be in the app menu. On each tab, change one setting, close the window and
  check that the app follows at once; quit and relaunch, and it should be kept.
- [ ] **Shortcuts to a tab:** the gear in the Propagation section should open Online
  Data; File > Save Folder Settings… and Change… under saved carrier data should open
  Files; Decode > Decoder Settings… should open Decoders; the timer menu's Choose
  Timers… should open General. Try each with the Settings window already open on
  another tab.
- [ ] **Save folder in Settings:** under the folder in Settings > Files should be its
  drive's name and the space available, such as "Macintosh HD: 812 GB available", then
  the room for recording. Choose a folder on another drive: the name should change.
- [ ] **Labels beside number sliders:** in the Scan window and in Settings > Online Data,
  each slider's label should be there once, with its value box beside it.
- [ ] **Settings sheets:** Change… under Save folder and Reset Settings… should each
  open over the Settings window and close with Done.
- [ ] **Hide the marks:** View > Decoder Marks should hide and show the Decode bar and
  the violet lines, and messages should keep coming.
- [ ] **Where it is decoding:** with Live RTTY on, a Decode bar should appear above
  the waterfall with the name RTTY in violet, and violet lines at the edges of the
  band on the spectrum, waterfall and Listen Zoom. With text coming in the name is
  filled and the lines solid; without a signal, outlined and dashed. Turn Listen
  off: the marks on the main display should stay.
- [ ] **Several decoders:** turn on Live CW as well: the two names should sit side by
  side, not over each other. Point at one for its frequency and width. Click it: the
  Decode panel should open at that decoder's text. Show in Window there should bring the
  Decoders window to the front with the newest line selected. Click
  the name in the Listen Zoom, also in its own window: the same. Zoom elsewhere:
  the names should move to the edge with an arrow.
- [ ] **Decode bar:** the violet should be easy to tell from the cyan filter, orange
  VFO and pink markers. Turn all decoders off: the bar should go, with no gap.
- [ ] **RTTY in a box:** draw a box over 5 s or more of both tones and use
  Decode > Decode Selection > RTTY. Hold the pointer over the RTTY Settings menu: Speed,
  Shift and Tones should each say Automatic.
- [ ] **Two tones without text:** box a steady two-tone signal that is not RTTY.
  The result should say there is a two-tone signal and how far apart its tones
  are, with no garbage text in the log.
- [ ] **FSK in a saved box:** use Decode > Decode Recording… on the saved box of a two-tone signal. The
  Messages list should have a line such as "2-tone FSK, 850 Hz shift, 75 baud carrying 50 baud data",
  the name of a sync pattern if it has one, and then the bits in columns.
- [ ] **FSK in a box:** draw a box over 15 s or more of both tones and use Decode > Decode
  Selection > FSK (Shift, Speed and Bits). The result under the box should say that it found 1 two-tone signal.
- [ ] **FSK live:** with both tones inside the Listen filter, turn on Decode > Live FSK Shift, Speed and
  Bits. After about 10 s the Decode panel should say "two-tone signal found" and list what it is, then a few lines of bits every 5 s. Move
  Listen by 100 Hz: the bits should go on. On voice and Morse nothing should be listed.
- [ ] **PSK31 and MFSK16 to text:** during W1AW's bulletins (above), turn on
  Decode > Live PSK31 to Text and Decode > Live MFSK16 to Text as well. PSK31 is one
  narrow line about 1.5 kHz above the published frequency, MFSK16 a band about
  250 Hz wide. The text should grow line by line, PSK31 about 2 s behind the
  sound and MFSK16 about 5 s, and only the decoder of the mode being sent should
  show text. PSK31 is also heard most days at 14.070-14.073 MHz (USB): narrow the
  Listen filter to choose one signal.
- [ ] **PSK31 and MFSK16 in a box:** box 10 s of each and use Decode > Decode
  Selection. A box over several PSK31 signals should give a line or more for each.
- [ ] **No false text:** with Live RTTY, PSK31 and MFSK16 to Text on, listen to
  SSB voice for a few minutes, then to Morse. None of the three should print text.
- [ ] **APRS (four real packets read from recordings, live not yet, 2026-12-31):** tune near 144.390 MHz (the North American
  channel) at 2 MS/s with a VHF antenna and turn on Decode > Live APRS. The
  Decoders window should list "APRS 144.390 MHz" as a live band. Packets should
  appear one line each, with the sender and what it says: a position, a message,
  weather. A busy area gives several a minute.
- [ ] **APRS, standard frequencies only:** near 145 MHz with Live APRS on, put Listen on
  145.050 MHz: the list should show it beside 144.390. In Decode > Where Decoders Look,
  set APRS to Standard frequencies: 145.050 and its violet mark should go, and stay away
  when Listen moves.
- [ ] **APRS, no waiting:** with Live FT8, FT4, CW, PSK31 and SSTV on as well, watch
  144.390 MHz in the waterfall. A packet should be listed 1 to 3 seconds after its
  burst appears, and each one only once.
- [ ] **APRS, voice:** put the Listen frequency on an FM voice repeater in the 2 m
  band with Live APRS on, for a few minutes. No packet should appear.
- [ ] **APRS in a box:** box one packet burst, about 1 second, and use Decode > Decode
  Selection > APRS (Packet Radio).
- [ ] **A recording after Tuner 2:** in dual tuner mode show Tuner 2, then open a
  recording. It should draw, sound and decode at once. Open the receiver again:
  Tuner 2 should still be the one shown.
- [ ] **SSTV (part of a picture read on the air 2027-01-01, a whole one not yet):** Listen on 14.230 MHz, mode USB, filter 2.7 kHz or wider.
  Turn on Decode > Live SSTV Pictures. Open the Decoders window on the
  Pictures tab. When you hear the fast ticking warble of a picture, it should grow
  line by line, with its mode under it. Afternoons and weekends are busiest.
- [ ] **Decoders window, narrow:** make the window as narrow as it goes. All its
  tabs, from Messages to Outside Decoder, should stay in view. The Pictures tab's
  status lines should be about SSTV only.
- [ ] **SSTV while tuning:** during a picture, move the Listen frequency a few
  kilohertz away and back, also with a picture that is not on a standard frequency. The picture should go on to its end.
- [ ] **SSTV, standard frequencies:** tune near 14.230 MHz, turn on Live SSTV Pictures
  and put Listen 5 kHz or more away. A picture sent on 14.230 MHz should still appear,
  and go on when Listen moves. The Pictures tab's status line says SSTV 14.230 MHz.
- [ ] **SSTV, keep it:** press Save Picture… and open the PNG file. Press Copy and
  paste it in Notes. Remove takes only that picture away.
- [ ] **SSTV in a box:** box a whole picture and use Decode > Decode Selection > SSTV
  (Pictures).
- [ ] **SSTV, voice:** listen to SSB voice and then Morse for a few minutes. No
  picture should appear.
- [ ] **SSTV from the space station:** when ARISS announces pictures, tune near 145.800 MHz at
  2 MS/s during a pass, with Live SSTV Pictures on.
- [ ] **SELCAL, live (read from a recording, not yet live):** tune to 8.9 MHz and turn on
  Decode > Live SELCAL Aircraft Calls. The Decode bar should mark 8.815 to 8.965 MHz and
  the panel's tab should say it is listening. Put Listen on 8.846 MHz, USB. After two pairs
  of tones, a code such as AB-CD should be listed within about 4 s, with its time and the channel's
  frequency. Voice should list nothing.
- [ ] **SELCAL in a box:** box both pairs of tones and use Decode > Decode Selection >
  SELCAL (Aircraft Calls). The code should show under the box.
- [ ] **Band plan on HF:** with Expected Modes and Channels on, look at 8.8 to 9 MHz: "USB
  voice, SELCAL" and the oceanic routes, such as Caribbean at 8.846 MHz. At 6 MHz it should say AM,
  at 7.2 MHz LSB and at 14.2 MHz USB.
- [ ] **FT8 while tuning:** with Live FT8 and one of the text decoders on, move the
  Listen frequency a few times. No FT8 message should be listed twice.
- [ ] **D-STAR bands:** move the Listen frequency to 143 MHz. The window should say
  D-STAR is decoded only inside the amateur bands. Turn on Settings > Decoders >
  Include MARS and CAP bands: it should now say it is listening there. Turn it off.
- [ ] **ADS-B (passed at 6 MS/s with an RSPduo, 2026-12-31: the aircraft matched
  a flight tracking site):** connect an antenna that works near 1 GHz, near a window or
  outdoors. Set 6 MS/s, then choose Decode > Live ADS-B Aircraft. The Decoders
  window should open on the Aircraft tab. Press Tune to 1090 MHz: the status
  should read "listening", then "reading aircraft", with a row per aircraft.
  Flight, altitude, speed and position fill in within about 10 seconds for a
  near one. Compare a few with a flight tracking site or another ADS-B
  receiver. If nothing shows, turn the gain up, then down: near aircraft can
  overload the receiver.
- [ ] **ADS-B, narrow:** set 2 MS/s. An orange line should say that only the
  strongest aircraft can be read. Tune to 100 MHz: it should say 1090 MHz is
  outside the capture. Click each column header: the list should sort by it.
- [ ] **ADS-B to a map program:** with aircraft on the list, turn on Send to map
  programs on this Mac at the bottom of the Aircraft tab. It should say no
  program is connected yet. Connect a map program to 127.0.0.1, port 30003
  (BaseStation, also called SBS) or 30005 (Beast), whichever it reads: the
  line should say 1 program is connected and count messages, and the map
  should show the same aircraft. Turn it off: the map should stop. The ports
  behind the Ports button should be editable only while it is off.
- [ ] **ADS-B from a recording:** record 10 s at 1090 MHz and 6 MS/s, open the
  recording and play it with Live ADS-B on: the same aircraft should show. Then
  try Decode Selection > ADS-B on a box: the Messages tab should list one line
  per aircraft.
- [ ] **Weather balloons, simulated:** take the recording `TEST_weather_balloons_403000kHz` (100 s, made on a
  computer) and choose that file in Decode > Decode Recording…. The Balloons tab should list three balloons: an RS41
  on 402.955 MHz, serial T0000001, rising 5 m/s to 5,495 m, -9.5 °C, 48% humidity; a GRAW DFM-17 on
  403.008 MHz, serial 27000001, falling 20 m/s to 6,024 m, -14.4 °C; and a weak RS41 on 403.050 MHz, serial
  T0000002, rising to 20,495 m. The steady line at 402.985 MHz should not be listed. Clear the list, turn on
  Live Weather Balloons and play the recording: the same three should build up, the RS41
  temperature and humidity within a minute.
- [ ] **Weather balloons, real:** US stations release them up to an hour before 00:00 and
  12:00 UTC, and they can be heard for about two hours. Use an antenna for
  400 MHz with a clear view of the sky. Choose Decode > Live Weather Balloons: the Decoders
  window should open on the Balloons tab. Press Tune to 400-406 MHz and set 6 MS/s or more
  to see the whole band (at 2 MS/s, try 401, 403 and 405 MHz in turn). The
  status line should name the part of the band being watched. Within
  a few seconds of a balloon's signal showing as a narrow line on the waterfall, a row should appear with
  its serial number, position and height; the height should rise about 5 m
  each second. An RS41's temperature and humidity say "waiting" for up to a minute.
  Compare the position with a balloon tracking site.
- [ ] **Weather balloon in a box:** draw a box of a few seconds around such a signal and choose Decode >
  Decode Selection > Weather Balloon (Radiosonde): the Messages tab should get one line for the
  balloon. On a box elsewhere it should say that none was found.
- [ ] **Weather balloons, away from the band:** tune to 100 MHz with the decoder on: an orange
  line should say where to tune.
- [ ] **Outside decoder:** install DSD-neo from its GitHub page. Put the
  Listen frequency on an unencrypted digital voice signal (your own D-STAR
  radio, or a P25 or DMR channel) and choose Decode > Send Channel to Another
  Program…. Pick the signal's type, turn on the switch, press Copy and paste
  the command in Terminal, in DSD-neo's folder. The tab should say "1 program
  connected", and DSD-neo should list the call and play the voice. Then move
  the Listen frequency to 880 MHz or another blocked band: the tab should say
  "Not sent" and why.
- [ ] **Add-in decoders:** Settings > Decoders should list HD Radio and Digital voice,
  each with whether its program is there. Without nrsc5, the Decode menu, Add Decoder
  and the Listen section should also say HD Radio needs an add-in.
- [ ] **HD Radio, install:** press Set Up… there, in the Listen section, or in the
  Decoders window's HD Radio tab: the same dialog opens. Open "Show what it runs",
  then press Install nrsc5: a Terminal window runs the lines and asks whether to
  trust the recipe. When it ends the dialog should show where nrsc5 is by itself.
  (With nrsc5 already installed, `brew uninstall nrsc5` first.) Without Homebrew the
  button is dimmed and step 1 says why. It takes the version named in the recipe, `5c0de4d`.
- [ ] **Digital voice, connect:** press How to Connect…, then Start Sending with a
  receiver running. Copy the Command should turn on, and the line at the top should
  change when DSD-neo connects. Closing the dialog should not stop the sending.
- [ ] **HD Radio, station:** tune the receiver near a strong FM station that
  has HD Radio, at 2 MS/s, with the MW and FM broadcast notch off, and
  put the Listen frequency on it. Within about 5 seconds the tab should say
  "receiving the digital signal" and show the name, then the title.
- [ ] **HD Radio, sound:** turn on Listen in WFM. FM should play first, then
  change to the digital sound with no click or gap, and the Listen section
  should say it is playing HD1. Pick HD2 in the tab: FM plays for about 5
  seconds, then HD2. Turn off "Play it in Listen": FM comes back.
- [ ] **HD Radio in the Listen section:** on the same station in WFM, turn on HD
  Radio there. The label should change from FM to HD1, with filter and squelch
  dimmed and a short note. Pick HD2 beside it: FM, then HD2. Weaken the
  signal (shorter antenna, less gain) until it drops out: the label should say
  FM and the text that the HD signal dropped out.
- [ ] **HD Radio, whether it is looking:** with HD Radio on, pick CW, then
  NFM. The row should dim, keep its check mark, have no FM or HD label, and
  say it is not looking because it needs WFM. Pick WFM: it says it is
  looking, then plays HD1. Move to a station without HD: after about 5
  seconds it should say no HD signal was found there. Move to 120 MHz: it
  should say the frequency is outside the FM band. With HD Radio off, the
  row is only there on an FM station in WFM.
- [ ] **HD Radio, away and back:** move the Listen frequency to a station
  without HD Radio, then to 120 MHz: FM (or nothing) plays and the tab says
  why. Turn Live HD Radio off, and check in Activity Monitor that no nrsc5
  is left running. Do the same after quitting the app with it on.
- [ ] **Privacy gate:** tune tuner 2 into a blocked band, for example
  880 MHz. Nothing should decode, and the window and system log should give
  the reason.
- [ ] Record 2 minutes of IQ around 14.074 MHz (⇧⌘R) and run Decode >
  Decode Recording… on it: the decodes should match the live ones. Keep real
  recordings off GitHub: they can show where you are.

**Report:** decodes per slot next to WSJT-X's for the same minutes (calls
can be shortened); whether your Meshtastic node showed with ID, preset and
RSSI (Phase 3 gate); anything that decoded in a blocked band (it never
should).

### C10. A day of unattended monitoring (PR 23)

- [ ] In the Monitoring window, add a session: Watch, 1 hour, starting a few
  minutes from now. Turn on **Unattended Monitoring**. Press **Run Now** to
  try it early, then **End Now**. A summary should appear in
  `Recordings/Reports`.
- [ ] Add a "New PSK on 40 m" rule and a "Beacon missed" rule. Leave the
  station on 40 m for an hour and check the Alerts tab.
- [ ] Add a Scan session for the next hour; it should start the scanner by
  itself and stop it at the end.
- [ ] Set Keep the Mac awake to "whenever monitoring is on", leave it
  overnight on the charger, and read the daily report in the morning
  (written at 00:05).

**Report:** the daily report (or its overview section), how many alerts fired
and whether any were plainly wrong, and whether the Mac slept anyway.

### C11. Your 433.92 MHz weather station (Phase 4 gate, part 2)

- [ ] Tuner 1 50 ohm (whip), 433.92 MHz, 2 MS/s. Wait for the weather
  station's sensor to send (often every 30 to 60 s); it shows as a short
  burst.
- [ ] ⇧-drag a box around one burst, Analysis > Open Selection as Bits, and
  Decode. Try Manchester or pulse width under Line code if NRZ gives noise.
- [ ] Compare a few bursts: the bits that hold temperature and humidity
  should change when the readings do, and the rest should stay the same.

**Report:** modulation, chip rate, line code, frame length, any CRC found,
and the hex of two or three frames with the readings the station showed at
the time.

## Part D: HackRF One (when it arrives, PR 38)

The driver is receive only. These come from the live-test list in
Docs/sdr-and-analyzer-profiles.md.

- [ ] `brew install hackrf`, then `hackrf_info` to check the board and
  firmware.
- [ ] `Tools/sigint-rx list` shows the HackRF One.
- [ ] `Tools/sigint-rx stream --hackrf --frequency 100e6 --rate 10e6 --seconds 10`
  holds about 10 MS/s with no gaps. Repeat at `--rate 20e6`.
- [ ] In the app, choose the HackRF in the Source pull-down. An FM station
  should show at the right frequency, with a DC spike at the center. The
  sidebar should show its own gain panel with "RF amp (+11 dB)" and "Antenna
  power (3.3 V)" switches, both off, and the -5 dBm input warning (orange
  while the amp is on).
- [ ] Raise the gain until Overload appears, then lower it until it clears.
- [ ] Unplug it mid-stream: the app should report the failure within a few
  seconds.
- [ ] With an active antenna, Antenna power should power it while enabled and
  turn off when the stream stops.
- [ ] LBE-1421: first check on a scope that its 10 MHz output never goes below
  0 V. Then connect it to CLKIN: sigint-rx should report "external 10 MHz
  clock in use". Unplug it and restart: the app should warn.
- [ ] Radar on the air: at 2.7 to 2.9 GHz, 20 MS/s, look for an airport
  surveillance radar or NEXRAD. Leave at least 15 s of signal in the raw IQ
  buffer, then Radar > Analyze Recent Signal as Radar. If pulses are marked
  clipped, lower the gain and try again.

**Report:** sample rates at 10 and 20 MS/s and any gaps; whether Overload and
the CLKIN warning behaved; the Radar window's Summary for any radar found.

---

## Not testable on the Mac yet

| Item | Why |
|------|-----|
| Identification by itself | Matching runs only when asked |
| tinySA Ultra+ and ham radio I/Q radios | Profiles only, no drivers |
| v1 exit criteria (OTH labelled, ionosondes logged automatically, one signal log) | Waits for automatic sweep detection and always-on identification |

## Report template

Copy this into a reply:

```
Build (About):
Self-Test (paste Copy Report):
A: notes per step, frame rate at FFT 65536 / 60 lines/s:
B: sigint-rx rates at 2/6/10 MS/s, gaps:
   unplug / sleep recovery:
   dropped samples after 30 min:
C1 replay vs live (frequency, floor):
C4 modulation classes on known signals:
C7 WWV offset (ppm) and corrected center ± uncertainty:
C8 sweeps tracked (frequency, rate, bandwidth):
A9 to A11 bits, radar, mesh decode, Flipper import:
B3 FM drop with the notch:
C9 FT8/WSPR decodes vs WSJT-X; own Meshtastic node:
C10 daily report overview, alerts:
C11 weather station frames:
D HackRF rates, overload, CLKIN, radar:
Crashes (attach reports):
Anything else:
```
