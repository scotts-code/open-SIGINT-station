# The self-test

**Receiver > Self-Test…** opens a window that checks the open receiver and
the app. Under **Checks** choose what to run:

- *By itself*: the checks below, about three minutes, hands off.
- *Guided, with you at the radio*: five steps you take part in.
- *Both*: the guided steps come last, so you can start the test and come back
  for them.

The button beside **Copy Report** starts it and names your choice, such as
**Run by Itself**.

To run less than that:

- Untick a check to leave it out. The button then says how many will run, such
  as **Run 3 Checks**, and **Tick All** brings them all back.
- Press **Run** or **Run Again** beside a check to run only that one. The other
  results stay in the list, marked *earlier run*.
- The report covers the last run only. It says which checks were left out.

Leave the Mac alone while the checks run by themselves. Each check ends as *Passed*, *Failed*, *Needs a look* or *Not
tested*, with what was measured under **Measurements**. **Copy Report** puts the results on
the clipboard as text.

Before you start:

- Connect an antenna if you can. The gain and notch checks need a strong
  station, and the frequency check needs a standard-frequency station.
- Live decoders, FreeDV, D-STAR, HD Radio, the chirp finder and sending the channel to
  another program can stay on. They pause while the test runs and go on when
  it ends.
- If the Run button is gray, the orange line beside it says why.
- Keep the main window in view, with Listen Zoom open, and leave the mouse
  still. The display check looks for a picture that moves by itself.

## What it checks by itself

| Check | What it does | Passes when |
|-------|--------------|-------------|
| Streaming | Streams a few seconds at each sample rate | The rate is within 2% and no samples are lost |
| Both tuners | Runs two tuners on different frequencies | The same, on both |
| Antenna inputs | Opens each input in turn | Each gives samples that are not silent |
| Gain control | Finds a strong station and turns the gain down 10 and 20 dB | The station weakens by as much, within 3 dB. It must stand at least 12 dB above the noise |
| Notch filters | Finds the strongest signal in each notch's band and switches the notch on | It drops by at least 60% of the datasheet's figure, or into the noise. It must stand at least 15 dB above the noise |
| Tuning while listening | Jumps between bands, steps one bandwidth at a time, then tunes to far-off frequencies, with Listen on | The waterfall and the sound follow every time |
| Stop and start | Stops and starts the receiver ten times, half of them by closing it | Samples come back every time |
| Recording | Records two seconds and reads the file back | The file matches what was received |
| Frequency accuracy | Measures the carrier of WWV or WWVH | It is within the receiver's rated accuracy, plus 1 Hz for the ionosphere |
| Display | Counts what the waterfall and Listen Zoom draw | Both keep moving, and the app never stands still for more than a quarter of a second |
| 30-minute run | Streams with your own settings (not ticked at first, since it takes so long) | No samples are lost |

When the frequency is outside that limit, the check measures the same station
again with the receiver tuned to two other centers, then looks for a second
station if it needs one:

- An error of the receiver's clock is the same at every tuning. Readings of
  one station count as different from 3 Hz apart at 15 MHz, and from 1.7 Hz
  at 5 MHz. The check then goes by the readings that agree and says how much
  the other changed. Up to 20 Hz of that still passes. The cause can be the
  tuner, which may land a little off at some center frequencies, or a second
  signal beside the station. No frequency correction can remove either.
- The check looks for a second signal within 30 Hz of the station and at most
  20 dB weaker than the strongest, which a crystal in some nearby device can
  make. With one there and a reading outside the limit, the result is *Needs
  a look*: the stronger signal may not be the station. Closer together than
  about 2 Hz, two signals look like one.
- The report lists the reading at every tuning and the antenna input it used.
- When no two readings agree, the result is *Needs a look* and says nothing
  about the clock.
- A small error that both stations show is *Needs a look*. Its clock may be a
  little off, but one run can't prove it: a signal close to the station looks
  the same. The check compares the reading with your last ten runs. When one
  of them read more than 0.3 ppm differently (a quarter of the rating, for a
  receiver with a plain crystal), it says so, because a good clock hardly
  changes that much. Run the check again at other times. If it always reads
  the same, **Calibration > Frequency Reference…** measures and corrects it.
- An error of more than 3 ppm (or twice the receiver's rating, if that is
  more) on both stations is *Failed*.
- With only one station, or two that disagree, the result is *Needs a look*,
  since what was measured may not be the station.

