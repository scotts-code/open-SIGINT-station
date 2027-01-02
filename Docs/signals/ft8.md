<!-- types: ft8 -->

# FT8

Many thin, wavy lines side by side, all starting and stopping together every 15 seconds. FT8 lets hams make contacts with signals far too weak for voice.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Single sideband (SSB), upper sideband |
| Modulation | Gaussian frequency shift keying (GFSK), 8 tones: one tone at a time, with the steps between them smoothed |
| Numbers | Tones 6.25 Hz apart, each lasting 0.16 s |
| Bit coding | 3 bits per tone, with strong error correction (LDPC) |
| Member | FT8 |
| Typical width | About 50 Hz per signal |
| Burst length | 12.64 s, in slots of 15 s |
| Where | 1.840, 3.573, 7.074, 10.136, 14.074, 18.100, 21.074, 24.915, 28.074 and 50.313 MHz; signals sit in the 3 kHz above |

## How to spot it

1. **On the waterfall:** look for a cluster of narrow lines within about 3 kHz. They all stop together for about two seconds, then start again.
2. **Check the clock:** transmissions start just after 0, 15, 30 and 45 seconds past the minute.
3. **Zoomed in:** each line is a staircase that hops among eight levels.
4. **By ear, in USB:** a chorus of soft, warbling tones that stops and starts every 15 seconds.
5. **To confirm it:** decode it. Each message has a 14-bit check.

![Simulated FT8 band: many narrow lines that start and stop together in 15 second slots, and a close-up of one signal hopping among eight tones](../../App/Assets.xcassets/SignalCatalog/signal-ft8.imageset/signal-ft8.png)

*A simulated band, not a recording. Time runs upward.*

## Why it looks that way

**The slots come from a shared clock.** Every station sets its computer's clock, and every transmission starts on a quarter minute. Stations in contact take turns, so one line may appear only in every second slot.

**The staircase is the message.** Each step is one of eight tones, which carries three bits. A whole transmission is 79 steps.

**Some steps are always the same.** The same pattern of seven tones comes at the start, in the middle and at the end. The receiver searches for it to find each signal's exact time and frequency. That is 21 of the 79 steps.

**It works far below the noise you hear.** A message is only 77 bits, spread over nearly 13 seconds, with more bits spent on error correction than on the message. The published limit is about −21 dB, measured against the noise in 2,500 Hz.

## Easily confused with

| Signal | How to tell it from FT8 |
|---|---|
| FT4 | Slots of 7.5 s, and about 83 Hz wide with 4 tones |
| WSPR | Far narrower, about 6 Hz, and lasts almost 2 minutes from an even minute |
| JS8 | Built from FT8, with its normal speed in the same 15 s slots. The frequency and a decode tell them apart |
| PSK31 | One steady ribbon about as narrow, with no shared start times |
| RTTY | Two fixed tracks, usually 170 Hz apart |

## What it is used for

An FT8 contact is a fixed exchange: call signs, a location square, a signal report and a goodbye. It takes about a minute and a half. Because it gets through when voice can't, its lines are also a quick sign that a band is open.

FT8 was introduced in July 2017 with the WSJT-X program. It was developed by Steve Franke, K9AN, and Joe Taylor, K1JT.

## Try it in the app

1. Tune to 14.074 MHz by day, or 7.074 MHz by night.
2. Turn on **Decode > Live FT8**. Messages appear at the end of each slot.

## Reference note

- [The FT4 and FT8 Communication Protocols, QEX](https://downloads.hamradiodeluxe.com/FT4_FT8_QEX.pdf): tones, timing, the sync pattern, message size, error correction, the weak-signal limit, and the FT4 and WSPR comparison.
- The frequencies come from the app's signal library.
- The sound, the day and night advice, and the JS8, PSK31 and RTTY rows come from general knowledge. They are not taken from a source.
