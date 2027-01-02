<!-- types: radiosonde-rs41, radiosonde-dfm, radiosonde -->

# Weather balloon (radiosonde)

A narrow signal near 400 to 406 MHz that either blinks once a second or stays on without a break, for about two hours. It comes from a radiosonde, the small instrument that hangs below a weather balloon.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct |
| Modulation | Gaussian frequency shift keying (GFSK), 2 tones |
| Numbers | RS41: 4,800 bits per second. DFM-17: 1,250 bits per second |
| Bit coding | RS41: scrambled, with Reed-Solomon error correction. DFM-17: Manchester, which sends each bit as a pair of opposite halves |
| Member | Vaisala RS41, Graw DFM-17 and other makes |
| Typical width | Under 12 kHz for the DFM-17 |
| Burst length | RS41: about 0.6 s, once a second. DFM-17: continuous |
| Where | 400 to 406 MHz |

## How to spot it

1. **Check the clock:** US stations launch up to an hour before 00:00 and 12:00 UTC. Look from about 11:00 and 23:00 UTC onward.
2. **On the waterfall:** look for a narrow signal that blinks once a second (RS41), or a steady band (DFM-17).
3. **Zoomed in on time:** each RS41 blink starts with a short, regular lead-in, then turns into noise-like data.
4. **Over an hour:** it often grows stronger as the balloon climbs into view, then fades after the balloon bursts and falls.
5. **To confirm it:** decode it. The data holds the instrument's serial number, position and height, and a check that the data is right.

![Simulated weather balloon signals: one that blinks once a second and one that is steady, and the spectrum of both](../../App/Assets.xcassets/SignalCatalog/signal-weather-balloon.imageset/signal-weather-balloon.png)

*Two simulated signals, not recordings. Time runs upward.*

## Why it looks that way

**The blink is one report.** An RS41 measures, sends a report, and rests until the next second. The DFM-17 sends more slowly and never rests.

**The lead-in helps the receiver lock on.** An RS41 burst starts with 320 alternating bits, which take 67 ms. The 320 bytes that follow take 533 ms. Together they make the 0.6 s blink.

**You can hear it from far away.** The transmitter is weak: the US limit quoted by the Weather Service is 300 mW. But the balloon climbs above 35 km, so little stands between it and you.

**The DFM-17 shows two humps.** Manchester coding always changes level in the middle of a bit, which moves energy away from the center.

## Easily confused with

| Signal | How to tell it from a weather balloon |
|---|---|
| Satellite downlinks near 401 MHz | The frequency slides over a pass of 10 to 15 minutes. A balloon stays close to its frequency for two hours |
| Short data bursts from remote sensors | They come at long or uneven intervals, not every second |
| Digital voice radio | Follows a conversation, with starts and stops, and usually uses other bands |
| A local noise line | On all day, with no connection to launch times |

## What it is used for

Radiosondes measure pressure, temperature and humidity as they rise, and their GPS drift gives the wind. Forecast models depend on them. The US Weather Service flies from 92 stations, and more than 800 stations take part worldwide. A flight lasts more than two hours and can drift more than 300 km.

In a September 2025 list, 45 Weather Service sites flew the DFM-17 and 44 flew a version of the RS41.

## Try it in the app

1. Tune to 403 MHz with a span of several megahertz, at about 11:30 or 23:30 UTC.
2. ⇧-drag a box around a narrow signal and choose **Inspect**.
3. Press **Find Repeats**. A repeat of one second points to an RS41.

## Reference note

- [National Weather Service radiosonde fact sheet](https://www.weather.gov/upperair/factsheet): launch times, stations, band, power, height, drift and what is measured.
- [RS41 decoding notes, by bazjo](https://github.com/bazjo/RS41_Decoding): speed, lead-in, report length, scrambling and error correction. This is independent work, not from the maker.
- [DFM-17 data sheet](https://www.weather.gov/media/upperair/Documents/DB-DFM-17-EN_V01.06.pdf): modulation, speed and width.
- [Weather Service list of radiosonde types, September 2025](https://www.weather.gov/media/upperair/Documents/Upper%20Air%20Sites%20Ground%20Equipment%20and%20Radiosonde%20Types%20(09-25).pdf): how many sites fly each type.
- The DFM-17's Manchester coding and steady signal come from the project's work on a decoder, not from its data sheet. The comparison table and the advice on strength come from general knowledge.
