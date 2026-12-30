# Measuring signal externals: how Phase 2 works

This note explains how open-SIGINT-station measures a signal from the
outside, before any attempt to say what it is: where it is, how wide, how
strong, how it is pulsed or swept, and how sure each number is. The code is
in `Packages/OpenSIGINTKit/Sources/SIGINTMeasure` (models and list-level
analysis, pure Swift), `SIGINTDetect` (the sample-level pipeline) and
`CDSPCore/dsp_detect.cpp` (the C++ detection core behind a C interface).
Every step has tests, and the whole pipeline is scored against the exact
ground truth of the synthetic scenes from `sigint-synth`.

## The rule: every number has an uncertainty

A value is a `MeasuredValue`: an estimate, its standard uncertainty (one
sigma, k = 1, as in the GUM, JCGM 100:2008), a unit, and whether it is an
estimate or only a bound ("at most 1.2 kHz" when the width is under two
resolution bins). A parameter that cannot be measured says why, for example
"rise time needs 23 dB SNR, have 15.2 dB" or "scan period needs at least
three scans, saw 2".

Each uncertainty is the larger of two terms, combined in quadrature with
fixed terms such as the receiver's reference oscillator:

* Type B, from the receiver: `AccuracyModeling` turns the receiver profile
  (sample rate, reference ppm, bits) into limits. `ProfileAccuracy` adapts
  the `SIGINTProfiles` accuracy model, so the RSPduo, an RTL-SDR or the
  ideal synthetic receiver each give their own limits.
* Type A, from the data: the scatter of the pulses or blocks actually seen.

## The pipeline

1. **Band.** Auto (the whole capture) or a band you drag on the waterfall,
   plus a time window. A band partly outside the capture is clipped with a
   note; one wholly outside is refused. A narrow band is cut out with the
   channelizer (Blackman-windowed sinc, 20% transition band, unit gain at
   DC, delay removed).
2. **Detect.** A Hann spectrogram with about 1 kHz bins. The noise floor is
   estimated in two stages: per bin, the median over time divided by ln 2
   (the median of exponential noise power is ln 2 times its mean); then the
   median over neighboring bins, capped at 6 dB above the band's 25th
   percentile (ordered-statistic CFAR, Rohling 1983). The threshold is
   -ln(Pfa) times that mean, exact for exponential noise (Richards,
   *Fundamentals of Radar Signal Processing*, 6.2). Cells above it form
   8-connected components. A bin above threshold in 80% of frames is
   *persistent* (a carrier), and cells connect only to cells of the same
   kind, so a sweep crossing a carrier stays separate from it.
3. **Sort by shape.** Each component's ridge (strongest frequency per
   frame, refined by a parabola in dB) is cut into straight pieces at jumps,
   gaps and turning points. A component that is mostly straight pieces
   spanning at least 5 bins with R^2 >= 0.9 is a sweep; a short component
   across half the band is impulsive; the rest are narrow candidates,
   grouped by where their cells fall in frequency and split at valleys of
   that occupancy profile.
