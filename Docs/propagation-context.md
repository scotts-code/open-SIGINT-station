# Propagation context

HF band occupancy and noise change through the day, and most of that change
comes from the ionosphere, not from the transmitters. The propagation
context puts space weather and ionosonde measurements on the same time axis
as the waterfall history, the carrier log and the background surveys, so a
change you see can be lined up with its likely cause.

It is off until you turn it on (**Analysis > Propagation > Fetch Propagation Data**, or
the switch in the Propagation section of the sidebar).

## What it shows

| Value | Source | What it tells you about HF |
|-------|--------|----------------------------|
| Planetary K index (Kp) | NOAA SWPC, official 3-hour index and 1-minute estimate | How disturbed Earth's magnetic field is. At Kp 5 and above (NOAA G1 to G5 storms) MUFs usually drop, absorption and fading rise, and high-latitude paths suffer most. |
| 10.7 cm solar flux (F10.7) | NOAA SWPC (Penticton measurements) | A proxy for the ultraviolet that builds the F layer. Higher flux means higher daytime MUFs, so the upper HF bands open more often. |
| X-ray flux | GOES primary satellite, via NOAA SWPC | Flares ionize the D layer on the sunlit side of Earth and absorb HF there, lower frequencies first: a sudden drop in noise floor and signals (a shortwave fadeout). NOAA rates these R1 (M1) to R5 (X20). |
| Flare list | GOES, via NOAA SWPC | Begin, peak and end of each flare, with its class. |
| foF2 and MUF(3000)F2 | One ionosonde you pick, from a station-list feed (GIRO and other networks) | foF2 is the highest frequency reflected straight back down (near-vertical paths, NVIS). MUF(3000) is the highest frequency for a 3000 km hop with its midpoint near the station. |

The notes in the sidebar and in the timeline window turn these into plain
language using NOAA's scales and the textbook effects. They describe what to
expect, not a measurement of your own path: an ionosonde measures the
ionosphere straight above itself, and paths whose midpoint is far away can
differ a lot. When a frequency is tuned, the notes also say whether it is
above the station's MUF(3000) or below its foF2.

Measuring the ionosphere with the station's own receiver is planned: see the
[ionospheric monitoring review](ionospheric-monitoring-assessment.md).

## Where it appears

- **Beside the history bar**: a narrow strip colored by Kp at each line's
  time (green quiet, yellow active, orange G1 to G2, red G3 and up), with
  yellow marks where flares peaked (thicker for R1 and up). Hover for the
  values at that time. Turn it off with **Analysis > Propagation > Show on Timeline**.
- **Sidebar, Propagation section**: current conditions with their
  explanations (hover a line for the detail), the refresh button, the
  timeline window and settings.
- **Propagation Timeline window**: Kp, X-rays and flares, the followed
  ionosonde's foF2 and MUF (with the tuned frequency as a dashed line),
  F10.7, the carrier log as records per bin, and saved background surveys
  with their noise floors, all over 6 hours to 30 days. Hover anywhere to
  read every row and the notes at that time.
- **Event log**: new flares from the chosen class (M1.0 by default) and Kp
  intervals from the chosen level (5 by default), when **Log Flares and
  Storms** is on.

## Privacy

Every request is a plain HTTPS download of a public file that is the same
for every user. No location, station choice, account or identifier is sent,
and cookies are off. The ionosonde feed is the whole station list; the
station is picked on the Mac, so the feed never learns which one you follow.
Only the station code and name are stored, never a position. Settings
(`propagation.json`) and fetched data (`propagation-cache.json`) are kept in
Application Support next to the session file, outside the repository.

## Refresh and caching

The refresh setting (15 minutes by default, 5 at least) sets how often the
app checks. Each feed is also fetched no more often than its source updates:
X-rays and the Kp estimate every 5 minutes, flares and ionosondes every
10, the official Kp every 30 and solar flux every 3 hours. **Refresh Now**
fetches everything that was not fetched in the last minute. Requests send
`If-Modified-Since` when the server gave a date, so unchanged files are not
downloaded again.

Fetched data is merged by time and kept for 30 days by default. One-minute
X-rays are thinned to the highest value per 5 minutes after a day, and the
1-minute Kp estimate to one value per 15 minutes after 6 hours. Data stays
on the timeline after a relaunch or with no network.

## Sources and terms

- **NOAA Space Weather Prediction Center** (`services.swpc.noaa.gov`): US
  government data, in the public domain. Files used:
  `products/noaa-planetary-k-index.json`, `json/planetary_k_index_1m.json`,
  `json/f107_cm_flux.json`, `json/goes/primary/xrays-6-hour.json` (3-day
  file to fill gaps) and `json/goes/primary/xray-flares-latest.json` (7-day
  file to fill gaps).
- **Ionosondes**: by default the station list at
  `https://prop.kc2g.com/api/stations.json`, which gathers the latest scaled
  values from the Global Ionospheric Radio Observatory (GIRO) and other
  networks. GIRO data are licensed
  [CC BY-NC-SA 4.0](https://giro.uml.edu/didbase/RulesOfTheRoad.html):
  non-commercial use only, and publications that use them should cite
  Reinisch, B. W. and Galkin, I. A. (2011), Global Ionospheric Radio
  Observatory (GIRO), Earth Planets Space 63, 377-381. The feed's own site
  states no terms, so the app keeps its requests light. You can point the app
  at another feed in the same format under **Sources and terms** in
  Propagation settings (HTTPS only).

The parsers read both of the shapes NOAA has used for these files (objects,
and rows under a header row) and skip records they cannot read, so a format
change shows as an error on that feed rather than breaking the others.

## Code

`Packages/OpenSIGINTKit/Sources/SIGINTPropagation` holds the readings, the
lenient feed parsers, the archive (merge, trim, queries by time), the
refresh service (an actor with a replaceable transport, so the tests run
without a network) and the assessment that writes the notes.
`SIGINTUI/PropagationController.swift` owns the settings and the refresh
loop; `PropagationViews.swift` and `PropagationWindow.swift` are the strip,
sidebar, settings, menu and timeline window.
