# Satellite Doppler: what to build

This is a review of what the app needs to receive and analyze satellite
signals, written before any code. A satellite in low Earth orbit moves at
about 7.5 km/s, so its signal arrives shifted in frequency, and the shift
changes all through a pass. Without correcting for it, a narrow channel
drifts off the signal, a decoder loses lock, and a measured carrier
frequency is wrong by kilohertz. The proposal is a new package module,
`SIGINTOrbit`, that predicts where each satellite is, works out the Doppler
shift at the station, and hands that shift to the channels, the waterfall,
recordings and the identifier.

Step 1, the orbit core, is built: see
[satellite orbits and Doppler](satellite-doppler.md). The build order is at
the end.

## How big the shift is

A satellite's downlink arrives at `f_received = f_sent × (1 − v_r / c)`,
where `v_r` is the range rate: how fast the distance between the satellite
and the station is changing (positive when it moves away). The shift is
largest at the start and end of a pass and crosses zero at the closest
point (TCA, time of closest approach), where it also changes fastest. Plot
it against time and you get an S-shaped curve; on the waterfall the signal
slides from high to low frequency.

Worst case, an overhead pass in a circular orbit (Earth's rotation, which
adds up to about 0.46 km/s, left out):

| Downlink | Example | 420 km orbit (ISS) | 800 km orbit |
|---|---|---|---|
| 137.9 MHz | Meteor-M LRPT weather pictures | ±3.3 kHz, up to 60 Hz/s | ±3.0 kHz, up to 28 Hz/s |
| 145.8 MHz | ISS voice, APRS, SSTV events | ±3.5 kHz, up to 64 Hz/s | ±3.2 kHz, up to 30 Hz/s |
| 437 MHz | CubeSat telemetry beacons | ±10.5 kHz, up to 191 Hz/s | ±9.7 kHz, up to 90 Hz/s |
| 1626 MHz | Iridium (780 km) | ±39 kHz, up to 711 Hz/s | ±36 kHz, up to 335 Hz/s |
| 2245 MHz | S-band telemetry (HackRF range) | ±54 kHz, up to 982 Hz/s | ±50 kHz, up to 462 Hz/s |

