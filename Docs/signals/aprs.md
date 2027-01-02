<!-- types: aprs -->

# APRS

Short packet bursts that share one channel, often in pairs: a station sends, and a relay repeats it. APRS is the Automatic Packet Reporting System, which hams use to share positions, weather and short messages.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Narrowband FM |
| Modulation | Audio frequency shift keying (AFSK), 2 tones, the same as [packet radio](ax25-packet.md) |
| Numbers | 1,200 and 2,200 Hz audio tones, 1,200 bits per second |
| Bit coding | NRZI: a 0 switches tone, a 1 stays put |
| Member | APRS, a use of AX.25 packet |
| Typical width | About 8 to 12 kHz |
| Burst length | Usually about a second or less |
| Where | 144.390 MHz in North America, 144.800 MHz in Europe, 145.825 MHz for satellites |

## How to spot it

1. **On the waterfall:** look for short bars at uneven times, all on one channel. They come from many stations, so their strengths differ.
2. **Look for pairs:** a second bar of about the same length soon after the first is often a relay repeating it. A weak bar followed by a strong one is the clearest case.
3. **In the inspector's spectrum:** look for the packet spikes, about 1.2 kHz apart on both sides of the center.
4. **By ear, in FM:** short, raspy bursts.
5. **To confirm it:** decode it. The frequency is a strong hint, and the decoded text settles it.

![Simulated APRS channel: short bars at uneven times over a minute, and a close-up of a weak burst followed by a strong repeat of it](../../App/Assets.xcassets/SignalCatalog/signal-aprs.imageset/signal-aprs.png)

*A simulated channel, not a recording. Time runs upward.*

## Why it looks that way

**Nobody is in charge of the channel.** Each station listens for a gap and then sends. That is why the bars come at uneven times, and why two sometimes collide.

**Relays make the pairs.** A digipeater stores a packet and sends it again on the same frequency. The packet itself carries its path, such as WIDE1-1,WIDE2-1, which says how many more times it may be repeated.

**There is no reply to wait for.** Most packets are sent to everyone, without the connection and acknowledgment that ordinary packet radio can use. If a packet is lost, the next one brings newer facts.

**Stations repeat themselves.** Operators send their facts again every so often, so that a newcomer gets the full picture within about 10 to 30 minutes.

## Easily confused with

| Signal | How to tell it from APRS |
|---|---|
| [Packet radio](ax25-packet.md) | The same signal on the air. Two stations hold a conversation, usually on another frequency |
| FM voice | Longer, with a width that follows the speech |
| Other data bursts on FM | Without the 1.2 kHz spikes, it isn't 1,200 baud packet |

## What it is used for

Cars, hikers and boats send their positions. Weather stations send wind, rain and temperature. Operators send short messages, and mark events on a shared map. Receiving stations called IGates pass packets to the internet, which is how APRS maps are filled.

Bob Bruninga, WB4APR, developed APRS. It was introduced under that name in 1992, and its roots go back to the early 1980s.

## Try it in the app

1. Tune to 144.390 MHz in North America.
2. Turn on **Decode > Live APRS**. Packets appear in the Decoders window.
3. For a burst you have boxed, choose **Decode > Decode Selection > APRS (Packet Radio)**.

The app only receives. It sends nothing to the internet.

## Reference note

- [APRS Protocol Reference 1.0.1](https://web.tapr.org/software_library/aprs/aprsspec/spec/aprs101g/APRS101g.pdf): packets without acknowledgment, paths, what the packets carry, and how often stations repeat.
- [Wikipedia, Automatic Packet Reporting System](https://en.wikipedia.org/wiki/Automatic_Packet_Reporting_System): frequencies, IGates and history.
- The advice on pairs, the burst lengths and the sound come from general knowledge and from how the system works. They are not taken from a source.
