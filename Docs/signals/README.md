# Signal catalog

An observer's guide to the waterfall. Each page explains one kind of signal: how to spot it, why it looks that way, what it is for, and what it gets mistaken for.

## Start from what you see

Find the shape that fits best, then open the page and work through its **How to spot it** list.

| On the waterfall | Also check | Likely |
|---|---|---|
| A short solid bar on VHF, with clean edges | Spikes 1.2 kHz apart in the spectrum | [Packet radio](ax25-packet.md) |
| Short bars at uneven times on 144.390 MHz, some in pairs | A weak bar, then a strong copy | [APRS](aprs.md) |
| Many thin wavy lines that start and stop together | Starts at 0, 15, 30 and 45 seconds | [FT8](ft8.md) |
| A faint block on shortwave, a few seconds long | Slanted lines when zoomed in | [ROTHR radar](rothr-oth.md) |
| A thin line climbing steadily across shortwave | 1 MHz takes 10 to 12 seconds | [Chirp sounder](chirp-sounder.md) |
| Two short parallel lines, then two more, on an air traffic channel | A steady carrier on their left | [SELCAL](selcal.md) |
| Two thin lines 850 Hz apart that never pause | They take turns when zoomed in | [Navy fleet broadcast](stanag-4481.md) |
| A bright line on exactly 5, 10 or 15 MHz, with fainter lines beside it | Ticks every second, and a voice before each minute | [WWV time station](wwv.md) |
| A narrow signal near 400 to 406 MHz, blinking or steady | On near 00:00 or 12:00 UTC | [Weather balloon](weather-balloon.md) |
| Two flat, steady strips beside an FM station | 129 to 198 kHz from its center, on both sides | [HD Radio](hd-radio.md) |
| A flat block 125 to 500 kHz wide near 902 to 928 MHz, soon gone | Slanted lines when zoomed in | [LoRa or Meshtastic](lora-meshtastic.md) |
| Thin flashes across 2 MHz at 1090 MHz | Four pulses at the start of each | [ADS-B](adsb.md) |
| Evenly spaced fuzzy lines that drift together | Gone when a device is switched off | [LED light and power-supply noise](led-light-noise.md) |

## Four questions that narrow it down

1. **How wide is it?** Put a box around it and read the width. FT8 is about 50 Hz wide, packet about 10 kHz.
2. **How does it behave in time?** Note whether it is steady, in bursts, or on a clock.
3. **What is inside it?** Zoom in. Look for separate tones, slanted lines, or an even haze.
4. **Where is it?** The frequency rules out a lot, but it never proves anything by itself.

Then try to prove yourself wrong. Each page has an **Easily confused with** table, and a step that confirms the match.

## All entries

| Signal | Modulation | Use | How to confirm it |
|---|---|---|---|
| [Packet radio, 1,200 baud](ax25-packet.md) | Audio frequency shift keying (AFSK), 2 tones, on FM | Amateur messages and email | Decode it |
| [APRS](aprs.md) | Audio frequency shift keying (AFSK), 2 tones, on FM | Positions, weather, short messages | Decode it |
| [FT8](ft8.md) | Frequency shift keying (GFSK), 8 tones | Weak-signal amateur contacts | Decode it |
| [Weather balloon](weather-balloon.md) | Frequency shift keying (GFSK), 2 tones | Weather measurements | Decode it |
| [ROTHR radar](rothr-oth.md) | Linear chirp (FMCW) | Military over-the-horizon radar | Match its timing |
| [Chirp sounder](chirp-sounder.md) | Linear chirp, one sweep over minutes | Finding which shortwave frequencies work | Match its schedule |
| [SELCAL](selcal.md) | Dual-tone signaling | Calling one aircraft | Decode it |
| [Navy fleet broadcast](stanag-4481.md) | Frequency shift keying (FSK), 2 tones | Encrypted messages to ships | Match shift, speed and a published list |
| [WWV time station](wwv.md) | Amplitude modulation (AM) | Exact time and frequency | Hear the voice give the time |
| [HD Radio](hd-radio.md) | Many carriers at once (OFDM) | Digital broadcast radio | Decode it |
| [LoRa and Meshtastic](lora-meshtastic.md) | Chirp spread spectrum (CSS) | Long-range data and texts on little power | Decode it |
| [ADS-B](adsb.md) | Pulse position modulation (PPM) | Aircraft positions | Decode it |
| [LED light and power-supply noise](led-light-noise.md) | None: it is interference | None | Switch the source off |

## Adding an entry

Copy [the template](TEMPLATE.md). Each entry is one Markdown page with the same parts in the same order, and these rules:

- **Write about the signal itself,** not about one person's reception of it. Leave out your location, your recordings and other people's call signs.
- **Use the standard technical term, and explain it in plain words** beside it.
- **Name your sources** in the reference note, and say which parts come from general knowledge. Write in your own words.
- **Use generated pictures,** with a caption that says so.

Entries you write for yourself can follow any rules you like. In the app, choose **Help > Signal Catalog**, then **New Entry** in the **My Entries** menu. The same menu edits an entry or moves it to the Trash. Your entries are listed apart from these and stay on your Mac. A line such as `<!-- types: ft8 -->` at the top of a page says which signal types it explains.

To suggest one for everyone, read [Contributing](../../CONTRIBUTING.md) first: outside text is added only by invitation, after an agreement is signed. Describing a signal you would like to see here, in an issue, is always welcome.
