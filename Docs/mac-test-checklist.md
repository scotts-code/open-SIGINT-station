# Mac test checklist

Everything merged so far has passed its tests on Linux and compiled on the Mac
CI runner, but most of the app has never been seen running on a screen, and
nothing has been tried on the RSPduo since PR 13. This list covers every
merged feature that still needs a try on the MacBook, plus the open hardware
test gates from the v1 build plan.

The list starts with the quickest checks that need no antenna, then the
RSPduo checks on the bench, then everything that needs the antennas, then an
overnight run. Each step says where to click, what you should see, and what
to report. Tick the boxes as you go and send back the **Report** lines (a
copy of this file with notes is fine).

Covers main up to PR 33 (commit `5328a9b`). Steps for open PRs 41 and 43 are
at the end, ready for when they merge.

**Before you start**

- Pull main and build the `OpenSIGINTStation` scheme in Xcode (Product >
  Run). If the SDRplay API is already installed, do Product > Clean Build
  Folder first so the driver is built against it.
- Keep the event log open in a corner (Analysis > Show Event Log…, ⌥⌘L).
  Its first line names the build, and most of the steps below write to it.
  **Copy All** in that window is the easiest way to send a log back.
- If anything crashes, the crash report from the macOS dialog (or
  Console.app > Crash Reports) is the most useful thing to send.

---

## Part A: no receiver needed (about 20 minutes)

These run on the simulated receiver or a synthetic recording. They test the
whole interface before any hardware is involved.

### A1. Launch, build version and menus (PR 15)

- [ ] Open **open-SIGINT-station > About open-SIGINT-station**.
  Expect "build N · commit" with a short commit hash that matches
  `git rev-parse --short HEAD`.
- [ ] Check the menu bar reads File, Edit, View, Receiver, Audio, Analysis,
  Calibration, Monitor, Window, Help. Analysis should contain the
  Detection, Propagation and Scan submenus.
- [ ] **Help > Mouse and Keyboard Controls** opens the controls page.

**Report:** the About text; any menu missing, misnamed or doing nothing.

### A2. Simulated receiver, waterfall and pointer controls (PRs 10, 13, 15)

- [ ] In the sidebar's Source pull-down, choose the simulated receiver. A
  waterfall should start at once with a carrier at 10 MHz.
- [ ] Hold each modifier over the display: ⇧ (analyze), ⌥ (measure), ⌘
  (view). Each should give a colored outline, a badge, and a status-bar
  line saying what the mouse does.
