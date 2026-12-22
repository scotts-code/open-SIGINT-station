# Chirp finder

Chirp sounders are transmitters that sweep slowly upward through the whole
HF band, most at 100 kHz per second and repeating every 5 to 30 minutes.
Their operators use them to see which frequencies the ionosphere carries
between two places. Anyone else in range hears the same sweep for a few
milliseconds as it passes, which is why they usually go unnoticed.

The chirp finder looks for them in the background and shows:

- each **chirp**: when it passed, how fast it swept, and the part of the
  spectrum where it could be heard;
- each **sounder**: chirps with the same rate that repeat on a schedule, with
  the time the next one is due;
- the **highest frequency** heard on each, over time. Where a chirp fades out
  is the highest usable frequency (MUF) of that path at that moment, or the
  top of the sounder's own sweep.

It needs no list of sounders, no exact clock and no extra hardware.

## Using it

1. Tune anywhere from 3 to 30 MHz with a wide capture. 6 MS/s follows a chirp
   for nearly a minute; 2 MS/s works too. At least 150 kHz of usable spectrum
   is needed.
2. Turn on **Analysis > Chirp Finder > Listen for Chirps**.
3. Leave the tuning alone. A retune ends the search, reports what was heard
   up to then, and starts a new one.
4. Open **Analysis > Chirp Finder > Chirp Finder Window…** for the results.

A chirp appears when it has had time to cross the whole capture, so at
6 MS/s and 100 kHz/s it can be listed up to a minute after it started. A
sounder's interval is known from its second chirp.

**Search Recording for Chirps…** does the same with a SigMF recording. Its
results are shown apart from the live log. Try it with the synthetic scene
`Tools/sigint-synth --preset chirps`, which holds three.

| Column | Meaning |
|--------|---------|
| Repeats, Offset | A sounder that repeats every 5 min with offset 1:17.9 passes 0 Hz (carried back in a straight line) at 1:17.9, 6:17.9 and so on past the hour. Lists of sounders use the same convention, often written in seconds as 300:77.9. |
| Heard | Chirps heard, of those that crossed the capture while the finder was listening. Fewer than all is normal: the path opens and closes. |
| ≤ and ≥ | That end is where listening stopped (the edge of the capture, or a retune), not where the chirp did. |
| SNR | Mean level over the part heard, against the noise in 2,500 Hz, as FT8 and WSPR reports give it. |

**Sweep Rates…** sets the rates listened for: 50, 100, 125 and 500 kHz/s to
begin with. The first full second or so after the finder starts is spent
measuring the noise.

## How it works

A chirp may be weaker than the noise in an SSB receiver and stays in one
place for milliseconds. What gives it away is that it draws a straight line
across thousands of frequencies.

1. **Spectrogram.** The samples are cut into short, half-overlapped frames
   and transformed. Long frames resolve frequency well but smear a moving
   signal; the best length lets the chirp move by about one bin per frame.
   At 100 kHz/s that is about 316 Hz and 3 ms.
2. **Whitening.** Each frequency is divided by its own running median, so a
   broadcast carrier becomes ordinary noise. Levels are compressed with a
   logarithm, so a burst of speech can't outweigh everything else, and
   what a whole 50 kHz subband does at once is subtracted, which removes
   lightning crashes.
3. **Stacking.** For every possible start time, the cells along the slanted
   line a chirp would draw are added up. Noise averages out and the chirp
   doesn't. Radio astronomers find pulsars this way and call it
   dedispersion.
4. **Ends.** The line is stacked in 50 kHz pieces. The run of pieces that
   stands out most is the part heard, so its ends are good to about 50 kHz.
5. **Schedule.** Chirps with the same rate and the same second of the minute
   are sorted into the fewest repeating schedules that leave the fewest
   unexplained gaps while the finder was listening.

**Other rates.** The search for unlisted rates stacks short pieces (64 bins,
about 20 kHz) at 73 rates from 25 to 600 kHz/s, joins neighboring pieces that
fit one line, and measures the rate from that line. Short pieces add up less
signal, so this finds only stronger chirps. Once it has found a rate, add it
to the list to follow that sounder with full sensitivity.

## How well it works

Measured on synthetic signals in white noise unless noted:

| | |
|---|---|
| Weakest chirp found at a listed rate | -14 dB SNR in 2,500 Hz (20 dB-Hz), over 1.3 MHz of sweep: 8 of 8 trials |
| Weakest found at an unlisted rate | tested at 4 dB SNR in 2,500 Hz (38 dB-Hz) |
| Time of passing, within the samples | within 5 ms |
| Unlisted sweep rate | within 0.5% |
| SNR figure | within 2 dB, from -9 to +21 dB |
| False chirps | none in 27 minutes of heavy synthetic interference: keyed and voice-like signals up to 30 dB over the noise, and static crashes |

None of this has been checked on the air yet.

**Processing.** On one core of a 2.1 GHz server without Apple's FFT library,
6 MS/s took about 35% of the core for the listed rates and 55% with the
search. Macs should need less. If the finder falls 20 seconds behind it
skips ahead; turn off the search for other rates on a slower Mac or at
20 MS/s.

## Limits

- **Clock.** Times are good to about 0.1 s live, set by the Mac's clock and
  the USB delay. That is plenty to tell sounders apart and far too coarse to
  give the path's delay: 1 ms is 300 km. Ionograms (delay against frequency)
  need a GPS time mark and are a later step.
- **Highest frequency.** A fade inside the capture could also be the end of
  the sounder's own sweep, or strong interference. The same frequency every
  time, day and night, points to the sweep's end.
- **Who is it?** The finder can't name a sounder. The schedule is the clue to
  look up.
- **Upward sweeps only**, and only ones that cross at least 200 kHz (six
  pieces, at least 100 kHz, for unlisted rates). Over-the-horizon radars sweep a
  few tens of kHz many times a second; use
  [Track Sweep](controls.md) for those. Many vertical ionosondes send coded
  pulses on stepped frequencies, not sweeps, and aren't found.
- **Schedules** are found when the interval is a whole number of minutes that
  divides the hour. Others are listed one chirp at a time.

## Files and privacy

Settings are in `chirp-finder.json` and the log (the newest 5,000 chirps) in
`chirp-log.json`, both in the app's Session folder, never the repository.
A live log's times are too coarse to place the station. If a later step adds
exact arrival times, those from several known sounders together would show
roughly where it is, and exports will have to leave them out.

## Where the code is

| Part | File |
|------|------|
| Spectrogram, whitening, stacking | `CDSPCore/dsp_chirp.cpp` |
| Finder, search linking, SNR | `SIGINTDetect/ChirpFinder.swift` |
| Schedules | `SIGINTDetect/ChirpSounders.swift` |
| Live search, log, recordings | `SIGINTUI/ChirpController.swift` |
| Menu and window | `SIGINTUI/ChirpViews.swift` |

The list of common rates comes from
[ZL1BPU's chirp sounding pages](https://www.qsl.net/zl1bpu/IONO/chirps.htm)
and the example configuration of
[chirpsounder2](https://pypi.org/project/ChirpSounder/). No code from either
is used.
