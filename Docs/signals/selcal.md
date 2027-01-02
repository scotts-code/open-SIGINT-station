<!-- types: selcal -->

# SELCAL, selective calling for aircraft

Two pairs of steady tones, one pair after the other, about a second each. It is a doorbell for one aircraft: the tones spell a four-character code, and only the aircraft set to that code rings its crew.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Shortwave: upper sideband with a full carrier (emission class H2B). VHF: amplitude modulation (AM) |
| Modulation | Dual-tone signaling: two audio tones at once, then two others |
| Tones | 32 possible, from 312.6 to 1,557.8 Hz. 16 of them were added in November 2022 |
| Timing | 1 s, a gap of 0.2 s, then 1 s. The rules allow 0.75 to 1.25 s and 0.1 to 0.3 s |
| Code | Four different characters in two pairs |
| Typical width | Up to about 1.6 kHz on shortwave, counting the carrier |
| Where | Air traffic voice channels: oceanic and remote areas on shortwave, and some VHF channels |

## How to spot it

1. **On the waterfall:** look for two short parallel lines, then two more at other spacings. On shortwave, a steady line to their left is the carrier, which starts just before the tones and ends just after.
2. **Zoomed in on time:** each pair lasts about a second, with a short gap between the pairs.
3. **What comes next:** often a voice. The voice has no carrier, so that line disappears.
4. **By ear, in USB or AM:** two musical chords, one after the other.
5. **To confirm it:** decode it. Or measure how far each tone is above the carrier: all four should be within a few hertz of a value in the table below.

![Simulated SELCAL call: a steady carrier with two pairs of tones above it, and the spectrum of each pair with its two tones labeled](../../App/Assets.xcassets/SignalCatalog/signal-selcal.imageset/signal-selcal.png)

*A simulated call with tones picked at random, not a recording. Time runs upward.*

## Why it looks that way

**Two tones at once are hard to imitate.** Speech and static rarely hold two exact tones for a full second. Asking for two pairs in a row makes a false alarm rarer still.

**The carrier is there for the receiver.** In single sideband, a receiver tuned slightly off shifts every tone. With the carrier present, the decoder gets the exact tones back.

**The tones are evenly spread, by ratio.** In the original set, each tone is about 11 percent higher than the one before. The newer tones sit in the gaps between them, so neighbors are now only about 5 percent apart.

| Tone | Hz | Tone | Hz | Tone | Hz | Tone | Hz |
|---|---|---|---|---|---|---|---|
| A | 312.6 | J | 716.1 | T | 329.2 | 2 | 754.2 |
| B | 346.7 | K | 794.3 | U | 365.2 | 3 | 836.6 |
| C | 384.6 | L | 881.0 | V | 405.0 | 4 | 927.9 |
| D | 426.6 | M | 977.2 | W | 449.3 | 5 | 1,029.2 |
| E | 473.2 | P | 1,083.9 | X | 498.3 | 6 | 1,141.6 |
| F | 524.8 | Q | 1,202.3 | Y | 552.7 | 7 | 1,266.2 |
| G | 582.1 | R | 1,333.5 | Z | 613.1 | 8 | 1,404.4 |
| H | 645.7 | S | 1,479.1 | 1 | 680.0 | 9 | 1,557.8 |

The left half is the original set, the right half the newer one. I, N and O are not used. Within a pair, the character that comes first in the order A to S, T to Z, 1 to 9 is written first, and no character appears twice.

**More tones mean more codes.** Sixteen tones give 10,920 codes. Thirty-two give 215,760, by our arithmetic.

## Easily confused with

| Signal | How to tell it from SELCAL |
|---|---|
| Telephone keypad tones (DTMF) | Also two tones at once, but the lower is 697 to 941 Hz and the higher at least 1,209 Hz, and they are usually much shorter |
| Two-tone paging on VHF and UHF | One tone at a time, not two |
| Marine digital selective calling (DSC) | Rapid switching between two tones 170 Hz apart, on marine channels |
| HFDL, aircraft data on shortwave | A solid block about 2.4 kHz wide, not separate lines |

## What it is used for

Long flights over oceans use shortwave, which is noisy and tiring to listen to. With SELCAL, a crew can turn the speaker down and wait for a chime and a light.

A code does not name one aircraft for certain. Codes belong to operators, and older ones are shared, so crews also check that the voice says their flight. The larger tone set was added to end that sharing.

## Try it in the app

1. Tune so that the capture covers a shortwave air route band, such as 8.815 to 8.965 MHz.
2. Turn on **Decode > Live SELCAL Aircraft Calls**. It watches every channel of that band at once, and lists each code a few seconds after the call.
3. To read one call by hand, ⇧-drag a box around the carrier and both pairs, then choose **Decode > Decode Selection > SELCAL (Aircraft Calls)**. **Decode > Decode Recording…** reads a saved file.
4. To check a code yourself, **Inspect** the box. Read the frequency of the carrier and of each tone, subtract the carrier, and look the differences up in the table.

The decoder needs the carrier. The code names an aircraft only in a registry, which the app does not have.

## Reference note

- [ICAO working paper on Amendment 91 to Annex 10, Volume III](https://www.icao.int/sites/default/files/APAC/Meetings/2022/2022%20ACSICG-9/3-Working%20Papers/WP15_ICAO-AI.10-Amendment-91-to-Annex-10-Volume-III-on-Selective-Calling-Codes.pdf): all 32 tones, the timing and the 2022 date.
- [ASRI, How SELCAL Works](https://asri.aero/?p=1308): the same tones, and the rules for writing a code. ASRI assigns the codes.
- [SKYbrary, Selective Calling System](https://skybrary.aero/articles/selective-calling-system-selcal): how crews use it, and shared codes.
- [Signal Identification Wiki, ICAO Selcal](https://sigidwiki.com/wiki/ICAO_Selcal): full carrier for the call, no carrier for the voice. The emission class comes from a national copy of the ICAO rules.
- The reasons for two tones and the carrier, the sound and the look-alikes are general knowledge.