- [ ] Plain drag slides the tuner; ⇧-drag on the waterfall draws a box;
  ⌥-click twice places markers A and B and shows Δf and Δt; ⌘-scroll and
  pinch zoom at the pointer; ⌘0 or Esc returns to full span; ⌘[ zooms back.
- [ ] Right-click the spectrum: Listen Here, Tune Here, Zoom In Here, Full
  Span, markers and Copy Frequency should all work.
- [ ] Drag the divider between spectrum and waterfall; double-click it to
  reset. Resize the window: the waterfall should redraw after you stop, with
  no lag while dragging.
- [ ] Turn on the Metal Performance HUD (Product > Scheme > Edit Scheme > Run
  > Diagnostics), set FFT 65536 and 60 lines per second.

**Report:** the frame rate with those settings (the gate needs 30 fps or
more); any control that doesn't do what Docs/controls.md says.

### A3. Sidebar folding and session restore (PRs 11, 15)

- [ ] Fold a few sidebar sections with their arrows. Each folded header
  should keep its key values (for example the analysis band limits).
- [ ] View > Fold All Sidebar Sections, then Open All.
- [ ] Change the frequency, FFT size and color map, fold two sections, and
  quit (⌘Q). Relaunch: the same receiver should reopen with the same
  settings and folds. Audio should start off.
- [ ] Press Stop (⌘.), quit and relaunch: this time the receiver should
  **not** reopen.

**Report:** anything that didn't come back after the relaunch.

### A4. Play a recording (Phase 0 gate)

- [ ] In Terminal:
  `Tools/sigint-synth --preset oth --out ~/Desktop/synthetic_oth`
- [ ] File > Open Recording… (⌘O) and pick `synthetic_oth.sigmf-meta`.
  Expect the HF sweeps to play as a live waterfall. Space pauses and plays.

**Report:** whether it played smoothly, and whether the sweeps look like
straight slanted lines.

### A5. Inspector, measurements and Track Sweep on a recording (PRs 12, 14)

With the `oth` recording playing:

- [ ] ⇧-drag a box around one sweep, then **Inspect** in the tool bar under
  the box. An inspector window should open on that region.
- [ ] Press **Measure**. Expect measured values with ± uncertainties, or a
  reason for each value that couldn't be measured.
- [ ] ⇧-drag a box over a sweep again and choose **Track Sweep**. Expect a
  sweep rate near 43 or 86 sweeps per second (the scene's two OTH sweeps).
- [ ] In an inspector, open the **Background** tab and press **Compute**.
  Expect the percentile spectrum, occupancy, floor over time and the
  APD/CCDF plot.

**Report:** the measured sweep rates and bandwidths; screenshots of anything
blank or obviously wrong.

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

### B2. RSPduo in the app: stop, stall and sleep (PRs 11, 13)

- [ ] Choose the RSPduo in the Source pull-down. Hi-Z input, 10 MHz, 2 MS/s,
  gain reduction 40 dB.
- [ ] Press Stop and start again a few times. PR 11 fixed a crash on Stop;
  it should not come back.
- [ ] Unplug the RSPduo's USB while streaming. Within about 3 s the status bar
  should say the receiver stalled and try to restart it (3, 6 and 12 s
  apart), then offer a **Restart** button. Plug it back in and press Restart.
- [ ] Close the lid for a minute (or Apple menu > Sleep), then wake. The
  receiver should be released before sleep and come back on its own, with
  the steps in the event log. Watch Activity Monitor for the SDRplay service
  using lots of CPU afterwards.
- [ ] Leave it streaming for 30 minutes. The first live run stalled after
  about 13 minutes.

**Report:** whether it recovered from the unplug and from sleep without a
relaunch; the dropped-samples count after 30 minutes; the event log.

### B3. Filter stopbands (PR 21)

- [ ] Tune to 100 MHz on Tuner 1 50 ohm. In Calibration > Signal Chain…, add
  the FM broadcast band-stop template to the chain on that input, then turn
  on Calibration > Show Filter Stopbands.
- [ ] Expect an outline over the spectrum across 88 to 108 MHz. The waterfall
  colors should not change. Bypass the stage and the outline should go.

The RSPduo's own notches get switches in PR 41; that check is under
"Waiting on open PRs" below.

**Report:** a screenshot of the outline.

---

## Part C: with the antennas

Random wire on the Hi-Z input, whip on tuner 2. Best done in daylight, when
WWV at 10 MHz and the 20 m band are strong.

### C1. Live waterfall and a replayed recording (Phase 1 gate)

- [ ] RSPduo, Hi-Z, 10 MHz, 2 MS/s, gain reduction 40 dB. WWV's carrier
  should sit at the center.
- [ ] Make an antenna profile for the random wire (New Antenna Profile…) and
  assign it to the Hi-Z input.
- [ ] File > Save Last 30 s of IQ, stop the receiver, and open the new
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

**Report:** how the audio sounds in each mode; clicks, dropouts or lag.

### C3. Band navigation, timers and the event log (PR 13)

- [ ] Receiver > Band: pick a few amateur and broadcast bands. Save one of
  your own with Save Current as Band….
- [ ] Step through a band with ⌘← and ⌘→; slide the tuner by scrolling
  sideways.
- [ ] Check the Stream and Since change timers reset when they should.

**Report:** any band preset in the wrong place.

### C4. Carrier inventory and memory (PRs 17, 18)

On 40 m or 20 m in the daytime, or a busy part of the HF broadcast bands:

- [ ] Switch the sidebar list to **Carriers On Now**. Carriers should be
  listed within a second or two, each with a modulation class after about
  a second of signal.
- [ ] Check that WWV reads as Carrier or AM, and that an FT8 or RTTY signal
  reads as FSK with a sensible shift and symbol rate (FT8: 8 tones, 6.25 Hz
  spacing, 6.25 baud).
- [ ] Open the Events window (⌥⌘L) and look at all three tabs: carriers,
  events, and the carrier log chart.
- [ ] Rename a user on a steady carrier (⋯ in the sidebar), quit, relaunch
  and come back to the same frequency. The carrier should come back as
  **Returning** with the name kept.
- [ ] Use Save Data (IQ and Picture) on one carrier. A SigMF file and a PNG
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
with a screenshot. This is the Phase 2 gate; automatic sweep detection
doesn't exist yet, so these are tracked by hand.

### C9. Captures for the decoders (Phase 4 gate, part 1)

The FT8, WSPR and Meshtastic decoders aren't in the app on main yet. Once
PR 43 merges, decode these recordings with Decode > Decode Recording (see
"Waiting on open PRs" below); until then they are the test material. Keep these recordings
off GitHub: real recordings can show where you are.

- [ ] FT8: tune 14.074 MHz (USB dial), 2 MS/s is fine. Run WSJT-X on another
  radio or a second SDR if you can, and save 2 minutes of IQ (Record IQ,
  ⇧⌘R) while noting the decodes WSJT-X shows.
- [ ] WSPR: tune 14.0956 MHz and record at least 4 minutes starting on an
  even minute.
- [ ] Meshtastic (Phase 3): with your own node on LongFast, put tuner 2 on
  906.875 MHz and record a minute while the node sends a few messages.

**Report:** where the recordings are saved and their lengths, plus the
WSJT-X decode list (calls can be shortened). Don't upload the recordings
anywhere; we'll decide how to use them.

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

---

## Not testable on the Mac yet

| Item | Why |
|------|-----|
| FT8, WSPR and Meshtastic decode, Flipper import | Waiting on PR 43 (steps below) |
| Identification in the app | In the package only |
| HackRF One, tinySA Ultra+, LBE-1421 | Profiles only, no drivers. Before connecting the LBE-1421 to a HackRF, check on a scope that its output never goes below 0 V |
| Ham radio I/Q profiles | Profiles only, no drivers |
| v1 exit criteria (OTH labelled, ionosondes logged automatically, one signal log) | Waits for automatic sweep detection and identification in the app |

## Waiting on open PRs

These steps are ready to run once their PRs merge. They will move into the
parts above at that point.

### PR 41: RSPduo notch switches

Sidebar > Receiver shows a toggle per filter under the gain controls, only
for the inputs it works on. The same toggles are in Calibration > Signal
Chain > Receiver filters.

- [ ] Tuner 1 50 ohm, about 98 MHz. Expect "MW and FM broadcast notch" and
  "DAB notch". Turn on the MW and FM notch: FM stations should drop 30 to
  50 dB, a dashed stopband outline should appear on the spectrum (with Show
  Filter Stopbands on, it should cover 77 to 115 MHz), and the event log
  should say "MW and FM broadcast notch: on".
- [ ] Switch to the Hi-Z input: only "MW notch (Hi-Z)" should be offered.
- [ ] Record a few seconds of IQ with a notch on. The recording's
  `.sigmf-meta` should list the filter under `oss:signal_chain`.

This replaces the FM band-stop template in B3 as the stopband check.

**Report:** how far FM stations dropped; a screenshot of the outline.

### PR 43: Decode menu and Decoders window

Open the Decoders window from the Decode menu. (PR 43 gives it ⇧⌘D, which main already uses to toggle detection; one of them will get another key.)

- [ ] **Live FT8 (Phase 4 gate):** Hi-Z, 14.074 MHz, 2 MS/s. The window should
  list "FT8 14.074 MHz", and decodes should appear at the end of each 15 s
  slot with UTC times. Compare with WSJT-X if you can run it at the same time.
- [ ] **Live WSPR (Phase 4 gate):** tune 14.0956 MHz. Decodes should appear
  at the end of each even-minute slot.
- [ ] **Live Meshtastic (Phase 3 gate):** tuner 2 at 906.5 MHz, 2 MS/s, with
  your own node sending. With no channels added, packets show header only
  ("on a channel you have not added"). After **Add Default LongFast
  Channel**, node names and texts should show. At 2.048 MS/s the window
  should note that the rate must be a whole multiple of 250 kHz.
- [ ] **Decode Selection:** ⇧-drag a box over an FT8 signal and decode it.
- [ ] **Decode Recording:** decode the C9 captures, and a synthetic file from
  `Tools/sigint-synth --preset mesh --out ~/Desktop/synthetic_mesh`.
- [ ] **Import Flipper Marauder Scan (Phase 3 gate):** pick a Marauder pcap or
  serial log. The Wi-Fi tab should list access points; probing devices are
  only counted.
- [ ] **Privacy gate:** tune into a blocked band (for example 850 MHz on
  tuner 1). Nothing should decode, and the window should give the reason.
- [ ] **Export CSV** writes the decodes; **Clear** empties the list.

**Report:** decodes per slot next to WSJT-X's for the same minutes; whether
your own Meshtastic node appeared with its ID, preset and RSSI; how many
access points the Flipper import listed; anything that decoded in a
blocked band (it never should).

### Others

- **PR 29, Wi-Fi export for Wireshark:** File > Export Wi-Fi Capture for
  Wireshark from a Flipper Marauder capture; open the file in Wireshark.
- **PR 31, packet emitters, and PR 34, bits workspace model:** no app
  interface yet. The Bits window and the 433.92 MHz weather-station check
  (Phase 4 gate) come with the next bits PR.
- Radar workspace, HackRF driver and the 2 to 6 GHz radar scenes are being
  built now.

## Report template

Copy this into a reply:

```
Build (About):
A: notes per step, frame rate at FFT 65536 / 60 lines/s:
B: sigint-rx rates at 2/6/10 MS/s, gaps:
   unplug / sleep recovery:
   dropped samples after 30 min:
C1 replay vs live (frequency, floor):
C4 modulation classes on known signals:
C7 WWV offset (ppm) and corrected center ± uncertainty:
C8 sweeps tracked (frequency, rate, bandwidth):
C9 recordings made:
C10 daily report overview, alerts:
Crashes (attach reports):
Anything else:
```
