<!-- types: rothr-oth, rothr -->

# ROTHR over-the-horizon radar

A faint block about 8 kHz wide that lasts one to a few seconds on shortwave, often in pairs. Zoomed in, the block is a stack of identical rising sweeps. ROTHR is the US Navy's Relocatable Over-the-Horizon Radar, also called AN/TPS-71.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct |
| Modulation | Linear chirp, known in radar as frequency-modulated continuous wave (FMCW): the frequency slides steadily, then starts over |
| Sweep width | Usually 8 kHz; 4, 16, 50 and 100 kHz are also listed |
| Sweep length | 24, 32, 38.4 or 48 ms are listed |
| Sweeps in a burst | 32, 64 or 128 |
| Burst length | About 1 to 3 s |
| Pause between bursts | 234 to 235 ms |
| Where | 5 to 28 MHz, changing with conditions |

## How to spot it

1. **On the waterfall:** look for a faint block with straight sides, about 8 kHz wide. A second block may follow on the same frequency.
2. **Just before it:** sometimes three tones sit on the block's center: short, short, long.
3. **Zoomed in on time:** the block turns into slanted lines, all rising, with no gap between them.
4. **With Find Repeats:** read the length of one sweep. This works even when the signal is weaker than the noise.
5. **Check the timing:** every sweep length in the published table is a whole multiple of 0.8 ms. Radar carries no message to decode, so a good match makes ROTHR likely, not certain.
6. **By ear, in SSB:** a low, rapid buzz at the sweep rate, about 20 to 40 per second.

![Simulated radar burst: short, short and long lead-in tones, then an 8 kHz wide block that turns into rising slanted sweeps when zoomed in time](../../App/Assets.xcassets/SignalCatalog/signal-rothr-oth.imageset/signal-rothr-oth.png)

*A simulated burst using the published timing, not a recording. Real ones are often much weaker. Time runs upward.*

## Why it looks that way

**It bounces off the sky.** Shortwave reflects from the ionosphere, so the radar sees far beyond the horizon. The published coverage is 500 to 1,600 nautical miles. The radar changes frequency as the ionosphere changes, so it has no fixed spot on the dial.

**It sweeps to measure distance.** An echo arrives late, when the sweep has already moved on. The frequency difference gives the delay, and the delay gives the distance.

**It repeats to measure speed.** A moving target shifts the echo a little from one sweep to the next. Comparing many sweeps shows that shift, and it separates aircraft from the much stronger echo of the sea.

**The timing hints at the job.** Take one pattern from the published table, near 7.8 MHz: 64 sweeps of 38.4 ms, 8 kHz wide.

| What the radar gets | Value |
|---|---|
| Distance detail | About 19 km |
| Distance before echoes overlap | About 5,800 km |
| Speed detail | About 28 km/h |
| Fastest speed without confusion | About 900 km/h, toward or away |

That suits aircraft better than ships. This is our arithmetic, and it treats the transmitter and receiver as being in one place. ROTHR actually keeps them apart.

## Easily confused with

| Signal | How to tell it from ROTHR |
|---|---|
| JORN (Australia) | The closest look-alike: also sweeps in bursts. It uses one lead-in tone, not three, and its sweep rates vary more |
| PLUTO II (Cyprus) | Wider: 20 or 40 kHz, at 50, 25 or 12.5 sweeps per second |
| 29B6 Kontayner (Russia) | Pulses with gaps between them, often 40 per second and about 14 kHz wide |
| [Chirp sounder](chirp-sounder.md) | One sweep that crosses many megahertz over minutes. ROTHR runs two of its own |
| A steady carrier or [power-supply line](led-light-noise.md) | It also repeats perfectly, so Find Repeats can pick it up. It has no slant when zoomed in |

## What it is used for

ROTHR was designed to warn naval battle groups of distant threats. It now watches for drug trafficking by air and sea across the Caribbean and the southern approaches to the US. Transmitters are in Virginia, Texas and Puerto Rico. In March 2026 the Navy [extended its support contract](https://armyrecognition.com/news/army-news/2026/u-s-navy-extends-rothr-long-range-radar-to-2031-with-212m-raytheon-sustainment-contract) into 2031.

## Try it in the app

1. ⇧-drag a box around the block and choose **Inspect**.
2. Press **Find Repeats**. Read **One repeat** and **Repeats**, then compare the length with the values above.

## Reference note

- [HF radars, by David L. Wilson (UDXF)](https://www.udxf.nl/HF-radars.pdf): sweep lengths, counts, pauses, lead-in tones and sites. This is one listener's work, not an official source.
- [Signal Identification Wiki, ROTHR](https://www.sigidwiki.com/wiki/Relocatable_Over-the-Horizon_Radar_(ROTHR)): widths, bursts in pairs, and the JORN comparison.
- [Federation of American Scientists, AN/TPS-71](https://nuke.fas.org/guide/usa/airdef/an-tps-71.htm): purpose, frequency range and coverage.
- The PLUTO II and Kontayner figures come from the app's signal library, which cites the same wiki. The sound is worked out from the sweep rate.
