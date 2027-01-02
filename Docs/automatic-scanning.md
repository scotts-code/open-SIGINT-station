# Automatic scanning

A scan steps the receiver across more spectrum than one capture covers, to
build a survey of the signals there and a picture of each band's noise and
occupancy. Like the rest of the station it measures and does not identify:
it reports levels, centers, widths, how often things are there and how the
noise compares with ITU-R P.372, never what a signal is.

Open it from **Analysis ▸ Scan**: **Start Scan** (⌥⌘S), **Pause Scan**
(⇧⌥⌘S), **Scan Plan and Results…**, quick **Scan Ranges** presets, and
**Add Current Span to Scan Plan**. The plan is kept between launches.

## How a scan runs

1. **Steps.** The ranges are merged and tiled with the receiver's usable
   bandwidth at the current sample rate (the receiver profile's clean span,
   the filter roll-off left out), each step overlapping the next by the
   **overlap** share so a carrier on an edge is seen whole by one of them.
   Steps are spread evenly over each range and kept inside the receiver's
   tuning range. A wider sample rate means fewer steps.
2. **Settle.** After each retune, lines are thrown away for the **settle**
   time while the tuner locks, the filters settle and the spectrum average
   refills. Lines still tagged with the old frequency are always ignored.
   Detection and the carrier inventory skip these lines too.
3. **Survey dwell.** Every step gets the **survey** time, signal or not.
   Candidates are runs of columns standing the **detection threshold** above
   the local floor (the 25th percentile of 32-column blocks of the mean
   spectrum).
4. **Adaptive dwell.** With **Stay longer where there are carriers** on, a
   step with candidates keeps collecting until every candidate still present
   meets the precision targets, or the **longest** dwell runs out. A
   candidate that disappears stops holding the dwell and is marked as having
   come and gone.
5. **Move on, and come back.** The scan sweeps the steps in order. Steps
   that had candidates are watched: when one has not been visited for the
   **revisit** time, the scan goes back to it before continuing, as long as
   revisits stay under the **share** of all visits. That catches
   intermittent signals between passes without stalling the sweep.

The scan stops by itself after the planned **passes** (0 runs until
stopped). **Pause** holds the receiver on the current step with everything
else working; **Resume** retunes and restarts that step. Retuning or
reconfiguring the receiver by hand stops the scan at once and leaves the
receiver where you put it; stopping from the menu or finishing tunes back to
where you started (unless **Tune back when done** is off). Closing the source
stops it too. A recording cannot be scanned (it cannot be retuned).

## The collection-time trade-off

Characterizing a signal needs collection time, and a scan spends time
everywhere. The dwell settings are how to choose:

| Setting | Longer or tighter | Shorter or looser |
| --- | --- | --- |
| Survey dwell | Finds weaker and shorter bursts | Faster passes, every step seen more often |
| Longest dwell | Busy steps characterized better | Shorter gaps before other steps come round again |
| Precision targets | Better measurements per visit | Less time per carrier |
| Revisit time and share | Known signals checked more often | Faster sweep of everything else |

The scan window shows the planned time per pass, the last pass's real time
and the longest gap since a watched step was seen, so the effect of each
change can be read off.

## Precision targets

Each candidate keeps running statistics, line by line, of its peak level,
power-weighted center and width above the threshold. The standard
uncertainty of each mean is the line-to-line standard deviation over the
square root of the number of **independent** lines: the waterfall's
exponential average with factor a leaves about a / (2 − a) of the lines
independent (1 with no averaging, a third at the default 0.5). A candidate
meets its targets after at least five lines when:

- level: standard uncertainty ≤ the **level** target (dB);
- center: ≤ the **center** target, but never tighter than the receiver's
  frequency reference allows (its standard uncertainty in ppm times the
  frequency): below that, more time only measures the reference;
- width: ≤ the **width** share of the width, but never finer than half a
  column.

With **Wait for the modulation measurement** on (and carrier tracking on),
a candidate also waits until the carrier inventory has measured its
modulation class, which needs about a second of signal after the carrier is
confirmed (the inventory's minimum on time). Expect about 2.5 s on a step
with carriers at the default settings, 0.55 s on an empty one.

## Results

Each visit is stitched into one frequency grid across the whole scan (at the
FFT bin width, at most 4,096 columns). Columns are the mean power of the bins
in them, so noise reads as noise, not its peaks.

- **Spectrum**: median over visits with the 10 to 90 % band, maximum hold,
  noise floor and occupancy (share of observed time above the floor plus the
  **occupied** threshold), with the step edges, the step in progress and the
  carriers found. Below it, the stitched waterfall: one line per pass,
  newest at the top. **Save as Background Survey** keeps the stitched
  median, spread and occupancy with the background surveys, so the survey
  tools can compare it with other places and times.
- **Bands**: per range of the plan, the median floor, its spread across the
  band (10 to 90 %), occupancy, the share of frequencies busy over half the
  time, carriers found, and, when the receiver has an amplitude calibration
  and the gain is fixed, the floor as a density in dBm/Hz compared with the
  ITU-R P.372 man-made and galactic noise medians (city, residential, rural,
  quiet rural, galactic; 0.3 to 250 MHz). The density divides by the FFT
  bin's noise bandwidth (bin width times the window's equivalent noise
  bandwidth). P.372's figures are for a short lossless monopole, so a real
  antenna, especially a short one, reads lower; a floor near the receiver's
  own noise figure is marked receiver-limited, not quiet.
- **Carriers**: every candidate seen in at least two lines (or strongly in
  one), merged over visits: center with its standard uncertainty from the
  best-measured visit, width, peak level, SNR, how many visits to its
  frequency found it (a first measure of how intermittent it is), whether
  the targets were met and the modulation measured, and when it was last
  seen. Double-click to stop the scan and tune there.
- **Saved Scans**: every scan's results are saved when it stops, as JSON in
  Application Support (`Session/Scans`), thinned to 2,048 columns, with the
  plan, band summaries and carriers. They hold the receiver model, antenna
  name and gain, never a serial number or location.

## Scans and the carrier inventory

The carrier inventory keeps running during a scan, step by step. Its log
records made while a scan runs carry a `scan` field: the scan's id (the same
as the saved results), the step, the pass, whether the visit was a revisit,
and `endedByRetune` on an off record when the carrier left view because the
scan moved on rather than going off. So with a scan, on and off times are
bounded by the dwell, and a slot's period may be the revisit time, not the
signal's.

## Code

`SIGINTScan` holds the logic, pure and time-driven so it runs the same
against a receiver, a recording or a test: `ScanPlan` and `ScanStepPlanner`
(steps), `ScanStepAccumulator` (one dwell: columns, candidates, precision,
the end decision), `ScanScheduler` (settling, dwell, sweep order,
revisits, passes, pause), `ScanSurvey` and `ScanSurveyGrid` (stitching, hits,
band summaries, saved records) and `ScanNoiseComparison` (a band floor
against SIGINTProfiles' `NoiseEnvironment`, the P.372 table).
`ScanRunner` (SIGINTOperations) runs a scan: it feeds the scheduler each
spectrum line, keeps the results and saves them (`ScanStore`). It needs no
window. What it wants of the receiver it asks of a `ScanStation`, which
`StationController+Scan` answers in the app. `ScanViews` is the menu items
and window. Tests: `Tests/SIGINTScanTests` (synthetic bands),
`Tests/SIGINTOperationsTests/ScanRunnerTests` (a stand-in station and its
own clock) and `Tests/SIGINTUITests/ScanControllerTests` (the simulated
receiver).
