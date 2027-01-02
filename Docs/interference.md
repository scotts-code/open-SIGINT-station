# Finding local interference

Chargers, LED lights, monitors, network gear and USB devices all leak radio
noise. Much of it has a pattern: **evenly spaced lines**, called a comb. The
app finds combs, measures their spacing and suggests what makes them. A
guided **site noise survey** then shows which noise your receiver makes and
which arrives through the antenna.

Both are in **Analysis ▸ Interference**.

## Why a comb is one source

Anything that repeats at a steady rate makes energy at that rate and at its
multiples. A power supply that switches 259,000 times a second makes a line
every 259 kHz, often far into the HF bands. So the distance between lines is
the rate at which the source repeats, and forty lines are still one source.

## The comb finder

It runs whenever a receiver or recording is playing (turn it off with **Find
Combs**). Every five seconds it:

1. averages 64 long FFTs from the last four seconds, with bins of about
   30 Hz, so thin lines stand out that the display's shorter FFT hides;
2. picks lines that stand five standard deviations above the local median,
   leaving out the receiver's own spike at the center frequency;
3. lets every pair of lines vote for a spacing, and follows each candidate
   outwards line by line, refining the spacing as it goes;
4. keeps the candidate least likely to be chance. Half the true spacing
   predicts lines that aren't there, and twice the spacing leaves half of
   them unexplained, so the true one wins;
5. takes those lines out and looks again, for up to twelve sets of lines;
6. puts sets with the same spacing, or a small multiple of it, together as
   one comb. A source that mixes two rates makes several sets, shifted
   against each other. Sets with spacings such as 2:3 count too, when the
   lines of both fall on one finer grid. The app says how many there are. Equal spacing makes
   one source probable, not certain.

A comb needs at least five lines and a chance probability below 1 in 10,000
after counting every spacing tried. The chance is worked out from how crowded
the lines are near the comb, because weak lines crowd together in the quiet
gaps between strong signals. Near the noise only a comb's stronger
lines show, so as few as 15 % of the predicted lines will do if the chance
test is passed.

Below 32 MHz it also follows sources that wander. An LED light's supply can
change its rate by 0.05 % within a tenth of a second, which moves its lines
near 7 MHz by more than 3 kHz, and averaged over four seconds they blur into
the noise. All its lines move by the same share of their frequency, so the
app finds that share for each of 64 short moments (about 10 ms), takes it out
and averages again. It searches both averages. If several sources wander, it
follows the strongest. The site noise survey doesn't do this yet.

From one pass to the next, a set of lines that lies on the grid of a comb
already listed (every sixth line of an 8 kHz comb, say) counts as that comb.
A comb that is only just sure enough is listed when two passes in a row find
it, and one not found for a minute is dropped, unless you set a reference.

### What you see

- Colored ticks along the foot of the spectrum mark a comb's lines. Short
  ticks are its further sets of lines, drawn once there is room. When even
  the main ticks would touch, only the bar is drawn. Each comb keeps its row
  and color. **Click its name** for the likely cause, to zoom to
  it, to set a reference or to open the Interference window. At most four
  rows are drawn, in the lower half of the spectrum; "2 more…" opens the
  window, which lists them all.
- The carrier lists show every comb as **one item**. A carrier is put into a
  comb only if it is narrow and most of its power is on the comb's line, so
  a voice signal with a line running through it stays listed by itself.
- The Interference window lists each comb. Click one to expand it: its likely
  causes and its level over the last ten minutes.
- Combs are not updated while a menu is open, because rows that come and go
  would close its submenus.
- An overloaded receiver can create lines of its own, so the window warns
  when it is. Lower the gain first.

Grouping changes only these lists. The carrier log, alerts and automatic
saving still see every carrier.

### Suggested causes

The spacing is a hint, not proof, so causes are only ever "Likely" or
"Possible". Switching the suspect off is the proof.

