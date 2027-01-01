# Electron content from GPS observation files

The ionosphere delays each GPS frequency by a different amount. A receiver
that follows two frequencies from one satellite can therefore count the free
electrons along the path between them. That count is the total electron
content (TEC), in TECU: 10^16 electrons per square meter.

The **Ionosphere & GPS** window opens files from such receivers and shows how TEC
changed. It needs no hardware: public reference stations publish a file for
every day, so a known storm is a good place to start.

## Using it

1. Get a file. NOAA's reference station network has about 2,000 stations and
   gives away daily files with a value every 30 seconds:
   - [the NOAA download page](https://geodesy.noaa.gov/UFCORS) builds a file
     for a station and time you pick;
   - or download directly. This is a station in Colorado during the storm of
     10 May 2024 (day 131):
     `https://noaa-cors-pds.s3.amazonaws.com/rinex/2024/131/p041/p0411310.24d.gz`.
     Change both 131s to 129 for a quiet day.
2. Choose **Tools > Ionosphere & GPS > Open GNSS Observations…**, or drop files on the
   window. Several can be open at once.
3. Pick a plot. Point at a line to read it, and click it (or its satellite in
   the list) to bring it to the front.

| Plot | What it shows |
|------|---------------|
| TEC Change | Electrons along each path, counted from the lowest value of that pass |
| Waves | The same without changes slower than about an hour: traveling waves, flares, storm structure |
| ROTI | Rate of TEC index: how unevenly TEC changes within five minutes |

The vertical axis of TEC Change and Waves fits the data. **Vertical axis**
under the plot sets a fixed range instead, to compare two files on one scale.

If the app's propagation archive covers the file's day, a Kp strip appears
under the plot. **Export CSV…** saves all three values for every satellite.

## Reading the plots

- **The slow curve is mostly geometry.** A satellite near the horizon is seen
  through two to three times as much ionosphere as one overhead. Compare
  satellites, or days, before calling a change real.
- **TEC Change has no zero.** The satellite and the receiver each add an
  unknown delay between the two frequencies, so only changes are measured.
  After a break the lines are joined with the much noisier codes, which can
  leave a step of around one TECU.
- **ROTI above 0.5 on several satellites** at once points to irregularities a
  few kilometers across, the kind that make signals fade. One satellite alone
  is more often a reflection, or a low pass.

Two files from the Colorado station above, over all GPS and Galileo satellites:

| ROTI (TECU/min) | Quiet, 8 May 2024 | Storm, 10 May 2024 |
|-----------------|-------------------|--------------------|
| Median | 0.027 | 0.039 |
| 95% are below | 0.075 | 0.66 |
| Highest | 0.36 | 24.7 |

The highest value is real, not a tracking error: TEC to satellite G18 moved
by about 29 TECU in 30 seconds, and the codes, which can't slip, moved with it.

## How it works

1. **Reading.** RINEX 2, 3 and 4 observation files, plain, gzip-compressed or
   in Hatanaka's compact form. The old `.Z` compression must be unpacked first.
2. **TEC.** Carrier phase on two frequencies is subtracted. Distance, clocks
   and the lower atmosphere affect both alike and cancel. One TECU leaves
   10.5 cm between L1 and L2.
3. **Lost cycles.** Phase is counted in whole cycles, and a receiver sometimes
   loses count. Three signs start a new stretch: the receiver's own warning, a
   single step in TEC much larger than those around it, and a shift in the
   Melbourne-Wübbena combination, which the ionosphere does not move. The
   second looks at the steps around it so that a storm is not cut to pieces.
4. **ROTI.** The standard deviation of the rate of TEC over five minutes, in
   30-second steps. Faster files are thinned to the same steps so that files
   compare.
5. **Waves.** Each value minus a parabola fitted to the hour around it.

Uncertainty: 2 mm of phase noise per carrier gives ±0.03 TECU per value (k = 1).
The good stations tried showed ±0.02 to ±0.03. Hold the pointer over a
satellite in the list for its own figure.

## Limits

- Signals below 38 dB-Hz are left out of ROTI in place of the usual elevation
  limit, because elevation needs satellite orbits. The slider under the ROTI
  plot changes this.
- GLONASS satellites need their frequency channels, which some files leave out.
- Slips of the same number of cycles on both frequencies, or 4 with 5, move TEC
  by half a TECU or less. They are found from the codes, unless the codes are
  missing or noisy.
- Times are the file's own, normally GPS time, 18 seconds ahead of UTC.

## Privacy

An observation file gives the antenna's position to within meters. For your
own receiver, treat the file like your address. The app reads files where they
are and keeps no copy, no list of recent files and no station name or
position; neither is in the CSV. The file name you choose for an export
suggests the station's name, so change it if that matters. Never commit an
observation file to this repository.

## Sources

- X. Pi and others, "Monitoring of global ionospheric irregularities using the
  worldwide GPS network", *Geophysical Research Letters* 24, 1997 (ROTI).
- G. Ma and T. Maruyama, "A super bubble detected by dense GPS network at east
  Asian longitudes", *Geophysical Research Letters* 33, 2006 (0.5 TECU/min).
- G. Blewitt, "An automatic editing algorithm for GPS data", *Geophysical
  Research Letters* 17, 1990 (lost cycles).
- International GNSS Service, *RINEX, The Receiver Independent Exchange
  Format*, versions 2.11, 3.04 and 4.00.
- Y. Hatanaka, "A compression format and tools for GNSS observation data",
  *Bulletin of the Geographical Survey Institute* 55, 2008.
