<!-- types: ax25-packet -->

# Packet radio, 1,200 baud

A short, solid FM burst with evenly spaced spikes in its spectrum. Hams use it to send data between computers, and [APRS](aprs.md) is built on it.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Narrowband FM |
| Modulation | Audio frequency shift keying (AFSK), 2 tones: the data switches between two audio tones, and FM carries them |
| Numbers | 1,200 and 2,200 Hz audio tones, 1,200 bits per second |
| Bit coding | NRZI: a 0 switches tone, a 1 stays put |
| Member | AX.25 packet |
| Typical width | About 8 to 12 kHz, depending on how hard the transmitter drives the FM |
| Burst length | From under a second to a few seconds |
| Where (US) | 145.01, 145.03, 145.05, 145.07 and 145.09 MHz; APRS on 144.390 MHz |

## How to spot it

1. **On the waterfall:** look for a solid bar that starts and stops cleanly. Voice has ragged gaps, and packet doesn't.
2. **In the inspector's spectrum:** look for a row of spikes about 1.2 kHz apart, matched on both sides of the center.
3. **With Find Repeats:** the start of the burst repeats every 40 ms, then the repeating stops.
4. **By ear, in FM:** a harsh, raspy burst, like an old telephone modem.
5. **To confirm it:** decode it. Each packet ends with a 16-bit check, so a clean decode is close to proof.

![Simulated packet burst: a solid bar on the waterfall with a repeating lead-in, and a spectrum with evenly spaced spikes](../../App/Assets.xcassets/SignalCatalog/signal-ax25-packet.imageset/signal-ax25-packet.png)

*A simulated packet, not a recording. Time runs upward. The dotted lines are 1.2 kHz apart.*

## Why it looks that way

**The spikes come from the tones.** A steady tone on an FM transmitter makes lines on both sides of the carrier, spaced by the tone's frequency. The 1,200 Hz tone puts lines at 1.2 and 2.4 kHz. The 2,200 Hz tone adds lines at 2.2 kHz, which nearly land on the 2.4 kHz ones.

**The repeating start is the lead-in.** A packet station sends the same 8-bit pattern, 01111110, over and over while its transmitter settles and the receiver locks on. The pattern is called a flag. At 1,200 bits per second, one flag lasts 6.67 ms.

**The 40 ms is six flags, for a neat reason.** The bits repeat every flag, but the tones don't finish a whole number of cycles in that time. One flag holds 8⅚ or 13⅚ cycles, depending on which tone it rests on. Only after six flags does everything line up again: 6 × 6.67 = 40 ms. A simulated lead-in confirmed it, with a perfect match at 40 ms and at no shorter multiple of a flag.

**The flag can't appear inside a message.** The sender adds a 0 after any five 1s in a row, and the receiver takes it out again. Six 1s together therefore always means a flag.

## Easily confused with

| Signal | How to tell it from packet |
|---|---|
| [APRS](aprs.md) | The same signal on the air. Only the content and the usual frequency differ |
| A plain 1,200 Hz tone on FM | Same spike spacing, but it has no lead-in that ends, and it won't decode |
| FM voice | Width and strength change with the speech, with no fixed spikes |
| Digital voice (D-STAR, DMR, P25) | A smooth hump without tone spikes, and usually on for longer |
| 9,600 baud packet | Sent directly rather than as audio tones, so it has no spikes |

## What it is used for

Packet carries keyboard chat, bulletin boards, position reports and email. Winlink gateways pass email between radio and the internet. Relay stations, called digipeaters, repeat packets to reach farther.

Amateur packet [began in Montreal in 1978](https://en.wikipedia.org/wiki/Packet_radio), and US hams were allowed to send ASCII in 1980. Call signs travel in every packet, in plain text, so a decoded packet says who sent it.

## Try it in the app

1. ⇧-drag a box around the burst and choose **Inspect**.
2. Press **Find Repeats** to see the lead-in.
3. Choose **Decode > Decode Selection > APRS (Packet Radio)**.

## Reference note

- [AX.25 version 2.2](https://erikarn.github.io/ax25/AX25.2.2-Jul%2098-2.pdf): the flag, the added 0, the 16-bit check and the addresses.
- [Amateur Bell 202 modem paper, TAPR DCC 2014](https://tapr.org/wp-content/uploads/DCC2014-Amateur-Bell-202-Modem-W6KWF-and-Bridget-Benson.pdf): the two tones, the speed and NRZI on FM.
- [ARRL band plan](https://arrl.org/band-plan): the five 145 MHz packet frequencies.
- The sound, the burst lengths and the comparison table come from general knowledge and from how each signal works. They are not taken from a source.
