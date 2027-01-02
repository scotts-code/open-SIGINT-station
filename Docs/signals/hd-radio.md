<!-- types: hdradio -->

# HD Radio on FM

An ordinary FM station with two flat, steady strips, one on each side. The strips are a digital copy of the program, often with extra channels. HD Radio is a brand name; the technical name is in-band on-channel (IBOC).

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct, on both sides of an analog FM station |
| Modulation | Orthogonal frequency division multiplexing (OFDM): hundreds of slow carriers side by side |
| Carrier spacing | 363.4 Hz |
| Symbol length | 2.9 ms |
| Where the strips sit | 129 to 198 kHz above and below the station's center. An extended form reaches inward to about 102 kHz |
| Strength | The digital part has 1 to 10 percent of the analog power |
| Typical width | About 400 kHz in all |
| Burst length | Continuous |
| Where | 88 to 108 MHz, mainly in North America |

## How to spot it

1. **On the waterfall:** the middle of an FM station swells and shrinks with the sound. The strips beside it never change.
2. **In the spectrum:** look for two flat shoulders with steep edges, at the same distance on both sides. Average the spectrum to see them better.
3. **They may differ in strength.** A station can make one side up to 10 dB weaker, to protect a neighbor.
4. **By ear:** tuned to a strip, you hear only a hiss. Analog FM sounds as usual.
5. **To confirm it:** decode it. The station's name and programs appear after a few seconds.

![Simulated HD Radio station: analog FM that swells in the middle of the waterfall with steady digital strips beside it, and the average spectrum with two flat shoulders from 129 to 198 kHz](../../App/Assets.xcassets/SignalCatalog/signal-hd-radio.imageset/signal-hd-radio.png)

*A simulated station with 1 percent digital power, not a recording. Time runs upward.*

## Why it looks that way

**It had to fit around what was there.** Old radios must go on working, so the analog signal stays in the middle and the digital part uses the edges of the channel.

**It is flat because it is many carriers at once.** Each carries a little of the data, all at the same strength. Together they look like a strip of noise with sharp sides.

**Slow carriers survive echoes.** FM signals bounce off hills and buildings. An echo arrives some microseconds late, which is nothing beside a symbol of 2.9 ms.

**Each side can stand in for the other.** They carry largely the same information, so the program survives when a strong neighbor covers one side.

**The sound can switch without a gap.** The station delays its analog sound by several seconds to match the digital. When the digital signal drops out, the radio fades over to analog. That works only for the main program: the extra channels have no analog copy, and go silent.

## Easily confused with

| Signal | How to tell it from HD Radio |
|---|---|
| A neighbor station on the next channel | It swells with its own sound, and sits 200 kHz away on one side only |
| Stereo, text and other FM extras | They are inside the analog signal, within about 100 kHz of the center |
| A station too strong for the receiver | False strips change when you lower the gain by 10 dB. Real ones only get weaker with the station |
| DAB digital radio | One flat block 1.5 MHz wide near 174 to 240 MHz, used in Europe and elsewhere |

## What it is used for

Stations use it for clearer sound, and for extra programs, called HD2, HD3 and so on. Titles, station logos and traffic data travel with it. AM stations have their own form of it.

## Try it in the app

1. Tune to a strong FM station with at least 1 MHz on screen, and look for the two strips.
2. Turn on **Listen** and tune it to the station.
3. Turn on **Decode > Live HD Radio**. The first time, the app explains how to install nrsc5, the separate program that decodes it.
4. Choose a program in the Decoders window.

## Reference note

- [NRSC-5, FM air interface](https://www.nrscstandards.org/standards-and-guidelines/documents/archive/nrsc-5-c/1011sg.pdf): carrier spacing, symbol length and the edges of the strips.
- [NRSC-5, FM transmission](https://www.nrscstandards.org/standards-and-guidelines/documents/archive/nrsc-5-d/reference-docs/1026s.pdf): the digital power and uneven sides.
- [HD Radio, FM waveforms](https://hdradio.com/wp-content/uploads/2018/07/waveforms_fm5.pdf): the delayed analog sound and why it is there.
- [HowStuffWorks, How HD Radio Works](https://electronics.howstuffworks.com/hd-radio.htm): extra programs and text.
- The explanations of echoes, the sound and the look-alikes are general knowledge.
