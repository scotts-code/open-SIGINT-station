# Module 4: Detecting signals

Part B, Measuring externals. Previous: Module 3, Know your receiver
(planned). Next: [Module 5, Frequency, bandwidth and level](05-frequency-bandwidth-level.md).

## Objectives

After this module you can:

1. Estimate the noise floor in one spectrum bin from the total noise power
   and the bin width, and say why a signal weaker than the total noise can
   still stand well clear of the floor.
2. Explain a detection threshold in terms of the probability of false alarm
   (Pfa), and work out how many false alarms a threshold allows per second.
3. Tell a persistent carrier, a transient, a sweep and a pulsed signal apart
   by their shape on the waterfall.
4. Predict which signals a detector will miss when the noise rises, then
   check the prediction.

## Time and materials

About 90 minutes. Scenes: `basic` and `comms` (see
[Before you start](README.md#before-you-start)). For exercise C you also make
two noisier copies of `basic`.

## Ideas

### Noise per bin, not noise in total

A synthetic scene states its noise as a total power across the whole
capture. `basic` has −60 dBFS of noise spread over 1 MHz (1 MS/s). A
spectrum splits that bandwidth into bins. With 1 kHz bins there are 1,000 of
them, so each holds about one thousandth of the noise:

```
noise per bin ≈ total noise − 10·log10(capture width / bin width)
              = −60 dBFS − 10·log10(1,000,000 / 1,000) = −90 dBFS
```

A Hann window, which the app uses, widens each bin's noise bandwidth to 1.5
bins, which raises that figure by 1.8 dB. A narrow signal puts nearly all its
power into one or two bins. So the `basic` tone at −20 dBFS stands about
70 dB above the floor in a 1 kHz bin, even though the floor sits only
40 dB below it in total power. Narrower bins lower the floor further, so
they show weaker narrow signals, but they need longer frames, which blur
fast changes. That trade between frequency and time resolution runs
through the whole method.

Read: PySDR, "Frequency Domain" and "Noise and dB"; HackRF lesson 3, "What is
a Decibel?".

### A threshold is a false-alarm rate you choose

The detector in the inspector's **Measure** button estimates the noise in
each bin from the recording itself (the median over time, then over nearby
bins). Then it marks every cell that rises above a multiple of that noise
power. For noise alone, the power in one cell follows an exponential
distribution. The chance that noise alone crosses a threshold T times its
mean is:

```
Pfa = exp(−T)      so      T = −ln(Pfa)
```

The app uses Pfa = 10⁻⁶, so T = 13.8, or 11.4 dB above the mean noise. That
sounds strict. But a spectrogram with 1,000 bins and about 1,000 frames a
second has about a million cells a second, so even at 10⁻⁶ about one noise
cell a second crosses the line. The detector therefore joins marked cells
into connected shapes and drops isolated ones. Choosing a threshold means
choosing how many false alarms you can afford against how weak a signal you
need to catch. The full pipeline is in
[measuring signal externals](../phase2-measurement.md), step 2.

Read: Richards, *Fundamentals of Radar Signal Processing*, chapter 6 (CFAR
detection); ITU *Handbook on Spectrum Monitoring* (2026), section 5.10.

### Shapes on the waterfall

The detector sorts what it finds by shape before it measures anything:

| Shape | On the waterfall | Rule in the app |
|---|---|---|
| Persistent carrier | A vertical line through the whole view | Above threshold in at least 80% of frames |
| Transient | A line that starts and stops | Above threshold, but in fewer frames |
| Sweep | A slanted line | Straight ridge pieces spanning 5 bins or more, R² ≥ 0.9 |
| Impulsive | A short horizontal flash across much of the band | Short and wider than half the band |
| Pulsed | A smear or dotted column, because each pulse is short | Narrow candidate whose time view shows repeated pulses |

The shape is a fact about how the energy behaves, not a name. A slanted line
might be an over-the-horizon radar, an ionosonde or a test sweep. Naming it
waits for Module 10.

## Exercises

Hide the recording annotations before you start (Analysis > Detection >
Show Recording Annotations on Waterfall).

### A. Predict, then look (basic)

`basic` holds three signals in −60 dBFS of noise, centered on 10 MHz:

| Signal | Offset from center | Level |
|---|---|---|
| Tone | +100 kHz | −20 dBFS |
| Linear sweep, −400 to +400 kHz, twice a second | moving | −30 dBFS |
| Pulsed carrier, 100 µs pulses every 2 ms | −250 kHz | −25 dBFS during each pulse |

1. Before opening it, write down how each one should look on the waterfall,
   using the shapes table.
2. Open `lessons/basic.sigmf-meta` and play it. Compare what you see with
   your predictions.
3. ⇧-drag a box over the whole band for about one second, choose
   **Inspect**, then **Measure**. Write down every signal in the
   Measurements table and the shape the app gave it.

### B. Persistent or transient (comms)

`comms` has a steady CW carrier at 7.020 MHz and a keyed carrier at
7.060 MHz that is on only from 0.2 s to 0.7 s of the 1 s recording.

1. Open `lessons/comms.sigmf-meta`. Which carrier would pass the 80% rule?
2. Open Analysis > Detection settings. Turn on **Detect Events
   Automatically** and **New Carriers**. Set **Lasting at least** to
   0.3 s and play the recording. Write down which carriers get an event mark.
3. Set **Lasting at least** to 0.6 s and play it again. What changed, and
   why?
4. The **Above background** slider moves the live threshold in dB. Write one
   sentence on what you gain and lose by moving it down to 3 dB.

### C. When the noise rises (basic, louder noise)

1. Make two noisier copies of the same scene:

   ```
   Tools/sigint-synth --preset basic --noise-dbfs -20 --out lessons/basic-n20
   Tools/sigint-synth --preset basic --noise-dbfs -10 --out lessons/basic-n10
   ```

2. For each copy, use the per-bin formula to predict how far each signal
   stands above the floor in a 1 kHz bin. Use these rough per-bin levels:
   the tone about −20 dBFS. The sweep is about −33 dBFS, because it moves
   about 1.6 kHz in each 1 ms frame. The pulsed carrier is about −45 dBFS,
   because each pulse fills a tenth of a frame and spreads over about
   10 kHz (1 / pulse width). Which signals should still clear the 11.4 dB
   threshold?
3. Repeat exercise A's step 3 on both copies, and compare with your
   predictions.
4. Turn the annotations back on and check what you missed.

## Check yourself

<details>
<summary>Answers (open after you finish)</summary>

**A.** Tone: a persistent vertical line at 10.1 MHz, shaped continuous.
Sweep: slanted lines crossing the band twice a second, shaped swept. Pulsed
carrier: a faint column at 9.75 MHz. Each 100 µs pulse is shorter than a
spectrogram frame, so it looks smeared rather than dotted. It is shaped
pulsed because its time view shows pulses repeating every 2 ms. With the
ideal synthetic receiver, the app's own scoring test finds all three. See
the table in [measuring signal externals](../phase2-measurement.md#how-well-it-does).

**B.** 1: only the 7.020 MHz carrier is above threshold in 80% of the frames.
The keyed carrier is on for 0.5 of 1 s, so 50%. 2: at 0.3 s both are
marked, because the keyed carrier lasts 0.5 s. 3: at 0.6 s only the steady
carrier is marked, because the keyed one never lasts that long. 4: a 3 dB
threshold catches weaker carriers but marks noise and fading as new
carriers, so you get more false alarms.

**C.** Per-bin floor: −20 dBFS total gives about −50 dBFS per bin, and
−10 dBFS total gives about −40 dBFS.

| Signal | Per-bin level | Margin at −20 dBFS noise | Margin at −10 dBFS noise |
|---|---|---|---|
| Tone | about −20 dBFS | about 30 dB: found | about 20 dB: found |
| Sweep | about −33 dBFS | about 17 dB: found | about 7 dB: below 11.4 dB, broken up or missed |
| Pulsed carrier | about −45 dBFS | about 5 dB: likely missed | below the floor: missed |

The tone survives even at −10 dBFS of noise, where it is 10 dB *below* the
total noise. This is the processing gain of a narrow bin. The pulsed carrier
is lost first, because a short pulse spreads its energy over many bins and
over only part of each frame. These levels are rough (±3 dB), so the
real test is what you observed. If your result differs, explain it from the
same reasoning.

</details>

## On air

Tune to a quiet stretch of an HF band with a carrier you can identify, such
as a time-signal station or a broadcast carrier. Then:

1. Raise **Lasting at least** until only steady carriers get event marks.
2. Watch for transients (keyed CW, data bursts) and sweeps (ionosondes).
3. Note the time and frequency of each kind you see. Module 9 adds the
   context to explain them.

Keep any recording on your own computer. Real recordings never go into the
repository (see [CONTRIBUTING.md](../../CONTRIBUTING.md)).

## Workflow steps

These are the exercises written as steps, for the future Workflow panel.

1. Open `basic`. Hide recording annotations. *Record:* predicted shapes.
2. ⇧-drag a box over the whole band for 1 s, then Inspect and Measure.
   *Record:* signals found and their shapes. *Check:* three signals:
   continuous, swept and pulsed.
3. Open `comms`. Detection settings: New Carriers on, Lasting at least
   0.3 s. *Record:* carriers marked. *Check:* both.
4. Lasting at least 0.6 s. *Record:* carriers marked. *Check:* only 7.020 MHz.
5. Render `basic` at −20 and −10 dBFS noise. *Record:* predicted margins,
   then signals found. *Check:* the tone is found in both; the pulsed carrier
   is missed at −10 dBFS.
6. *Decision:* if your predictions missed by more than 6 dB, reread "Noise
   per bin" before Module 5.