| Spacing | Suggestion | Why |
|---|---|---|
| 8.000 kHz | High-speed USB (possible) | its timing tick comes every 125 µs |
| 1.000 kHz | Full-speed USB (possible) | its timing tick comes every 1 ms |
| 61.07 kHz | 100 Mb/s Ethernet (likely) | its idle pattern is 2,047 bits long at 125 Mb/s |
| 15.734, 31.469, 33.75, 45, 67.5, 135 kHz | Monitor or video cable (possible) | common video line rates |
| 30 to 500 kHz, exact multiples | Switching power supply (likely) | the range chargers, LED lights and adapters use |
| 9 or 10 kHz in the medium-wave band | AM broadcast stations (likely) | these are the station channels, not noise |

The window also says whether the lines are **exact multiples** of the
spacing. If they are, one oscillator makes them directly. If they are evenly
spaced but shifted, something at that rate is modulating another clock.

### Tracking the source down

1. Open the Interference window and press **Set Reference**.
2. Switch off or unplug one thing at a time, and wait about 15 seconds.
3. Watch the change next to the comb. A clear drop, or "Gone", is your answer.

The level is averaged over the comb's lines, so it still reads when single
lines are too weak to see. "Gone" needs two passes in a row without them.

### Is the comb really there?

**Check Signal** in a comb's details moves the receiver a few kilohertz and
back, and follows up to seven of the comb's strongest lines. Most of them must
agree. The answer stays with the comb until you retune:

- It keeps its frequencies: it is on the air there, or comes in by the cable.
- It moves the opposite way, or several times as far: a false copy. Its source
  is on another frequency, which the app names when it can.
- It keeps its distance from the center: it is made after the tuning stage,
  by the receiver itself or by strong outside signals mixing in it. Unplug the
  antenna to tell which.

### Naming a source

Once you know what makes a comb, type a name for it, such as "LED light", in
its details and press **Name Source**. When a comb with the same spacing comes
back, on any day and at any tuning, the app says **Looks like "LED light"**.
Named sources stay under Noise Sources, where you can rename or remove them.

Only the spacing counts. Strength doesn't, because moving a power cord can
change it a lot, and neither do exact frequencies, because the lines of many
supplies wander. The spacing may be 0.2 % outside what was seen while it was
named. If a supply drifts further, name the comb again with the same name.
Other devices can share a spacing, so the app never says more than "looks
like". The names are kept on this Mac, in `noise-sources.json`.

## The site noise survey

1. Tune where you want to measure and turn the receiver's AGC off (the
   window offers to). Leave tuning and gain alone until both steps are done.
2. Press **1. Measure with Antenna** and wait eight seconds.
3. Unplug the antenna at the receiver, or put a 50 Ω terminator on the
   input, and press **2. Measure Unplugged**.

**Redo with Antenna** and **Redo Unplugged** repeat one half and keep the
other. Both halves must be measured at the same tuning, input, gain and
notch settings, which are shown beside each. If you change one of them and
redo a half, the other half is marked out of date and the report goes away
until you redo that half too. **Restart Survey** clears both.

The report has three groups:

- **Local interference:** combs that went when the antenna did.
- **Arrives by the antenna:** single lines and wide signals that went too.
  Unplugging can't tell a station from a noisy appliance, so the app doesn't
  claim to. Listen, or move the antenna and see what changes.
- **The receiver's own:** what stayed. The app remembers these lines, labels
  them in the carrier lists and leaves them out of the comb search.

It also compares the background level. If the antenna raises it by 6 dB or
more, outside noise is the limit and more gain won't help. If it rises by
less than 1 dB, the receiver's own noise is the limit and more gain may.

The receiver's own lines usually move when it is retuned, so they are
recognized only at the tuning where they were learned. A line found at the
same frequency from two tunings is recognized everywhere.

## Limits

- Lines closer than about 370 Hz (12 bins) can't be told apart, so mains hum
  at 100 or 120 Hz is not found here. The inspector's Modulation spectrum shows it.
