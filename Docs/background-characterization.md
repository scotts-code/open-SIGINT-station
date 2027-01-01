# Characterizing the background

Tools for describing the noise floor and the low-level interference at a
place and time, so you can compare environments (home and field, day and
night, mains on and off). None of them identify sources: they describe.

## Background zones

A background zone is a stretch of frequency with no signal in it. With zones
set (and "Use background zones" on), these watch the zones alone, so strong
signals elsewhere cannot hide a small broadband rise:

- the intensity trace beside the waterfall,
- the broadband impulse marks,
- the modulation spectrum in the inspector (median level only).

Add zones with **Pick Quiet Zones** (the steadiest, lowest segments in the
lines on screen, away from carriers and the band edges), by shift-dragging a
box and choosing **Add as Background Zone**, or with **Add Band as Zone** in
an inspector. Zones are drawn in teal on the waterfall and saved with the
session.

## Inspector, Background tab

**Compute** works on the display history at the current span (the last 1, 5,
15 or 60 minutes, or all of it) and on the raw signal of the window's band.

| View | What it shows |
| --- | --- |
| Percentile spectrum | Each column's level distribution over time: 10–90 % band, median, 5 % and 95 %. A steady carrier is a narrow band; intermittent signals widen it upward. |
| Occupancy | Share of time each column is more than *threshold* dB above the noise floor (the median of the columns' 10th percentiles). |
| Noise floor over time | Per line, the 10th percentile of the zone columns (or the whole span). Spread is the 10–90 % range; drift is a least-squares slope, shown after a minute. |
| Amplitude statistics (APD/CCDF) | How often the power exceeds each level above its mean. Gaussian noise follows the Rayleigh line exp(−10^(x/10)); impulsive noise has a tail above it (ITU-R SM.1753, ITU-R P.372). |
| Kurtosis, Vd | Kurtosis of I and Q is 3 for Gaussian noise and higher for impulsive noise. Vd = 20 log10(rms/mean amplitude) is 1.05 dB for Gaussian noise. A steady carrier pushes both below Gaussian. |

The history is 4,096 peak-decimated columns quantised to 2/3 dB, so the
percentiles describe the waterfall as recorded and read slightly high where
many FFT bins share a column. Use the amplitude statistics, which come from
the raw signal, for anything finer.

## Units

Levels are dBFS. They become dBm only when the receiver profile has an
amplitude calibration (full-scale dBm against frequency) and the gain is
fixed. The calibration's uncertainty then applies (see `AccuracyModel`).

## Surveys

**Save Survey** keeps the percentiles (thinned to 512 columns), occupancy,
floor figures and amplitude statistics, with the receiver model, antenna
profile name and gain. It never keeps a serial number or a location. Surveys
are saved in Application Support (`background-surveys.json`), not in the
repository. **Compare with** draws a saved survey in gray and gives the median
level, floor and kurtosis differences. Surveys in different units (one
calibrated, one not) can only be compared by shape.

## Settings changes

Changing the FFT size, window, averaging, sample rate, tuning or gain moves
the levels (per-bin noise power changes about 3 dB for each doubling of the
FFT size). Each change starts a new segment, marked "settings changed" on the
waterfall and the trace. Each segment is drawn against its own baseline, the
impulse detector starts again rather than marking the step, and the
periodicity readout uses only the newest segment.

## Choosing what is detected

Automatic event detection can be switched off, or narrowed to the detectors
you want, from **Analysis > Detection** in the menu bar (⇧⌘D toggles detection,
⇧⌘E toggles the marks on the waterfall) or from the gear on the Events header.
The gear also sets each detector's sensitivity:

| Detector | Settings |
|---|---|
| Broadband impulses | rise of the band (or zone) median above its baseline, dB |
| Bursty signals | six or more impulses within 10 s in the same band or parts of it (a strong burst's spill beside its band is left out), when that band ends inside the receiver's or they typically last 0.3 s or longer; listed once with the band, the number of bursts and the share of time on, instead of an impulse each. Thirty or more within 10 s that reach across the whole span, with no edge in sight, are listed once as "Bursts across the span": one signal wider than the span, or noise. A higher sample rate can show which |
| New carriers | level above the slow background (dB), how long it lasts (s), minimum width (kHz) |

With detection off the detector does no work at all; marks made earlier stay.
Marks on the waterfall and ticks on the history bar can be hidden separately.
Sweeps are not detected automatically yet: Shift-drag a box over one and use
Track Sweep.
