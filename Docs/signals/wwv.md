<!-- types: wwv-wwvh -->

# WWV time station

A strong, steady carrier on exactly 5, 10 or 15 MHz, with a tick every second, a tone for most of the minute and a voice giving the time. WWV is run by the US National Institute of Standards and Technology (NIST) in Colorado. Its sister station, WWVH, is in Hawaii.

## At a glance

| Characteristic | Value |
|---|---|
| Carried in | Direct |
| Modulation | Amplitude modulation (AM), both sidebands: the sound changes the strength of the carrier |
| Numbers | Tones of 500 and 600 Hz, and 440 Hz once an hour; ticks of 1,000 Hz (WWV) or 1,200 Hz (WWVH) |
| Bit coding | Time code: pulses of a 100 Hz tone, one a second. 170 ms is a 0, 470 ms is a 1, 770 ms is a marker |
| Member | WWV and WWVH |
| Typical width | About 1.2 kHz either side of the carrier for the tones and ticks; the hourly test signal reaches 5 kHz either side |
| Length | Continuous, day and night |
| Where | WWV on 2.5, 5, 10, 15, 20 and 25 MHz; WWVH on 2.5, 5, 10 and 15 MHz |

## How to spot it

1. **On the waterfall:** look for a bright line exactly on one of the frequencies above, with a fainter line on each side that stops at 45 seconds past the minute.
2. **Zoomed in, three things together make it easy to recognize:** dashes 100 Hz either side of the carrier, with a longer one every 10 seconds (the time code); the tone lines stopping at second 45; and a short, bright mark 1,000 Hz either side on the minute (1,200 Hz for WWVH).
3. **By ear, in AM:** ticks, a tone, then a voice. In USB or LSB you may also hear a whistle that isn't part of the broadcast: it is the carrier, when you are tuned slightly off it.
4. **Tell the two apart:** a man's voice about 7.5 seconds before the minute is WWV. A woman's voice about 15 seconds before the minute is WWVH. You may hear both.
5. **To confirm it:** the voice says the time in UTC. Check it against a clock.

![Simulated WWV across a minute mark: carrier, tones, time code dashes, voice and minute pulse, and the time code drawn as short, medium and long pulses](../../App/Assets.xcassets/SignalCatalog/signal-wwv.imageset/signal-wwv.png)

*A simulated signal, not a recording. The code shown is an example, not a real time. Time runs upward.*

## Why it looks that way

**Every sound appears twice.** AM puts a copy of the sound on each side of the carrier. A 500 Hz tone makes a line 500 Hz above and another 500 Hz below.

**The ticks mark the seconds.** Each one is a 5 ms burst of tone, with everything else silenced just before and after so that it stands out. The ticks for seconds 29 and 59 are left out. Each minute starts with a longer 0.8 second pulse.

**The low hum is data.** The 100 Hz pulses carry the minute, hour and day of the year, one bit a second. A full message takes one minute. A longer pulse sounds like a longer hum.

**The louder data-like sounds are a test signal.** At 8 minutes past each hour on WWV, and 48 minutes past on WWVH, you can hear bursts of noise, steady tones and chirps. Researchers and amateurs use them to study the ionosphere. NIST says the signal may change.

**It fades because of the sky.** The signal reflects from the ionosphere, so 5 MHz usually carries far at night and 15 MHz by day.

## Easily confused with

| Signal | How to tell it from WWV |
|---|---|
| WWVH | 1,200 Hz ticks and a woman's voice. On the shared frequencies the two can overlap |
| An AM broadcast station | Speech and music, with no ticks. Broadcasters near 5, 10 and 15 MHz sit close to, but not on, the time frequency |
| A spur made inside the receiver | Can land on a round number such as 10 MHz too, but has no ticks and stays when the antenna is unplugged |
| Other countries' time stations | Some share 5, 10 and 15 MHz. Their ticks and announcements follow a different pattern |

## What it is used for

People set clocks by it and check a receiver's frequency against it. The frequency is very accurate when it leaves the station, but the path through the sky shifts it slightly. Hearing it also shows which shortwave bands are open.

WWV sends 10,000 W on 5, 10 and 15 MHz, and 2,500 W on 2.5, 20 and 25 MHz. It also broadcasts space weather reports, called geophysical alerts.

## Try it in the app

1. Tune to 10 MHz, or to 5 MHz at night, and listen in AM.
2. Zoom in on the carrier until the dashes 100 Hz either side stand out.
3. Listen at 8 minutes past the hour for the test signal.

## Reference note

- [NIST, WWV and WWVH digital time code and broadcast format](https://www.nist.gov/pml/time-and-frequency-division/time-distribution/radio-station-wwv/wwv-and-wwvh-digital-time-code): the 100 Hz code, the ticks and the minute pulse.
- [NIST Special Publication 250-67](https://www.nist.gov/system/files/documents/calibrations/sp250-67.pdf): pulse lengths, the one-minute message, and the 45 second tones.
- [NIST, radio station WWV](https://nist.gov/pml/time-and-frequency-division/time-distribution/radio-station-wwv) and [WWVH](https://www.nist.gov/pml/time-and-frequency-division/time-distribution/radio-station-wwvh): place, power, modulation and the test signal's schedule.
- [NIST broadcast format page](https://tf.nist.gov/stations/iform.html): which tone plays when, and the voice timing.
- [Test signal description](https://zenodo.org/records/5602094): noise, tones and chirps up to 5 kHz. It gives a different minute for WWVH, so this page uses NIST's.
- The advice on day and night, the whistle, and the comparison table come from general knowledge. They are not taken from a source.
