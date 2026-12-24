# Satellite orbits and Doppler

The `SIGINTOrbit` module predicts where a satellite is, when it passes over
the station, and how far its downlink is shifted in frequency by the
Doppler effect at each moment of the pass. This is step 1 of the
[satellite Doppler plan](satellite-doppler-assessment.md): the orbit core
and a command-line tool, with no app window yet. The Satellites window, the
waterfall overlay and Doppler-corrected channels come in later steps (see
[future features](future-features.md#satellites-and-doppler)).

## Trying it

`Tools/sigint-orbit` builds and runs the tool. It never fetches anything:
you give it a file of orbital elements.

1. Get elements. CelesTrak publishes them by group, for example the amateur
   radio satellites at
   `https://celestrak.org/NORAD/elements/gp.php?GROUP=amateur&FORMAT=json`
   or the space stations with `GROUP=stations`. Save the page as a file.
   Download a group no more often than every few hours: CelesTrak blocks
   clients that fetch the same data over and over.
2. Save your station location once (see [privacy](#privacy-the-station-location)):

   ```
   Tools/sigint-orbit station --set 12.34,-56.78,30
   ```

   Latitude and longitude in decimal degrees, south and west negative, then
   height in metres (optional). `--show` prints it, `--clear` removes it.
   Any command also takes `--station LAT,LON,HEIGHT_M` to use a location for
   that run only, without saving it.
3. List passes for the next day, then the Doppler table through one:

   ```
   Tools/sigint-orbit passes --elements stations.json --satellite ISS --min-elevation 10
   Tools/sigint-orbit doppler --elements stations.json --satellite 25544 --frequency 145.8M --step 10
   ```

   `--pass 2` picks the second pass, `--start` and `--hours` set the search
   window, `--local` shows times in the Mac's time zone instead of UTC.
   `elements` lists what a file holds and how old each set is; `look` shows
   where satellites are now (or `--at` a time).

A Doppler table row gives the time, azimuth and elevation, range, range
rate (positive when the satellite moves away), the shift in Hz, how fast the
shift is changing in Hz/s, and the frequency to receive on. For the ISS on
145.8 MHz the shift runs from about +3.3 kHz at the start of a pass to
-3.3 kHz at the end, fastest near the top (around 60 Hz/s on an overhead
pass).

## What is in the module

| Piece | File | What it does |
|---|---|---|
| Elements | `OrbitalElements.swift` | Reads OMM JSON and CSV (CelesTrak's `FORMAT=json` and `FORMAT=csv`, numbers as JSON numbers or strings) and two- or three-line TLE text, with checksums and Alpha-5 catalog numbers. `OMM.parseAny` takes any of them. |
| SGP4 and SDP4 | `SGP4.swift` | A Swift port of the Vallado et al. reference code, including the deep-space terms and the 12- and 24-hour resonances. |
| Time | `Time.swift` | Julian dates kept as a whole day and a fraction, TLE epochs, Greenwich mean sidereal time. |
| Geometry | `StationGeometry.swift` | TEME to Earth-fixed, the station on the WGS-84 ellipsoid, azimuth, elevation, range, range rate, the sub-satellite point, refraction for display, and the Doppler shift. |
| Passes and Doppler | `Passes.swift` | `PassPredictor` (rise, culmination and set above a minimum elevation, passes cut by the search window marked) and `DopplerTrack` (shift and rate at any time, tables). |
| Station location | `StationLocation.swift` | The location, its file, and the precision guidance. |

### Why OMM first

A TLE has room for five-digit catalog numbers only, and only up to 69999 in
practice. CelesTrak expected that limit to be reached around July 2026;
objects catalogued after it get six-digit numbers and are published only in
the OMM formats. So the module treats OMM as the normal format and TLEs as
the legacy one. The numbers are the same either way: both feed SGP4, and a
test checks that one satellite's TLE, JSON and CSV give the same positions.

### Why SGP4

Published elements are mean elements fitted to SGP4's own simplified
physics, so they only give good positions through SGP4. Any other orbit
model would read them wrongly.

### The Doppler formula

The received frequency is `f × (1 − v_r / c)`, where `v_r` is the range
rate. The second-order terms (relativistic and transverse Doppler, and the
gravitational shift) are each under one part in a billion: less than 0.5 Hz
at 437 MHz, far below the other errors below.

## How it is checked

* **SGP4 against the reference.** The tests run every case of the authors'
  verification set (33 satellites, near-Earth and deep space, resonant
  orbits, low perigees, low inclinations) and compare 666 positions and
  velocities with the reference output. All agree to the printed precision
  (within 0.12 mm and 0.5 mm/s), and the seven cases that end in errors fail
  the same way, at the same step, with the same error codes.
* **Geometry and passes against Skyfield**, an independent astronomy
  library: azimuth and elevation within 0.01°, range within 0.1 km, range
  rate within 1 m/s, and rise, culmination and set times within 1 to 2 s, for
  five ISS passes over a public landmark. Skyfield uses UT1 and this module
  UTC (they differ by under 0.9 s), which accounts for most of the
  difference.
* **Doppler**: the shift crosses zero at closest approach, falls
  throughout the pass, and changes fastest there at the rate the plan
  predicts.

All of these run on Linux in CI with the rest of the package tests.

## How accurate the prediction is

The module adds almost nothing to the error. What limits a prediction is
its inputs, as the [plan](satellite-doppler-assessment.md#what-sets-the-accuracy)
explains:

* **Element age.** `elements` warns when sets are over 3 days old. A
  low-orbit satellite's predicted position drifts by kilometres a day, and
  along-track drift shifts the Doppler curve in time.
* **Station location.** About 27 Hz of error per kilometre at 437 MHz near
  the top of an overhead pass. Two decimal places of a degree (about 1 km)
  are enough to track a signal; identifying a satellite from its Doppler
  curve (step 5) will want three (about 110 m).
* **The receiver's own frequency error**, the largest term, which the
  [frequency reference correction](signal-chain-and-calibration.md) removes.

## Privacy: the station location

* You type the location in. Nothing reads it from Location Services.
* It is saved in `station-location.json` in
  `~/Library/Application Support/open-SIGINT-station/Station`, readable by
  your user only. The file name is in `.gitignore`, and the privacy check
  refuses it by name wherever it appears in the repository.
* It is never written into recordings, analyses, reports, logs or exports.
  The location's printed description is `StationLocation(hidden)`, so even
  a stray log line gives nothing away. Only `sigint-orbit station --show`
  prints the numbers, because you asked.
* `StationLocation.rounded(decimals:)` keeps a coarser position for anyone
  who prefers that; the precision costs are above.
* One thing no setting can hide: a raw recording of a satellite pass with
  accurate times shows roughly where it was made, because the signal's own
  frequency track is the Doppler curve. Later steps will warn before such a
  recording is exported.

## Sources

* D. A. Vallado, P. Crawford, R. Hujsak, T. S. Kelso, *Revisiting
  Spacetrack Report #3*, AIAA 2006-6753:
  [paper, code and verification set](https://celestrak.org/publications/AIAA/2006-6753/).
  The code has no licence and may be used for any purpose; the authors ask
  that it be cited ([SGP4 Permission Notice](https://spdx.org/licenses/SGP4)).
  See [third-party notices](../THIRD_PARTY_NOTICES.md).
* D. A. Vallado, *Fundamentals of Astrodynamics and Applications* (frames,
  sidereal time, topocentric coordinates).
* CelesTrak: [GP data formats](https://celestrak.org/NORAD/documentation/gp-data-formats.php),
  [running out of 5-digit catalog numbers](https://www.celestrak.org/NORAD/documentation/sup-gp-queries.php),
  [usage policy](https://www.celestrak.org/usage-policy.php).
* G. G. Bennett, "The Calculation of Astronomical Refraction in Marine
  Navigation", *Journal of Navigation* 35 (1982) (refraction for display).
* [Skyfield](https://rhodesmill.org/skyfield/), used only to compute
  expected test values.