4. **Measure narrow candidates.** Each is cut out with its own channel,
   widened to 8 / PW (plus twice a consistent chirp's sweep) so pulse edges
   are not smeared, kept inside the band, and centered on the signal. Pulses
   are found in the time domain with hysteresis; dips shorter than 2.5
   channel response times (a phase reversal in a coded pulse) do not split
   a pulse. Each pulse becomes a PDW: TOA and PW from interpolated 50%
   points, rise and fall from 10% and 90% points when the SNR allows,
   amplitude from the median pulse top, frequency from the lag-one
   autocorrelation (Kay 1989) between the 50% points with the noise's own
   lag-one correlation subtracted (otherwise channel noise pulls an
   off-center signal towards the channel center), and the chirp from a line
   through 16 segment frequencies. Pulses that are really a sweep passing
   through the channel are dropped.
5. **One pulse, one copy.** A short or coded pulse is seen in several
   channels. All copies are pooled and the one nearest its channel center
   is kept; another copy is dropped when it overlaps the kept pulse in time
   and the kept pulse's frequency is within its channel's reach.
6. **Group pulses into emitters.** Single linkage on frequency (5 sigma),
   then on pulse width (15% plus 5 sigma), then a split at the modes of the
   log-width histogram. A cluster that the PRI analysis already explains as
   one pattern (constant, stagger, dwell-switch, sliding, jitter up to 15%)
   stays whole; anything else is deinterleaved by PRI (CDIF and SDIF
   histograms with the Milojevic and Popovic threshold, then sequence
   search, which follows intervals within 10% of the PRI). Groups whose pulses lie inside a bigger emitter's pulses are
   folded into it as spectral images (a Barker code puts lines at half the
   chip rate either side of the carrier), and so are groups that fill its
   missed-pulse slots. Each fold is noted on the report.
7. **Measure each emitter.**
   * PRI: gaps found against the local median interval, a robust constant
     fit on the pulse grid, then dwell blocks, stagger (levels from robust
     per-position means), sliding, and jitter (sqrt(3) sd / mean after
     Tukey fences); irregular above 30%, or when 20 pulses or more come
     in runs of typically fewer than 12.
   * Scan: beam hits from the pulse amplitudes, a parabola in dB through
     each lobe's top; circular when hit intervals agree within 5%; volume
     (rotations at a series of elevations, as weather radars make) when
     the intervals differ and the PRF changes between hits or the peaks
     step down; sector when they alternate; conical by autocorrelation.
   * Bandwidth: -3 dB and -26 dB (ITU-R SM.443) and 99% occupied
     (ITU-R SM.328) after subtracting the noise floor. Continuous signals
     use a fine spectrum from their own channel (about 256 bins across
     it). The noise floor is moved by its standard error to get the
     sensitivity term, and a power-fraction edge can sit anywhere in the
     window's spread of a line (1.5 bins for Hann).
   * Sweeps: robust line fits to the ridge pieces (end points trimmed,
     outliers beyond 4 robust sigma rejected), collinear pieces joined, the
     repetition from the times each sweep crosses a common frequency.
   * Continuous power: the channel's mean power less its noise, with blocks
     that carry extra power (another signal crossing) left out.
   * Pulse width: the mean after Tukey fences (collisions break or join a
     few pulses), plus a 0.15-sample edge-interpolation term that does not
     average down.
8. **Classify the shape** with the rule that decided it, in order: swept,
   continuous (occupancy >= 0.9), impulsive, pulsed (3 or more pulses, a PRI
   pattern, occupancy under 0.5), burst, unknown. This is shape only;
   naming the emitter is Phase 4.

## How well it does

`GeneratorScoringTests` renders the four preset scenes, runs the pipeline
with the ideal synthetic receiver, and checks every parameter against the
truth. Each row passes when the truth is within 3 standard uncertainties of
the measurement; the test fails otherwise. Results on 2026-12-09
(Linux, Swift 6.1.3):

| Scene | Emitter | Parameter | Truth | Measured | 1-sigma | Error / sigma | Within 3 sigma |
|---|---|---|---|---|---|---|---|
| basic | tone | carrier (Hz) | 1.01e+07 | 1.01e+07 | 0.0950703 | 2.25 | yes |
| basic | tone | power (dBFS) | -20 | -20 | 5.47301e-05 | -0.08 | yes |
| basic | lfm | sweep rate (Hz/s) | 1.6e+06 | 1.6e+06 | 0.708447 | 0.61 | yes |
| basic | lfm | sweep repetition (Hz) | 2 | 2 | 0.00057958 | -0.00 | yes |
| basic | pulsed | carrier (Hz) | 9.75e+06 | 9.75e+06 | 0.775585 | 1.11 | yes |
| basic | pulsed | PW (s) | 0.0001 | 9.99867e-05 | 1.50036e-07 | -0.09 | yes |
| basic | pulsed | PRI (s) | 0.002 | 0.002 | 8.09865e-12 | 0.06 | yes |
| comms | beacon | carrier (Hz) | 7.02e+06 | 7.02e+06 | 0.0190381 | -1.30 | yes |
| comms | beacon | power (dBFS) | -40 | -40.001 | 0.00121046 | -0.85 | yes |
| comms | keyed | carrier (Hz) | 7.06e+06 | 7.06e+06 | 0.118025 | 1.60 | yes |
| comms | keyed | power (dBFS) | -45 | -44.9972 | 0.00204662 | 1.35 | yes |
| comms | am | carrier (Hz) | 7.12e+06 | 7.12e+06 | 0.213186 | -1.15 | yes |
| comms | am | power (dBFS) | -38.7943 | -38.7957 | 0.00221685 | -0.66 | yes |
| comms | am | occupied BW 99% (Hz) | 4000 | 4075.31 | 55.7173 | 1.35 | yes |
| comms | fm | carrier (Hz) | 7.17e+06 | 7.17e+06 | 0.970267 | -0.98 | yes |
| comms | fm | power (dBFS) | -45 | -45.001 | 0.00211157 | -0.46 | yes |
| comms | fm | occupied BW 99% (Hz) | 8000 | 7933.58 | 66.8678 | -0.99 | yes |
| oth | oth-43 | sweep rate (Hz/s) | 1.72e+06 | 1.72003e+06 | 44.8302 | 0.76 | yes |
| oth | oth-43 | sweep repetition (Hz) | 43 | 43 | 0.00708236 | 0.00 | yes |
| oth | oth-43 | sweep start (Hz) | 1.382e+07 | 1.38199e+07 | 379.609 | -0.14 | yes |
| oth | oth-43 | sweep stop (Hz) | 1.386e+07 | 1.38601e+07 | 379.609 | 0.18 | yes |
| oth | oth-86 | sweep rate (Hz/s) | 6.88e+06 | 6.87955e+06 | 244.191 | -1.86 | yes |
| oth | oth-86 | sweep repetition (Hz) | 86 | 86.0001 | 0.00606492 | 0.01 | yes |
| oth | oth-86 | sweep start (Hz) | 1.394e+07 | 1.39398e+07 | 1055.16 | -0.22 | yes |
| oth | oth-86 | sweep stop (Hz) | 1.402e+07 | 1.40202e+07 | 1055.16 | 0.16 | yes |
| oth | triangle | sweep rate (Hz/s) | 500000 | 500024 | 88.8573 | 0.27 | yes |
| oth | triangle | sweep repetition (Hz) | 25 | 25 | 0.012335 | -0.00 | yes |
| oth | triangle | sweep start (Hz) | 1.41e+07 | 1.41e+07 | 291.436 | 0.04 | yes |
| oth | triangle | sweep stop (Hz) | 1.411e+07 | 1.411e+07 | 291.436 | 0.00 | yes |
| oth | am | carrier (Hz) | 1.42e+07 | 1.42e+07 | 0.0357721 | -2.62 | yes |
| oth | am | occupied BW 99% (Hz) | 2000 | 2068.14 | 47.7576 | 1.43 | yes |
| radar | search | family pulsed | 1 | 1 | 0.01 | 0.00 | yes |
| radar | search | carrier (Hz) | 9.94e+07 | 9.94001e+07 | 188.232 | 0.36 | yes |
| radar | search | PW (s) | 2e-05 | 2.00173e-05 | 7.68146e-08 | 0.23 | yes |
| radar | search | PRI (s) | 0.001 | 0.001 | 2.60705e-11 | -0.24 | yes |
| radar | search | scan period (s) | 0.5 | 0.499963 | 0.000117245 | -0.31 | yes |
| radar | search | illumination (s) | 0.02 | 0.0200654 | 0.000288681 | 0.23 | yes |
| radar | stagger | family pulsed | 1 | 1 | 0.01 | 0.00 | yes |
| radar | stagger | carrier (Hz) | 9.98e+07 | 9.98002e+07 | 207.362 | 1.11 | yes |
| radar | stagger | PW (s) | 1e-05 | 1.0005e-05 | 7.51684e-08 | 0.07 | yes |
| radar | stagger | stagger frame (s) | 0.00295 | 0.00295002 | 1.15345e-07 | 0.14 | yes |
| radar | stagger | stagger level 1 (s) | 0.0008 | 0.000800084 | 6.76272e-08 | 1.24 | yes |
| radar | stagger | stagger level 2 (s) | 0.001 | 0.000999979 | 6.76272e-08 | -0.31 | yes |
| radar | stagger | stagger level 3 (s) | 0.00115 | 0.00114995 | 6.448e-08 | -0.73 | yes |
| radar | jitter | family pulsed | 1 | 1 | 0.01 | 0.00 | yes |
| radar | jitter | carrier (Hz) | 1.002e+08 | 1.00201e+08 | 301.787 | 1.94 | yes |
| radar | jitter | PW (s) | 4e-05 | 4.00208e-05 | 7.53525e-08 | 0.28 | yes |
| radar | jitter | mean PRI (s) | 0.00200065 | 0.00200113 | 1.94154e-06 | 0.25 | yes |
| radar | jitter | jitter (%) | 5 | 4.88497 | 0.118898 | -0.97 | yes |
| radar | jitter | intrapulse chirp (Hz/s) | 5e+09 | 5.01656e+09 | 4.146e+07 | 0.40 | yes |
| radar | dwell | family pulsed | 1 | 1 | 0.01 | 0.00 | yes |
| radar | dwell | carrier (Hz) | 1.006e+08 | 1.00599e+08 | 2885.12 | -0.27 | yes |
| radar | dwell | PW (s) | 1.3e-05 | 1.3073e-05 | 7.51242e-08 | 0.97 | yes |
| radar | dwell | dwell PRI (s) | 0.0005 | 0.0005 | 7.54422e-08 | 0.00 | yes |
| radar | dwell | dwell PRI (s) | 0.00065 | 0.00065 | 4.44934e-08 | -0.00 | yes |

All 55 rows are within 3 sigma; the largest error is 2.62 sigma.
For AM the truth is total power (carrier plus sidebands) and, for AM and FM,
the exact 99% bandwidth of the line spectrum rather than the nominal width.

## Known limits

* The synthetic receiver is ideal. On the RSPduo the reference oscillator,
  gain steps and spurs dominate many of these uncertainties; the Phase 2
  test gate on real hardware checks that.
* Frequency-agile emitters split into one group per frequency, and two
  emitters with the same frequency, pulse width and PRI cannot be told
  apart without angle of arrival.
* A coded pulse near the band edge can only get a channel as wide as the
  room to the edge.
* Debug builds are slow on dense scenes (the radar scene takes about 45 s);
  release builds are several times faster. `dsp_detect.cpp` does not yet
  use the Accelerate vDSP paths on the Mac.
