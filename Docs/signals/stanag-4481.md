<!-- types: stanag-4481 -->

# Navy fleet broadcast, STANAG 4481

Two thin lines 850 Hz apart on shortwave that never pause. It is a one-way broadcast from shore to ships, sent by the US Navy and others. Its messages are encrypted, so there is nothing to read, but the signal itself can be recognized.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct |
| Modulation | Frequency shift keying (FSK), 2 tones: the transmitter switches between two frequencies and is always on one of them |
| Shift | 850 Hz. 2,000 Hz was also noted in 2021 |
| Speed | Usually 50 or 75 baud. The standard has faster rates too |
| Bit coding | Encrypted. US Navy signals at 50 baud are listed with the KW-46 system, and most at 75 baud with KG-84 |
| Member | STANAG 4481, a NATO standard for naval broadcasts |
| Typical width | About 1 kHz |
| Burst length | Continuous |
| Where | Fixed channels, listed from about 2.8 to 23 MHz. Some are used only at times, and the lists change |

## How to spot it

1. **On the waterfall:** look for two thin parallel lines 850 Hz apart, with no gaps for minutes or hours.
2. **Watch them fade:** each line fades on its own, so they can look like two unrelated signals. Check that they share the same start, stop and spacing.
3. **Zoomed in on time:** the lines turn into a checkerboard. When one tone is on, the other is off.
4. **By ear, in SSB:** a fast, steady warble between two pitches, without a rhythm.
5. **Try an RTTY decoder:** it finds two tones and no readable text.
6. **To confirm it:** compare the frequency, speed and shift with a published list. The bit pattern below is stronger evidence, but takes other software.

![Simulated signal: two lines 850 Hz apart that fade separately, and a close-up where only one of the two tones is on at any moment](../../App/Assets.xcassets/SignalCatalog/signal-stanag-4481.imageset/signal-stanag-4481.png)

*Simulated at 75 baud with random bits, not a recording. Time runs upward.*

## Why it looks that way

**It never stops, on purpose.** Ships listen without answering, because a reply would reveal where they are. A constant signal keeps every receiver in step. It also hides when there is real traffic.

**The tones are far apart so that fading rarely takes both.** Shortwave arrives over several paths that add up or cancel, differently at each frequency. With 850 Hz between the tones, one often survives while the other fades, and one tone is enough to tell the bits.

**It is slow so that it gets through.** At 50 baud each bit lasts 20 ms, much longer than the few milliseconds of echo that shortwave adds.

**One bit in seven is not encrypted.** With KW-46, every seventh bit follows a fixed, published sequence that keeps the two ends in step. It is made by a shift register described as x^31 + x^3 + 1. Finding that sequence identifies the system. It says nothing about the message in the other six bits.

**Some signals run at two speeds at once.** One listener found 50 baud data sent on a 75 baud clock, where each pair of bits becomes a group of three. The explanation is the listener's own, and is marked as tentative.

## Easily confused with

| Signal | How to tell it from the fleet broadcast |
|---|---|
| RTTY (radioteletype) | Gives readable text. Amateur stations use a 170 Hz shift; weather services often use 450 or 850 Hz |
| French Navy broadcast | The same 50 baud and 850 Hz shift. Its frame markers follow other sequences, so it takes bit analysis to tell |
| STANAG 4285 | One solid block about 3 kHz wide, not two lines |
| Two separate carriers | Both stay on when zoomed in on time |

## What it is used for

Navies send orders, weather and news to ships at sea this way, as a backup and complement to satellites. Published lists name US Navy transmitters in Maryland, California, Hawaii, Puerto Rico, Guam and Diego Garcia.

## Try it in the app

1. ⇧-drag a box around both lines and choose **Inspect**. Zoom in on time until you see the two tones take turns.
2. Read the distance between the lines. It should be 850 Hz.
3. Choose **Decode > Decode Selection**, then RTTY. The app should say that it finds two tones but no text.

The app does not identify this signal by itself, and it does not decode the messages.

## Reference note

- [Signal Identification Wiki, STANAG 4481](https://www.sigidwiki.com/wiki/STANAG_4481): purpose, shift and the standard's speeds.
- [i56578-swl, NATO 4481F list](https://i56578-swl.blogspot.com/p/nato-4481f-brassmrl.html): stations, speeds, encryption systems, the 2,000 Hz shift and the French markers.
- [i56578-swl, on 50 baud signals](https://i56578-swl.blogspot.com/2018/05/exploring-fsk-50bd850-transmissions-for.html) and [on 50 baud data at 75 baud](https://i56578-swl.blogspot.com/p/75bd-actual-50bd-4481f.html): the seventh bit and the mixed speed.
- [Milcom Monitoring Post, December 2018](https://mt-milcom.blogspot.com/2018/12/us-navy-stanag-4481-encrypted-fsk.html): transmitter sites and frequencies.
- These are listeners' findings, not official sources. The reasons for the constant signal, wide shift and low speed, the sound and the other look-alikes are general knowledge.