A pass lasts about 10 minutes at 420 km and 15 at 800 km. The whole shift
always fits inside one capture (the RSPduo's widest is 8 MHz), so the tuner
never needs to move. Only a channel inside the capture follows the signal.
That is exactly what the step 4 channels from the station engine do: a
channel has a centre that can move without restarting.

Geostationary satellites (GOES at 1694 MHz, for example) have almost no
Doppler and need none of this.

## What sets the accuracy

The predicted shift is only as good as four inputs. At 437 MHz, overhead
pass, 420 km:

| Input | Typical error | Doppler error it causes |
|---|---|---|
| Orbit elements (TLE or OMM) | About 1 km at epoch, growing a few km a day in low orbit, faster with high drag | Along-track error shifts the curve in time: 3 km is 0.4 s, up to about 75 Hz near TCA. Elements under 3 days old are fine for tracking. |
| Station location | What the user enters | 1 km off: up to about 27 Hz. 5 km: about 130 Hz. A 4-character grid square (about 100 km): kilohertz near TCA, too coarse to track with. |
| Mac clock | NTP keeps it within tens of milliseconds | 0.1 s: about 19 Hz. Negligible. |
| Receiver frequency reference | RSPduo TCXO, about 0.5 ppm uncorrected | About 220 Hz at 437 MHz, the largest term. The app's [frequency reference correction](signal-chain-and-calibration.md) already removes most of it. |

So the station location needs to be good to about a kilometre for tracking,
and a few hundred metres if the measured Doppler curve is to be used to
identify a satellite. The receiver's own frequency error matters more than
either, and is already handled.

## What the app already has

* **Channels with a movable centre** (station engine step 4, in PR 79,
  held for a Mac check): `ChannelTap.move(to:)` changes the down-converter's
  offset without restarting it. Doppler correction is a stream of small
  moves, one per block. The mixer in `dsp_ddc` keeps its phase and changes
  only its step, so a decoder sees a smooth frequency staircase with no
  phase jumps. At 191 Hz/s and blocks of a few milliseconds, each step is
  under 1 Hz.
* **Stream time** (step 1): every sample has a time through `TimeAnchor`,
  with an uncertainty and its source (host clock, NTP, GPS PPS, recording
  metadata). Doppler is computed at sample times, not at wall-clock times,
  so recordings play back with the same correction.
* **Frequency reference and ppm correction** (PR 20): removes the
  receiver's own error before Doppler is compared to predictions.
* **Carrier inventory and the tracker**: measure a carrier's frequency over
  time. That measured track is what the identifier would fit to predicted
  Doppler curves.
* **Unattended monitoring** (PR 23): scheduled sessions at set clock times.
  A pass is a session with a computed start and end.
* **Synthetic scenes** (`SIGINTSynthesis`): every analysis has ground truth
  to score against. A satellite pass emitter would follow the same pattern.
* **Costas and symbol timing loops** (PR 67) and the bits workspace: the
  building blocks a later Meteor LRPT (QPSK) or CubeSat telemetry decoder
  would use.
* **Propagation feeds** (PR 24): the pattern for fetching public data with
  no identifiers, caching it, and never fetching more often than the source
  updates. The orbit catalog fetch would copy it.

Nothing in the app predicts orbits today, and the app has no station
location. The privacy check blocks location fields in any committed file,
on purpose.

## Orbit prediction

### Elements: read OMM, not only TLE

Satellite orbits are published as general perturbations (GP) elements,
traditionally as two-line element sets (TLEs). The TLE format has room for
five-digit catalog numbers only. CelesTrak warned that the numbers usable
in TLEs (up to 69999) would run out around July 2026; objects catalogued
after that get six-digit numbers and are **not available as TLEs at all**.
The same elements are published in the CCSDS Orbit Mean-elements Message
(OMM) format, as JSON, XML or CSV, with no such limit.

So `SIGINTOrbit` reads OMM JSON and CSV as its main format, and reads TLEs
(including the Alpha-5 letter form) for older files and for users pasting
elements from elsewhere. Both feed the same propagator: the numbers are the
same, only the packaging differs.

### Propagator: SGP4, written here from the published algorithm

GP elements only make sense with the SGP4 propagator (SDP4 for orbits of
225 minutes or longer, such as GPS and geostationary). Using any other
orbit model with them gives wrong positions, because the elements are
fitted to SGP4's own simplifications.

The reference is Vallado, Crawford, Hujsak and Kelso, *Revisiting
Spacetrack Report #3* (AIAA 2006-6753), which CelesTrak publishes with
source code and a verification set of test elements and expected
positions. The code carries no licence: it "may be used for any purpose",
asking only that the source be cited. That fits GPL-3.0 with our linking
exception cleanly.

Recommendation: port it to Swift ourselves (roughly 1,500 to 2,000 lines with the
deep-space terms), cite it, and check every case in the published
verification set to its stated tolerance in a Linux test, the same way the
LoRa chain was checked against gr-lora_sdr vectors. Speed is not a concern:
SGP4 takes a few microseconds per step, so even checking every object in
the catalog over a pass is a fraction of a second.

### Station geometry

SGP4 gives positions in the TEME frame. The steps to the station are
standard and small: TEME to Earth-fixed with Greenwich sidereal time
(polar motion, a few metres, is left out), the station's latitude,
longitude and height to Earth-fixed on the WGS-84 ellipsoid, then the
difference gives azimuth, elevation, range and range rate. Range rate gives
the Doppler shift. Atmospheric refraction is added only to the displayed
elevation near the horizon.

### Pass prediction

From the station geometry: acquisition of signal (AOS, rising above a
minimum elevation), TCA and maximum elevation, loss of signal (LOS). A pass
list for the next day, per satellite, is a coarse search followed by
root-finding on elevation; it costs milliseconds.

## Where the elements and frequencies come from

| What | Source | Terms | Notes |
|---|---|---|---|
| Orbit elements | CelesTrak GP data, by group (amateur, weather, CubeSats, space stations and so on) | Free. Their usage policy asks clients not to fetch the same data over and over, and to **stop at once on any reply other than 200** and tell a person; ignoring that gets the address blocked. Large sets such as Active and Starlink are now rate-limited. | Fetch only the groups the user turns on, at most every few hours, cached. Same privacy rules as the propagation feeds: no location, no identifiers, whole group files only. |
| Transmitter frequencies | SatNOGS DB (Libre Space Foundation): per satellite, its downlinks, modes, baud rates and whether they are active | Data under CC BY-SA 4.0. That licence is one-way compatible with GPL-3.0, but share-alike data is best kept as a fetched, cached file rather than bundled. | Fetched on request, cached. A small bundled starter list (ISS, Meteor-M, a few beacons) with cited sources covers first use offline. |
| User's own | Pasted TLE or OMM, a typed frequency | | For a satellite missing from the feeds, or a new launch. |

The receiver never needs these sources to work. Doppler correction runs
from the cache, and a pass can be tracked from pasted elements alone.

## What the station can hear

Today's gear sets what is worth testing first:

* **The RSPduo** covers 1 kHz to 2 GHz: everything in the table above
  except S-band.
* **The FUNcube Dongle Pro+** covers 137 to 240 MHz and 420 MHz up, so
  both the 2 m and 70 cm satellite bands.
* **The HackRF One** adds 2.2 GHz S-band telemetry, with its 8-bit ADC.

Good first targets, all receive-only:

* **ISS** on 145.800 MHz (FM voice and SSTV events) and 145.825 MHz (APRS
  digipeater). Strong and easy, about ±3.5 kHz.
* **Meteor-M weather satellites** on 137 MHz, LRPT (72 kbit/s QPSK). The US
  NOAA polar satellites (NOAA-15, 18 and 19, the old APT signal) were
  decommissioned in 2025, so Meteor-M is what is left on 137 MHz. Which
  Meteor-M satellites are transmitting changes; check the current status
  before planning a test.
* **CubeSat telemetry beacons** at 435 to 438 MHz: many satellites, 1k2
  AFSK and 9k6 GMSK packets, ±10 kHz of Doppler. The best test for tracking
  a fast-changing shift.
* **Iridium** at 1616 to 1626.5 MHz: strong, frequent, ±36 to 39 kHz. Its
  traffic stays ID-only under the privacy gate, like cellular; only the
  externals and the Doppler fit are used.

The station's small whip will hear the ISS and Iridium. Meteor-M pictures
want a 137 MHz turnstile, QFH or V-dipole, which could go in the antenna
recommendations later.

## Privacy: the station location

Doppler correction needs the station's position, and the project keeps
location out of every shared file. Proposed rules:

1. **Entered by the user, kept on this Mac only.** A **Station Location**
   setting (latitude, longitude, height) in its own file in the app's
   support folder, git-ignored like the other station files. Not read from
   Location Services, so no permission prompt and no surprise. It is never
   written into recordings, analyses, reports, logs or exports. The privacy
   check gets that file's name as always blocked.
2. **The precision is shown with what it costs.** Next to the fields: 1 km
   is enough to track; a grid square is too coarse. The user can round
   their position to what they are comfortable keeping.
3. **Recordings keep what is public, not the curve.** A pass recording
   stores the satellite, its catalog number, the elements used and the
   nominal frequency (`oss:orbit` in SigMF), but not the computed Doppler
   curve or the corrections applied. On this Mac the app recomputes them
   from the saved location; elsewhere they are unavailable.
4. **A warning on sharing.** A raw recording of a satellite pass with
   accurate times reveals roughly where it was made, whatever the metadata
   says: the signal's own frequency track is the Doppler curve, and a curve
   plus the satellite's orbit gives the receiver's position. That is how
   the Argos system locates its beacons. Exporting a recording marked as a
   satellite pass should say so, and offer to leave out the precise start
   time.

## Using the measured Doppler curve to identify a satellite

This fits the project's externals-first approach well. The carrier tracker
already measures a carrier's frequency against time. For a satellite, that
track is an S-curve whose zero crossing is TCA and whose steepness there
depends on the pass's closest range. Those two numbers, plus the curve's
centre (the nominal frequency, fitted as an unknown), are externals measured
from the signal alone.

The identifier then predicts the curve for every catalog object above the
horizon at that time (thousands of objects, still well under a second) and
ranks them by fit, with the residual and its uncertainty from the four error
sources above. The result is evidence next to the other externals, never a
replacement, and "ambiguous" when two objects fit, as with the radar
matches.

It needs the station location to a few hundred metres and a corrected
receiver reference.

## How it would look in the app

Using the proper Mac terms:

* A **Satellites** window, opened from a new **Satellites** menu (or from
  the Scan menu if a top-level menu feels like too many): a table of
  upcoming passes (satellite, AOS, maximum elevation, LOS, downlinks), a
  sky plot (a polar plot of azimuth and elevation) of the selected pass, and
  a **Track Pass** button.
* **Track Pass** opens a Doppler-corrected channel on the chosen downlink.
  Listen and the decoders follow it. A status-bar note shows the current
  shift and its rate.
* A **predicted-curve overlay** on the waterfall: the S-curve of each
  satellite in view drawn over the spectrum, so a sliding trace can be
  matched by eye.
* A **Doppler-corrected waterfall** option for the channel: each line is
  shifted by the predicted shift, so the satellite's trace comes out
  straight and anything that is not the satellite slants instead.
* In **Monitoring**, a **pass** session: record or watch every pass of the
  chosen satellites above a minimum elevation, with the receiver opened and
  closed around each pass as today's sessions do.

## Where the code would live

* `SIGINTOrbit` (new, no UI, builds and tests on Linux): OMM and TLE
  readers, SGP4 and SDP4, frames and station geometry, pass prediction,
  `DopplerTrack` (shift and rate at any stream time), the catalog store and
  feed fetchers.
* `SIGINTStation`: a Doppler follower that moves a channel's centre each
  block from a `DopplerTrack`, at sample times.
* `SIGINTSynthesis`: a satellite pass emitter with ground-truth Doppler,
  so the follower and the identifier can be scored.
* `SIGINTIdentify`: the Doppler-curve matcher.
* App: the Satellites menu and window, the overlay, the station location
  setting, monitoring pass sessions.

The cost on a Mac is negligible next to the FFTs: SGP4 a few times per
second per tracked satellite, and one offset update per block.

## Build order

| Step | What it adds | Depends on | Visible to Scott |
|---|---|---|---|
| 1. Orbit core | `SIGINTOrbit`: OMM and TLE readers, SGP4/SDP4 checked against the full Vallado verification set, station geometry, pass prediction, Doppler track. Station location file and privacy rule. | Nothing | A command-line `sigint-orbit` that prints passes and the Doppler table for pasted elements; Linux tests |
| 2. Synthetic passes | A satellite pass emitter and `sat-pass` preset with ground-truth Doppler (ISS FM, a 9k6 CubeSat beacon, Meteor LRPT carrier) | 1 | Scenes in the waterfall that slide like the real thing |
| 3. Satellites window | Catalog and SatNOGS fetchers, pass list, sky plot, predicted-curve overlay, Station Location setting | 1; best after PR 79 merges | The window and overlay on the Mac; check against a real ISS pass |
| 4. Doppler-corrected channels | Track Pass; Listen and decoders on a following channel; pass recordings with `oss:orbit`; pass sessions in Monitoring | 3 and station engine step 4 (PR 79) | Listen to the ISS with no drift; record a whole pass unattended |
| 5. Identify by Doppler | Fit measured carrier tracks to the catalog | 4 and a corrected reference | An unknown sliding carrier named as a satellite, with a confidence |
| Later | Satellite decoders: Meteor LRPT pictures (QPSK, uses the PR 67 loops), AX.25 telemetry at 1k2 and 9k6 (bits workspace) | 4 | Each as its own item |

Steps 1 and 2 touch nothing that PR 79 changes, so they can start now.

Uplink and transponder correction (transmitting to a satellite) are out of
scope: the station is receive-only.

## Open questions for Scott

1. Location entry: typed fields only (proposed), or also Location Services
   as an option?
2. A top-level **Satellites** menu, or items under **Scan**?
3. Which first target: the ISS (easiest), Meteor-M (needs a 137 MHz
   antenna), or CubeSat beacons (hardest Doppler)?

## Sources

* D. A. Vallado, P. Crawford, R. Hujsak, T. S. Kelso, *Revisiting
  Spacetrack Report #3*, AIAA 2006-6753:
  [paper, code and verification set](https://celestrak.org/publications/AIAA/2006-6753/),
  [FAQ](https://celestrak.org/publications/AIAA/2006-6753/faq.php);
  [SGP4 permission notice (SPDX)](https://spdx.org/licenses/SGP4). Read
  2026-12-21.
* CelesTrak: [GP data formats (OMM)](https://celestrak.org/NORAD/documentation/gp-data-formats.php),
  [running out of 5-digit catalog numbers](https://www.celestrak.org/NORAD/documentation/sup-gp-queries.php),
  [usage policy](https://www.celestrak.org/usage-policy.php). Read
  2026-12-21.
* SatNOGS DB: [about and data licence](https://db.satnogs.org/about),
  [API documentation](https://docs.satnogs.org/projects/satnogs-db/en/latest/api.html).
  Read 2026-12-21.
* NOAA: [decommissioning of the POES constellation](https://www.nesdis.noaa.gov/news/legacy-orbit-noaa-decommissions-the-poes-satellite-constellation)
  (2025).
* WMO OSCAR: [Meteor-M N2 series](https://space.oscar.wmo.int/satellites/view/meteor_m_n2_2).
* Doppler figures in the first table: computed here for circular orbits and
  an overhead pass, Earth's rotation left out.
