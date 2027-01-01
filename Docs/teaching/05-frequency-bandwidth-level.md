# Module 5: Frequency, bandwidth and level

Part B, Measuring externals. Previous: [Module 4, Detecting signals](04-detecting-signals.md).
Next: Module 6, Pulses: PW, PRI and PRF (planned).

## Objectives

After this module you can:

1. Measure a signal's center frequency, occupied bandwidth and level in the
   app, and write each one with its standard uncertainty.
2. Tell the −3 dB, −26 dB and 99% bandwidths apart, and say which one
   fits a given signal.
3. Predict the bandwidth of AM and FM signals from their modulation, and
   explain why the 99% bandwidth of FM differs from Carson's rule.
4. Work out how much the receiver's reference oscillator adds to a
   frequency uncertainty, and why it usually dominates on real hardware.

## Time and materials

About 2 hours. Scene: `comms` (see [Before you start](README.md#before-you-start)).
A calculator.

## Ideas

### Every number has an uncertainty

The app reports each measurement as a value, a standard uncertainty (one
sigma, "k = 1") and a unit. If a value cannot be measured, it gives the
reason instead. The uncertainty combines two kinds of term, as the
[GUM](https://www.bipm.org/doi/10.59161/JCGM100-2008E) describes:

- **Type A**, from the data: how much the value scatters across the blocks
  or pulses actually seen.
- **Type B**, from what you know about the equipment: the receiver
  profile's reference accuracy, resolution and bits.

Independent terms add in quadrature: u = √(u₁² + u₂² + …). Write the
result with the uncertainty to two significant figures and the value
rounded to the same decimal place. For example, write
`7 020 000.0 Hz ± 2.0 Hz (k = 1)`, not `7 020 000.0213 Hz ± 2.04 Hz`.

Read: GUM sections 4.2 and 4.3 (Type A and Type B), 7.2 (reporting).

### Frequency, and the reference oscillator

On the ideal synthetic receiver, the app measures a steady carrier to a few
hundredths of a hertz, because nothing limits it but noise. A real receiver
measures every frequency against its own reference oscillator, and that
oscillator is off by some parts per million (ppm). The RSPduo profile states
a 0.5 ppm TCXO. At 7.02 MHz that is a bound of ±3.5 Hz. If the error could
be anywhere in that range, the standard uncertainty is the bound divided by
√3, which gives 2.0 Hz. The same carrier on a receiver with a 50 ppm crystal
has a bound of ±351 Hz and a standard uncertainty of 203 Hz. The receiver,
not the signal, sets the limit. That is why the app takes the limits from
each receiver's profile, and why calibrating against WWV is worth doing.

### Three bandwidths

| Bandwidth | Definition | Good for | Misleading for |
|---|---|---|---|
| −3 dB | Width where the spectrum is within 3 dB of its peak | A single smooth hump, such as a filtered data signal | Line spectra (AM, FM tones), where it shrinks to one line |
| −26 dB (ITU-R SM.443 "x dB") | Width where the spectrum is within 26 dB of its peak | Comparing against emission masks and channel plans | Signals close to the noise floor, since −26 dB may be under it |
| 99% occupied (ITU-R SM.328) | Width that holds 99% of the power, 0.5% left out each side | Almost everything; it is the regulatory "occupied bandwidth" | Very weak signals, after the floor is subtracted |

The app reports all three, after subtracting the noise floor. Its notes
explain any that cannot be measured.

Read: [ITU-R SM.443](https://www.itu.int/rec/R-REC-SM.443); ITU *Handbook on
Spectrum Monitoring* (2026), sections 5.2 to 5.5.

### What AM and FM should look like

**AM** with a single tone puts a carrier at the center and one line on each
side, at plus and minus the tone frequency. With modulation index m, each
side line holds (m/2)² of the carrier power. The total is the carrier times
(1 + m²/2).

**FM** with a single tone at frequency fₘ and peak deviation Δf has
modulation index β = Δf / fₘ. Its spectrum is a carrier and lines at every
multiple of fₘ, with power set by Bessel functions Jₙ(β)². Carson's rule,
B ≈ 2(Δf + fₘ), is a quick estimate of the width that holds about 98% of
the power. The 99% bandwidth can come out wider.

Read: PySDR, "Digital Modulation" (for the spectrum view of modulation);
ARRL Handbook, modulation chapter.

## Exercises

Hide the recording annotations first. Open `lessons/comms.sigmf-meta`
(250 kS/s, centered on 7.100 MHz, −60 dBFS of noise, 1 s long):

| Signal | Nominal frequency | What the scene says about it |
|---|---|---|
| CW carrier | 7.020 MHz | 20 dB SNR |
| Keyed CW | 7.060 MHz | 15 dB SNR, on from 0.2 to 0.7 s |
| AM | 7.120 MHz | 20 dB SNR carrier, m = 0.8, 2 kHz tone |
| Narrowband FM | 7.170 MHz | 15 dB SNR, 2.5 kHz deviation, 1 kHz tone |

Here, SNR means the signal power relative to the total noise power across
the whole capture.

### A. Predict

1. Convert each SNR to a level in dBFS.
2. Predict the AM signal's total power, and its −3 dB, −26 dB and 99%
   bandwidths.
3. For FM, work out β and Carson's bandwidth. Use the table below to find
   the narrowest ±n·fₘ that holds 99% of the power, and its −26 dB width.
   (The line powers are relative to the unmodulated carrier.)

   | n | 0 | 1 | 2 | 3 | 4 | 5 |
   |---|---|---|---|---|---|---|
   | Jₙ(2.5)² | 0.0023 | 0.247 | 0.199 | 0.047 | 0.0055 | 0.0004 |

### B. Measure with markers

1. ⌥-click to put a marker on the CW carrier's peak. Zoom in (⌘=) as far as
   you can, then move it with ⌥-drag. Write down the frequency and estimate
   your uncertainty from how far you could move the marker without it
   clearly leaving the peak.
2. Put markers on the AM signal's two side lines, and read the Δf on the
   marker readout chip. Compare it with 2 × 2 kHz.

### C. Measure with the inspector

1. ⇧-drag a box around the CW carrier for the whole recording. Choose
   **Inspect**, then **Measure**. Copy the carrier frequency and power, each
   with its uncertainty, from the Measurements table.
2. Do the same for the AM and FM signals. Copy all three bandwidths and the
   power. Note anything the app says it could not measure, and its reason.
3. Do the same for the keyed carrier. Box only the 0.2 to 0.7 s part, then
   the whole second. Which power is right, and why?

### D. Swap the receiver

The inspector's numbers in C come from the ideal synthetic receiver.

1. Work out the standard uncertainty for the CW carrier's frequency on the
   RSPduo (0.5 ppm) and on a receiver with a 50 ppm crystal. Combine each
   with the Type A value you measured in C1.
2. Write the carrier frequency three times, once for each receiver, in the
   reporting format above.

## Check yourself

<details>
<summary>Answers (open after you finish)</summary>

**A1.** −60 dBFS + 20 dB = −40 dBFS for the CW carrier and the AM carrier;
−45 dBFS for the keyed carrier and FM.

**A2.** AM side lines are each (0.8/2)² = 0.16 of the carrier, or −8.0 dB.
Total power is −40 dBFS + 10·log10(1 + 0.32) = −38.8 dBFS. The −3 dB
bandwidth is only the carrier line, so about one bin wide: the wrong
measure for this signal. The −26 dB bandwidth reaches the side lines, so
about 4 kHz. The 99% bandwidth: the carrier alone holds 1/1.32 = 76% of the
power, so 99% needs both side lines, 4 kHz.

**A3.** β = 2.5 / 1 = 2.5. Carson: 2 × (2.5 + 1) = 7 kHz. Power inside ±3 kHz
is 0.0023 + 2 × (0.247 + 0.199 + 0.047) = 0.988, just short of 99%. Inside
±4 kHz it is 0.999. So the 99% bandwidth is 8 kHz, wider than Carson's 7 kHz.
For −26 dB: the strongest line is J₁ (0.247, −6.1 dB). J₄ is 16.5 dB below
it and inside the limit, but J₅ is 28 dB below it and outside, so the
−26 dB bandwidth is also about 8 kHz.

**B.** A marker set by eye lands within about half a display bin. This is
far coarser than the inspector's measurement. That is the point of the
exercise: use markers to find things, and the inspector to measure them.

**C.** The app's scoring test, on the ideal synthetic receiver and seed 1,
gives the following (from [measuring signal externals](../phase2-measurement.md#how-well-it-does)):

| Signal | Carrier | Power | 99% bandwidth |
|---|---|---|---|
| CW carrier | 7 020 000.0 Hz ± 0.019 Hz | −40.001 dBFS ± 0.0012 dB | |
| Keyed CW | 7 060 000.0 Hz ± 0.12 Hz | −44.997 dBFS ± 0.0020 dB | |
| AM | 7 120 000.0 Hz ± 0.21 Hz | −38.796 dBFS ± 0.0022 dB | 4 075 Hz ± 56 Hz |
| FM | 7 170 000.0 Hz ± 0.97 Hz | −45.001 dBFS ± 0.0021 dB | 7 934 Hz ± 67 Hz |

Your values should be within about two of your own uncertainties of these,
or of the truth from A. The measured AM width is a little over 4 kHz
because each line is smeared over about 1.5 bins by the window, an effect
the app adds to the uncertainty. For C3, the keyed carrier's power is right
when the box covers only the time it is on. Over the whole second, the
average is diluted by the half second of silence, which is about 3 dB less.

**D.** RSPduo: 3.5 Hz / √3 = 2.0 Hz, which swamps the 0.019 Hz Type A term,
so `7 020 000.0 Hz ± 2.0 Hz (k = 1)`. 50 ppm: 351 Hz / √3 = 203 Hz, so
`7 020 000 Hz ± 200 Hz (k = 1)`. Ideal receiver:
`7 020 000.000 Hz ± 0.019 Hz (k = 1)`. The same signal gives three honest
answers, and the receiver sets the limit in two of them.

</details>

## On air

Pick a station with a published frequency, such as WWV at 5, 10 or 15 MHz,
or a strong broadcast carrier.

1. Measure its carrier with the inspector, and write it in the reporting
   format with your receiver's uncertainty.
2. Is the published frequency inside your error bar? If not, your reference
   is off by more than its profile claims. Run the WWV calibration from
   Receiver > Calibration and measure again.
3. Measure the 99% bandwidth of an AM broadcast station and compare it with
   the US limit for AM broadcast emissions.

## Workflow steps

These are the exercises written as steps, for the future Workflow panel.

1. Open `comms`. Hide recording annotations. *Record:* predicted levels and
   bandwidths for all four signals.
2. Marker on the CW carrier. *Record:* frequency and your estimated
   uncertainty.
3. Inspect and Measure the CW carrier. *Record:* carrier and power with
   uncertainty. *Check:* 7.020 MHz and −40 dBFS within 2σ.
4. Inspect and Measure AM and FM. *Record:* the three bandwidths and the
   power. *Check:* 99% bandwidth 4 kHz and 8 kHz within 2σ.
5. Inspect the keyed carrier on and off its active time. *Record:* both
   powers. *Check:* −45 dBFS when only the active time is boxed.
6. *Record:* the CW carrier written for the ideal receiver, the RSPduo and a
   50 ppm receiver. *Check:* 0.019 Hz, 2.0 Hz and 200 Hz.
7. *Decision:* if any check failed by more than 3σ, look at how the box was
   drawn (did it include another signal, or only part of the burst?) before
   moving on to Module 6.