The display check goes by what there was to draw. Lines that arrive together
share one picture, and the screen sets how many pictures there can be. Fewer
than 40% of the possible updates is *Failed*. When the lines come in fewer
than half as many groups as there are lines, or the screen asks for fewer than
half as many pictures, the result is *Needs a look*: the drawing kept up, but
the waterfall can look jerky.

The check also says where missing waterfall updates went. *Lines
received* is what the receiver side made. *Turns missed* counts the times the
screen asked for a picture and got none, because earlier pictures were not
finished or there was nothing to draw into. *Samples came in … groups* tells
an even flow from one that comes in bunches. The waterfall then shows the
lines one by one, up to 0.15 s later, so *lines were shown in … groups* should
be close to the lines received. Listen Zoom shows its lines the same way: its
waterfall updates should be close to the lines a second given beside them. The
report also says how long a picture took from being handed to the graphics chip
until it was finished, and how much of that was drawing.

*Not tested* is not a fault. It means the check could not say either way: no
station was strong enough, the station faded, or the receiver does not have
the part.

Some limits to know about:

- A measurement during which samples go missing is made again, up to five
  times, and the check's measurements say how often. If samples go missing
  every time, the check fails and says so.
- A frequency standard running near the receiver leaks a carrier at 10 MHz
  that looks the same as WWV.
- A notch can only be seen to be as deep as the station is strong. When the
  noise hides the rest, the measurement says so.
- The gain check can't tell a receiver fault from an overload the receiver
  does not report.
- By itself the test only checks that sound is made. Whether it sounds right is
  a guided step.

## The guided steps

These take about five minutes. The window says what to do, and the Dock icon
bounces when the app is not in front. **Skip This Step** leaves one out.

| Step | You | Passes when |
|------|-----|-------------|
| Sound | Listen to a station and say *Clear*, *Clicks or Gaps* or *Nothing Heard* | You heard it clearly, and the app counted at most one break in the sound |
| Waterfall by eye | Watch the main waterfall and say *Smooth*, *Jerky* or *Not Moving* | It looked smooth, and the app drew it fast enough |
| Antenna unplugged | Unplug the antenna the window names, then plug it back in | A station falls by 10 dB, or into the noise, and comes back |
| USB unplugged | Pull the receiver's USB cable, then plug it back in | The app says that the receiver is gone within 6 seconds, and samples come again |
| Sleep and wake | Put the Mac to sleep for a minute, then wake it | The receiver was let go before the sleep and comes back by itself with its settings |

- The sound step plays through the speakers, at your Listen volume.
- When the receiver is found again after the USB step, the test opens it. In
  normal use you press Restart or choose it from the Source pop-up menu.
- The antenna step uses the input that hears a station best. *Needs a look*
  means that the station hardly fell: the antenna may be on another input, or
  the station is strong enough to get in without one. If the signal has not
  changed yet when you press the button, the step goes on measuring for 4
  seconds.
- If the app quits during the USB or sleep step, the Self-Test window shows
  the results up to there after the next launch, so Copy Report still works.
- To see which lines the receiver makes itself, use Analysis > Interference >
  Site Noise Survey…

## What it leaves alone

- The bias-T, antenna power and the HackRF's RF amplifier stay off during the
  whole test, even if they were on before.
- Nothing plays through the speakers, but for the guided sound step.
- Your settings come back at the end, also when the test is stopped. They are
  saved to disk before it starts, so they survive a crash too.
- Detections, the carrier log, alerts and auto-saves pause while it runs. The
  recording it makes is deleted.
- It does not tune to the private bands in the app's blocklist.

Retuning by hand, Stop, a recording, a scan or a scheduled session ends the
test at once and goes on with your own settings.

## Reports

Each run is kept in `Session/Self-Tests` in the app's Application Support
folder. Each number in a new report is compared with the last run that
measured it, so a run with checks left out does not get in the way. A noise level that moved by
10 dB or a receiver that takes much longer to start is mentioned, but does
not fail the test. Reports hold the receiver's model, never a serial number,
the station that was used or where you are.

## In the package tests

`SelfTestTests` runs every check on the simulated receiver, so the test itself
is tested on every pull request. The simulated receiver follows its gain
setting and notch switches for this, and has a carrier in the medium-wave and
FM bands. Faulty stand-ins (a gain control that does nothing, a receiver that
does not open again) make sure that the checks can fail.

`SelfTestGuidedTests` answers the guided steps on a simulated receiver whose
antenna and USB cable can be pulled.

The rules are in `SelfTest.swift`, the checks in `SelfTestController.swift` and
the guided steps in `SelfTestGuided.swift` (`SIGINTUI`).
