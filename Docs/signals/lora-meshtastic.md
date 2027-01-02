<!-- types: meshtastic, mesh, lora -->

# LoRa and Meshtastic

A flat block in the 902 to 928 MHz band that lasts from a fraction of a second to a few seconds. Zoomed in, the block is made of slanted sweeps. LoRa is the radio method, and Meshtastic is a text network for hobbyists that uses it.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct |
| Modulation | Chirp spread spectrum (CSS): each symbol is one sweep across the channel, and the place where it starts is the data |
| Typical width | 250 kHz for most Meshtastic settings; 125 and 500 kHz are used too |
| Sweep length | 8.2 ms for LongFast, the usual Meshtastic setting |
| Speed | About 1,070 bits per second for LongFast, 21,880 for the fastest setting |
| Bits in a symbol | 7 to 12, called the spreading factor. LongFast uses 11 |
| Burst length | Under a second to a few seconds, longer for slow settings |
| Where | 902 to 928 MHz in the US. LongFast starts out on 906.875 MHz |

## How to spot it

1. **On the waterfall:** look for an evenly filled block with straight sides, 125, 250 or 500 kHz wide, that appears and is gone.
2. **Look for echoes of it:** in a Meshtastic network, other stations repeat a message a moment later on the same frequency, at other strengths.
3. **Zoomed in on time:** the block turns into rising lines. The first 16 are all alike, two falling ones follow, and then each line starts at its own place.
4. **To confirm it:** decode it. Meshtastic packets also show the sender's number.

![Simulated packet: a flat block 250 kHz wide, and a close-up with equal rising sweeps, two falling sweeps, and data sweeps that start at different places](../../App/Assets.xcassets/SignalCatalog/signal-lora-meshtastic.imageset/signal-lora-meshtastic.png)

*A simulated LongFast packet with random data, not a recording. Time runs upward.*

## Why it looks that way

**The start of the sweep is the message.** A LongFast sweep can begin at any of 2,048 places in the channel. When it reaches the top edge, it goes on from the bottom. One of 2,048 choices is worth 11 bits.

**Sweeping beats the noise.** The receiver multiplies the signal by the opposite sweep. That turns each slanted line into one steady tone, which is easy to find even when the packet is weaker than the noise around it. So a packet can be decoded that you can hardly see.

**Slow means far.** Each step up in the spreading factor doubles the length of a sweep, and so its energy. The price is speed: the same text takes almost twice as long.

**The equal sweeps at the start are for finding it.** The receiver uses them to set its time and frequency. The two falling sweeps mark where the data begins.

## Easily confused with

| Signal | How to tell it from Meshtastic |
|---|---|
| LoRaWAN sensors and other LoRa networks | The same sweeps, often 125 kHz wide, on other frequencies or with another network number |
| Utility meters and simple sensors | Short bursts of on-off or two-tone keying, with no slanted lines |
| Frequency-hopping devices | Narrow bursts that jump over the whole band |
| [ROTHR radar](rothr-oth.md) | Also rows of sweeps, but on shortwave, and every sweep starts at the same place |

## What it is used for

LoRa carries small amounts of data a long way on little power: sensors, trackers, farm and city equipment. Meshtastic uses it for text messages and positions without any phone network. Every radio passes messages on, up to a set number of hops, so a group covers more ground than one radio.

The start of every Meshtastic packet is open and names the sender by number. The text is encrypted with the channel's key.

## Try it in the app

1. Tune near 906.9 MHz at 2 MS/s, or to your region's frequency.
2. Turn on **Decode > Live Meshtastic**. Packets are listed in the Decoders window, under Messages and Meshtastic.
3. To read the texts, add the channels you belong to in the Meshtastic tab. Without a channel, only the sender, the hops and the setting are shown.
4. ⇧-drag a box around a block, choose **Inspect**, and zoom in on time to see the sweeps.

[How the decoder works](../lora-and-meshtastic.md) goes through every step.

## Reference note

- [Meshtastic, Radio Settings](https://meshtastic.org/docs/overview/radio-settings): settings, speeds, widths and the US frequency.
- [Meshtastic, Mesh Algorithm](https://meshtastic.org/docs/overview/mesh-algo): the 16 sweeps at the start, the open header and how messages are repeated.
- The length of a sweep and the number of places are worked out from the setting: 2,048 steps at 250 kHz take 8.192 ms.
- The explanation of the receiver and the look-alikes are general knowledge.
