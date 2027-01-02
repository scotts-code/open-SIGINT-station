<!-- types: chirp-sounder -->

# Chirp sounder

One thin line that climbs steadily across the whole shortwave range, taking minutes to do it. It is an ionosonde: a transmitter that tests which frequencies the ionosphere reflects. The ROTHR radar runs a pair of them, with a pattern of its own.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct |
| Modulation | Linear chirp: one carrier whose frequency rises steadily |
| Sweep rate | Usually 100 kHz per second, which is 10 s per MHz |
| Range | Much of 3 to 30 MHz |
| Repeats | Every 5 to 30 minutes, on a fixed schedule |
| Width at any moment | Very narrow: the line is a moving carrier |
| The ROTHR pair | One covers 2 to 20 MHz, the other 5 to 28 MHz. Both start together every 12 minutes |

## How to spot it

1. **On the waterfall:** look for a thin slanted line that never turns back. With 2 MHz on screen, it crosses in about 20 seconds.
2. **Check the slope:** 1 MHz should take 10 seconds.
3. **Look for a second line:** the ROTHR pair draws two, with slightly different slopes. The second takes about 12.2 seconds per MHz.
4. **Zoomed in on time:** an ordinary sounder stays one unbroken line. The second ROTHR line breaks into 20 kHz pieces with short pauses between them.
5. **By ear, in SSB:** a very short chirp or click as it passes. It crosses a 3 kHz filter in 30 ms.
6. **To confirm it:** wait for the next one. The same frequency should be crossed again after the same number of minutes: 12 for the ROTHR pair. The signal carries no name, so the schedule is the best evidence.

![Simulated sweeps: two rising lines with different slopes that cross near 18.5 MHz, and a close-up where one line is unbroken and the other is made of 20 kHz pieces](../../App/Assets.xcassets/SignalCatalog/signal-chirp-sounder.imageset/signal-chirp-sounder.png)

*Simulated from the published ROTHR timing, not a recording. The left picture leaves out the skipped frequencies. Time runs upward.*

## Why it looks that way

**It asks one question at every frequency.** The ionosphere reflects some frequencies and lets others through to space. Sweeping across all of them, and listening far away, shows which ones work right now.

**It is thin because it is slow.** At any moment it is a single carrier. Spreading the test over minutes lets a modest transmitter do the job.

**It fades out at the top.** Above the highest usable frequency, the signal no longer comes back down where you are. The place where the line disappears tells you about the path, unless the sweep simply ended there.

**The second ROTHR line is slower because it pauses.** Each piece climbs at the usual 100 kHz per second. The pauses stretch the whole sweep.

| One 100 kHz step of the second ROTHR sweep | Value |
|---|---|
| Pieces | 5, each 20 kHz apart |
| Length of each piece | 187 to 192 ms |
| Pause between pieces | About 40 ms |
| Longer pause, once per step | About 100 ms |
| Whole step | 1,220 ms |

**It leaves gaps on purpose.** That sweep skips the WWV frequencies, a search and rescue channel near 5.68 MHz, a radio astronomy band near 25.6 MHz, and several others. It also waits an extra half second at 7.9, 11.9 and 17.8 MHz.

**The two lines cross.** The upper sweep starts 3 MHz higher but climbs more slowly overall, so the other catches it near 18.5 MHz, a little under three minutes after the start. This is our arithmetic.

## Easily confused with

| Signal | How to tell it from a chirp sounder |
|---|---|
| [ROTHR radar bursts](rothr-oth.md) | The same system, but a different signal: a block about 8 kHz wide that stays on one frequency |
| Pulsed ionosondes | They hop upward in short pulses instead of drawing a line |
| A drifting carrier | It wanders, and rarely keeps a straight slope for a whole minute |
| [Power-supply noise](led-light-noise.md) | Several evenly spaced lines drift together, slowly |

## What it is used for

Operators of long-distance radio links and over-the-horizon radars use sounders to choose a working frequency. Listeners can use them too: a sounder you can hear shows that the path from it is open. ROTHR's transmitter sites each have two.

## Try it in the app

1. Tune anywhere from 3 to 30 MHz with a wide capture, such as 6 MS/s, and leave the tuning alone.
2. Turn on **Analysis > Chirp Finder > Listen for Chirps**, then open **Chirp Finder Window…**.
3. Wait for a second chirp. The **Repeats** column then shows the schedule.

The finder looks for unbroken lines, so it may miss the second ROTHR line or show it in parts.

## Reference note

- [HF radars, by David L. Wilson (UDXF)](https://www.udxf.nl/HF-radars.pdf): everything about the ROTHR pair. This is one listener's work, not an official source.
- [ZL1BPU, Chirp Sounding](https://www.qsl.net/zl1bpu/IONO/chirps.htm): the usual sweep rate, range and repeat times.
- The advice on pulsed ionosondes, drifting carriers and sound is general knowledge.