- Interference that enters through the receiver's USB or power cable stays
  when the antenna is unplugged, and is listed as the receiver's own.
- A source that comes and goes may be missing from one half of the survey.
  Repeat it if the result surprises you.
- The thresholds were set on simulated signals, modeled on two real
  screenshots. They still need checking on the air.

## Code

`CombFinder`, `CombCauses` and `SiteNoiseReport` are in SIGINTMeasure (pure
Swift), `SpectrumAverager` in SIGINTDetect, and `InterferenceController` in
SIGINTUI. Signal identification should read line spacing from
`SpectralComb` too, so that there is one measurement.

## Is it a real signal?

When you retune, a real signal stays at its frequency. Some lines don't, and
that gives them away as made by the receiver:

| When the center moves up 10 kHz, the line | What it is |
| --- | --- |
| stays at its frequency | A station, or interference from outside |
| moves up 20 kHz, the wrong way across the display | A mirror image of a signal on the other side of the center |
| moves up 10 kHz, staying put on the display | Made in the receiver after tuning, by itself or from strong outside signals mixing in it |
| moves by some other whole multiple | A false copy, picked up by a multiple of the tuning oscillator |

**Check Signal** does this for you. Right-click the line and choose Check
Signal Here, or use a marker's ⋯ menu. The receiver moves 4 to 11 kHz, the
line is found again, and the receiver goes back, which takes about two seconds.
Listening and decoding are interrupted meanwhile. The answer is at the foot of
the marker list with the frequencies measured.

What it can't tell:

- **Interference from outside** moves just like a station. Use the comb finder
  and the site noise survey for that.
- **A receiver's own line can keep its frequency too**, for example one at a
  multiple of its clock. Unplug the antenna: a real signal goes away.
- **Wide, drifting or on-and-off signals.** It says "Can't tell" and why.

### Patterns of the receiver's own clock

The SDRplay RSPduo runs from a 24 MHz clock. Multiples of its tuning
oscillator can pick up multiples of that clock. One such line was seen on a
real RSPduo: at 222.792 MHz it showed at 222.333 MHz, because 7 × 222.792 MHz
is 0.459 MHz short of 65 × 24 MHz. (That the clock is behind it is worked out
from three such readings; SDRplay doesn't document it.)

When a check finds this, **Label This Line Automatically** repeats it with a
larger move. If the line is where it should be, the rule is saved for that kind of receiver. From
then on, a line that shows up where the rule puts one is labeled **Made by the
receiver**, with no check needed, and carriers there read "receiver's own".

- Only rules you confirmed are used, and only between the frequencies where the
  tuning works the same way (60 to 108, 108 to 330, 330 to 960, and 960 to
  2,000 MHz on the RSPduo).
- A line is labeled, never hidden: a station can be at the same frequency.
  Check Signal tells the two apart.
- The Interference window lists the rules under Noise Sources. Remove stops the
  labels.

### Birdie hunt

A birdie is a line the receiver makes by itself. With no antenna connected,
every line is one, also those that keep their frequency like a real station,
which Check Signal can't tell apart. **Analysis > Interference > Birdie Hunt…**
looks for them:

1. Unplug the antenna at the receiver, or put a 50 Ω terminator on the input.
2. Choose a range and press Start Hunt. The receiver steps across it, then
   goes back to where it was. 20 MHz takes about a minute.
3. Look at what it found, and press Save Birdies to keep it.

On the RSPduo it also tunes to the places where a line made from the 24 MHz
clock would show: such a line crosses the display so fast that plain steps
would miss it. Each pattern is confirmed with a larger move before it counts.

Nothing is saved until you say so. Don't save if you heard stations during the
hunt: the antenna was still connected, or a strong signal got in without it.
Saved lines are labeled "Made by the receiver" and listed under Noise Sources,
where Remove and Forget take them away again.
