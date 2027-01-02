<!-- types: adsb, adsb-mode-s -->

# ADS-B, aircraft positions

Tiny flashes at 1090 MHz, each about a tenth of a millisecond long, hundreds of them a second near a busy airport. Aircraft use them to say who and where they are. The name stands for Automatic Dependent Surveillance–Broadcast.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct |
| Modulation | Pulse position modulation (PPM): the carrier is switched on and off, and the moment of each pulse is the data |
| Speed | 1 million bits per second |
| Bit coding | Each bit is one pulse: in the first half of its microsecond for 1, in the second half for 0. A 24-bit check guards the message |
| Member | Mode S extended squitter: a longer message that the aircraft's transponder sends unasked |
| Typical width | About 2 MHz for the main part, with weaker parts beside it |
| Burst length | 120 µs, or 64 µs for the short replies |
| Where | 1090 MHz worldwide |

## How to spot it

1. **On the waterfall:** look for thin flat dashes across about 2 MHz, all centered on 1090 MHz. An ordinary waterfall line lasts longer than a message, so the dashes often look like speckle.
2. **They come at random times** and at many strengths, because every aircraft sends on its own.
3. **Zoomed in on time:** each dash starts with four pulses in a fixed pattern, and then a dense row of pulses follows.
4. **By ear, in AM:** a dry crackle that grows with the traffic.
5. **To confirm it:** decode it. The check at the end of each message makes a false match very unlikely.

![Simulated bursts: flat dashes at 1090 MHz on a waterfall, and the start of one message with its four-pulse preamble and the first eight bits](../../App/Assets.xcassets/SignalCatalog/signal-adsb.imageset/signal-adsb.png)

*Simulated with made-up bits, not a recording. Time runs upward in the left picture.*

## Why it looks that way

**It is wide because it is fast.** A pulse of half a microsecond needs about 2 MHz. That is also why a receiver needs a high sample rate here.

**The four pulses say "start here".** They come at 0, 1, 3.5 and 4.5 µs, a pattern that the data can't easily imitate. The receiver sets its clock by them.

**Every bit has a pulse.** A 1 and a 0 carry the same energy and differ only in timing. So the receiver compares two halves of a microsecond, and needs no fixed level to tell on from off.

**Messages collide.** Nobody waits for a turn. A short message makes a collision less likely, and a lost position is soon replaced: an aircraft in flight sends its position twice a second.

**What a message holds.**

| Part | Bits |
|---|---|
| Kind of message | 5 |
| Abilities of the transponder | 3 |
| Aircraft address | 24 |
| The content: position, speed, flight number or other | 56 |
| Check | 24 |

## Easily confused with

| Signal | How to tell it from ADS-B |
|---|---|
| Mode S replies | The same pulses at the same frequency, sent when a radar asks. The short ones last 64 µs. They carry no position |
| Older transponder replies (Mode A and C) | Also at 1090 MHz, but only about 20 µs long and without the four-pulse start |
| DME and TACAN navigation | Pairs of pulses on many channels from 962 to 1213 MHz, mostly away from 1090 |
| UAT | A different aircraft signal at 978 MHz, used by many small US aircraft |

## What it is used for

Air traffic control uses it beside radar, and other aircraft use it to see traffic around them. Most controlled airspace in the US requires it. Because it is not encrypted, hobby receivers feed the well-known flight maps.

It travels in a straight line. From the ground you hear high aircraft far away, and low ones only nearby.

## Try it in the app

1. Tune to 1090 MHz with a sample rate of 5 MS/s or more. At 2 MS/s most messages are lost.
2. Turn on **Decode > Live ADS-B Aircraft**. The Decoders window lists one row for each aircraft.
3. To see a single message, ⇧-drag a box around a few dashes, choose **Inspect**, and zoom in on time.

## Reference note

- [J. Sun, The 1090 Megahertz Riddle](https://mode-s.org/1090mhz/content/ads-b/1-basics.html): the parts of a message and how often it is sent.
- [Receivers for aircraft signals, arXiv 1802.07016](https://arxiv.org/pdf/1802.07016): the modulation, speed and lengths.
- [FAA, Ins and Outs of ADS-B](https://www.faa.gov/air_traffic/technology/equipadsb/capabilities/ins_outs): what it is for, and where it is required.
- The times of the four pulses, the sound, the range and the look-alikes are general knowledge.
